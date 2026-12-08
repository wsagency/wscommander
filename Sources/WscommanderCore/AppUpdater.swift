import CryptoKit
import Darwin
import Foundation

public struct AppVersion: Comparable, Equatable, Hashable, Sendable {
    public let raw: String
    public let components: [Int]
    public let build: Int?

    public init?(string: String, build: Int? = nil) {
        var trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        guard !trimmed.isEmpty else { return nil }
        let corePart = String(trimmed.split(maxSplits: 1, omittingEmptySubsequences: true) {
            $0 == "-" || $0.isWhitespace
        }.first ?? "")
        guard !corePart.isEmpty else { return nil }
        let parts = corePart.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return nil }
        var parsed: [Int] = []
        parsed.reserveCapacity(parts.count)
        for part in parts {
            guard !part.isEmpty,
                  part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let number = Int(part) else {
                return nil
            }
            parsed.append(number)
        }
        self.raw = string
        self.components = parsed
        self.build = build
    }

    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for idx in 0..<count {
            let left = idx < lhs.components.count ? lhs.components[idx] : 0
            let right = idx < rhs.components.count ? rhs.components[idx] : 0
            if left != right {
                return left < right
            }
        }
        if let leftBuild = lhs.build, let rightBuild = rhs.build, leftBuild != rightBuild {
            return leftBuild < rightBuild
        }
        return false
    }

    public static func == (lhs: AppVersion, rhs: AppVersion) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for idx in 0..<count {
            let left = idx < lhs.components.count ? lhs.components[idx] : 0
            let right = idx < rhs.components.count ? rhs.components[idx] : 0
            if left != right {
                return false
            }
        }
        if let leftBuild = lhs.build, let rightBuild = rhs.build {
            return leftBuild == rightBuild
        }
        return true
    }

    public func hash(into hasher: inout Hasher) {
        var normalized = components
        while normalized.count > 1 && normalized.last == 0 {
            normalized.removeLast()
        }
        hasher.combine(normalized)
        hasher.combine(build)
    }
}

public enum AppUpdateError: Error, Equatable, Sendable {
    case invalidManifest(String)
    case untrustedDownloadURL(String)
    case invalidChecksumFormat
    case networkFailed(String)
    case httpStatus(Int)
    case checksumMismatch(expected: String, actual: String)
    case extractionFailed(String)
    case missingAppBundleInArchive
    case signatureVerificationFailed(String)
    case bundleIdentifierMismatch(expected: String, actual: String?)
    case versionMismatch(expected: String, actual: String?)
    case stagingFailed(String)
    case launchHelperFailed(String)
}

public struct AppUpdateRelease: Equatable, Sendable {
    public static let defaultManifestURL = URL(string: "https://wscommander.com/api/v1/release")!
    public static let releasesPageURL = URL(string: "https://github.com/wsagency/wscommander/releases")!
    public static let allowedDownloadHosts: Set<String> = [
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
        "wscommander.com",
    ]

    public let version: String
    public let stage: String?
    public let versionLabel: String
    public let build: Int?
    public let releaseDate: String?
    public let minMacOS: String?
    public let downloadURL: URL
    public let downloadFile: String
    public let sha256: String
    public let releaseNotesURL: URL?

    public init(version: String, stage: String? = nil, versionLabel: String, build: Int? = nil,
                releaseDate: String? = nil, minMacOS: String? = nil, downloadURL: URL,
                downloadFile: String, sha256: String, releaseNotesURL: URL? = nil) {
        self.version = version
        self.stage = stage
        self.versionLabel = versionLabel
        self.build = build
        self.releaseDate = releaseDate
        self.minMacOS = minMacOS
        self.downloadURL = downloadURL
        self.downloadFile = downloadFile
        self.sha256 = sha256.lowercased()
        self.releaseNotesURL = releaseNotesURL
    }

    public static func isTrustedDownloadURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else {
            return false
        }
        return allowedDownloadHosts.contains(host)
    }

    public static func decodeManifest(from data: Data) throws -> AppUpdateRelease {
        let jsonObject: Any
        do {
            jsonObject = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw AppUpdateError.invalidManifest(error.localizedDescription)
        }
        guard let root = jsonObject as? [String: Any] else {
            throw AppUpdateError.invalidManifest("Manifest root must be a JSON object.")
        }
        guard let rawVersion = (root["version"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawVersion.isEmpty,
              AppVersion(string: rawVersion) != nil else {
            throw AppUpdateError.invalidManifest("Missing or invalid 'version'.")
        }

        guard let rawDownloadURL = (root["downloadUrl"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawDownloadURL.isEmpty,
              let downloadURL = URL(string: rawDownloadURL) else {
            throw AppUpdateError.invalidManifest("Missing or invalid 'downloadUrl'.")
        }
        guard isTrustedDownloadURL(downloadURL) else {
            throw AppUpdateError.untrustedDownloadURL(rawDownloadURL)
        }

        guard let rawSHA = (root["sha256"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              isValidSHA256Hex(rawSHA) else {
            throw AppUpdateError.invalidChecksumFormat
        }

        let stage = (root["stage"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanStage = stage?.isEmpty == true ? nil : stage

        let labelValue = (root["versionLabel"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let versionLabel: String
        if let labelValue, !labelValue.isEmpty {
            versionLabel = labelValue
        } else if let cleanStage {
            versionLabel = "\(rawVersion) \(cleanStage)"
        } else {
            versionLabel = rawVersion
        }

        let parsedBuild: Int?
        if let buildInt = root["build"] as? Int {
            parsedBuild = buildInt
        } else if let buildString = (root["build"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let buildInt = Int(buildString) {
            parsedBuild = buildInt
        } else {
            parsedBuild = nil
        }

        let releaseDate = (root["releaseDate"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDate = releaseDate?.isEmpty == true ? nil : releaseDate

        let minMacOS = (root["minMacOS"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanMinMacOS = minMacOS?.isEmpty == true ? nil : minMacOS

        let rawDownloadFile = (root["downloadFile"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let downloadFile = (rawDownloadFile?.isEmpty == false ? rawDownloadFile! : downloadURL.lastPathComponent)

        var releaseNotesURL: URL?
        if let rawNotes = root["releaseNotesUrl"] {
            if rawNotes is NSNull {
                releaseNotesURL = nil
            } else if let notesStr = (rawNotes as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !notesStr.isEmpty {
                guard let url = URL(string: notesStr), url.scheme?.lowercased() == "https" else {
                    throw AppUpdateError.invalidManifest("Invalid 'releaseNotesUrl'.")
                }
                releaseNotesURL = url
            }
        }

        return AppUpdateRelease(
            version: rawVersion,
            stage: cleanStage,
            versionLabel: versionLabel,
            build: parsedBuild,
            releaseDate: cleanDate,
            minMacOS: cleanMinMacOS,
            downloadURL: downloadURL,
            downloadFile: downloadFile,
            sha256: rawSHA,
            releaseNotesURL: releaseNotesURL
        )
    }

    private static func isValidSHA256Hex(_ value: String) -> Bool {
        guard value.count == 64 else { return false }
        return value.utf8.allSatisfy { byte in
            (byte >= 48 && byte <= 57) || (byte >= 97 && byte <= 102)
        }
    }
}

public enum UpdateCheckOutcome: Equatable, Sendable {
    case updateAvailable(AppUpdateRelease)
    case upToDate(currentVersion: String, currentBuild: Int?, latestVersion: String)
    case skipped(AppUpdateRelease)
    case incompatibleMacOS(AppUpdateRelease, required: String)
}

public enum UpdateCheckPolicy {
    public static let automaticCheckInterval: TimeInterval = 24 * 60 * 60
    public static let lastCheckDefaultsKey = "WscommanderLastUpdateCheckTimestamp"
    public static let skippedVersionDefaultsKey = "WscommanderSkippedUpdateVersion"

    public static func shouldRunAutomaticCheck(
        isEnabled: Bool,
        lastCheckDate: Date?,
        now: Date = Date(),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> Bool {
        guard isEnabled else { return false }
        let blockedEnvKeys = [
            "WSCOMMANDER_SMOKE_HOME",
            "WSCOMMANDER_DISABLE_AUTO_UPDATE",
            "XCTestConfigurationFilePath",
            "XCTestBundlePath",
            "XCTestSessionIdentifier",
        ]
        for key in blockedEnvKeys {
            if let value = environment[key], !value.isEmpty {
                return false
            }
        }
        if arguments.contains("-UITesting") || arguments.contains("-XCTest") {
            return false
        }
        guard let lastCheckDate else { return true }
        return now.timeIntervalSince(lastCheckDate) >= automaticCheckInterval
    }

    public static func isMacOSCompatible(
        minMacOS: String?,
        currentVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) -> Bool {
        guard let minMacOS = minMacOS?.trimmingCharacters(in: .whitespacesAndNewlines), !minMacOS.isEmpty else {
            return true
        }
        guard let required = AppVersion(string: minMacOS) else {
            return true
        }
        let current = OperatingSystemVersion(
            majorVersion: currentVersion.majorVersion,
            minorVersion: currentVersion.minorVersion,
            patchVersion: currentVersion.patchVersion
        )
        let reqMajor = required.components.count > 0 ? required.components[0] : 0
        let reqMinor = required.components.count > 1 ? required.components[1] : 0
        let reqPatch = required.components.count > 2 ? required.components[2] : 0
        if current.majorVersion != reqMajor {
            return current.majorVersion > reqMajor
        }
        if current.minorVersion != reqMinor {
            return current.minorVersion > reqMinor
        }
        return current.patchVersion >= reqPatch
    }
}

public enum AppUpdateChecker {
    public static func evaluate(
        release: AppUpdateRelease,
        currentVersion: String,
        currentBuild: Int?,
        skippedVersion: String?,
        userInitiated: Bool,
        currentOSVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) -> UpdateCheckOutcome {
        guard let current = AppVersion(string: currentVersion, build: currentBuild),
              let latest = AppVersion(string: release.version, build: release.build) else {
            return .upToDate(currentVersion: currentVersion, currentBuild: currentBuild, latestVersion: release.version)
        }
        if latest <= current {
            return .upToDate(currentVersion: currentVersion, currentBuild: currentBuild, latestVersion: release.version)
        }
        if !UpdateCheckPolicy.isMacOSCompatible(minMacOS: release.minMacOS, currentVersion: currentOSVersion) {
            return .incompatibleMacOS(release, required: release.minMacOS ?? "")
        }
        if !userInitiated,
           let skipped = skippedVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
           !skipped.isEmpty,
           skipped == release.version {
            return .skipped(release)
        }
        return .updateAvailable(release)
    }

    public static func fetchRelease(
        from url: URL = AppUpdateRelease.defaultManifestURL,
        session: URLSession = .shared
    ) async throws -> AppUpdateRelease {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw AppUpdateError.networkFailed(error.localizedDescription)
        }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw AppUpdateError.httpStatus(http.statusCode)
        }
        return try AppUpdateRelease.decodeManifest(from: data)
    }
}

public enum AppUpdateVerifier {
    public static let expectedBundleIdentifier = "io.wsagency.Wscommander"
    public static let expectedTeamIdentifier = "5X68L55TNU"
    public static let designatedRequirement =
        #"anchor apple generic and identifier "io.wsagency.Wscommander" and certificate leaf[subject.OU] = "5X68L55TNU""#

    public static func computeSHA256(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        let chunkSize = 1024 * 1024
        while true {
            let chunk = try handle.read(upToCount: chunkSize)
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func verifySHA256(of fileURL: URL, expectedHex: String) throws {
        let normalizedExpected = expectedHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let actual = try computeSHA256(of: fileURL).lowercased()
        guard actual == normalizedExpected else {
            throw AppUpdateError.checksumMismatch(expected: normalizedExpected, actual: actual)
        }
    }

    public static func extractArchive(zipURL: URL, into directoryURL: URL) throws -> URL {
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw AppUpdateError.extractionFailed(error.localizedDescription)
        }

        let result = try runSynchronously(
            executablePath: "/usr/bin/ditto",
            arguments: ["-x", "-k", zipURL.path, directoryURL.path]
        ) { message in
            AppUpdateError.extractionFailed(message)
        }
        guard result.exitCode == 0 else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw AppUpdateError.extractionFailed(detail.isEmpty ? "ditto exited with status \(result.exitCode)" : detail)
        }

        let candidatePreferred = directoryURL.appendingPathComponent("WS Commander.app", isDirectory: true)
        let resolvedAppURL: URL?
        if isRegularDirectory(atPath: candidatePreferred.path) {
            resolvedAppURL = candidatePreferred
        } else {
            let entries = (try? fileManager.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: nil,
                options: []
            )) ?? []
            let apps = entries.filter { url in
                url.lastPathComponent != "__MACOSX"
                    && url.pathExtension.lowercased() == "app"
                    && isRegularDirectory(atPath: url.path)
            }
            resolvedAppURL = apps.count == 1 ? apps.first : nil
        }

        guard let appURL = resolvedAppURL else {
            throw AppUpdateError.missingAppBundleInArchive
        }
        return appURL
    }

    public static func verifyBundleMetadata(
        appURL: URL,
        expectedBundleIdentifier: String = expectedBundleIdentifier,
        expectedVersion: String
    ) throws {
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist", isDirectory: false)
        let data: Data
        do {
            data = try Data(contentsOf: plistURL)
        } catch {
            throw AppUpdateError.missingAppBundleInArchive
        }
        let plistObject: Any
        do {
            plistObject = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            throw AppUpdateError.invalidManifest(error.localizedDescription)
        }
        guard let info = plistObject as? [String: Any] else {
            throw AppUpdateError.missingAppBundleInArchive
        }

        let actualBundleID = info["CFBundleIdentifier"] as? String
        guard actualBundleID == expectedBundleIdentifier else {
            throw AppUpdateError.bundleIdentifierMismatch(expected: expectedBundleIdentifier, actual: actualBundleID)
        }

        let actualVersion = info["CFBundleShortVersionString"] as? String
        guard let actualVersion,
              let parsedActual = AppVersion(string: actualVersion),
              let parsedExpected = AppVersion(string: expectedVersion),
              parsedActual == parsedExpected else {
            throw AppUpdateError.versionMismatch(expected: expectedVersion, actual: actualVersion)
        }
    }

    public static func verifyCodeSignature(
        appURL: URL,
        requirement: String = designatedRequirement
    ) throws {
        let trimmed = requirement.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = trimmed.hasPrefix("=")
            ? String(trimmed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            : trimmed
        guard !body.isEmpty else {
            throw AppUpdateError.signatureVerificationFailed("Empty code signature requirement.")
        }
        let inlineRequirement = "=\(body)"
        let result = try runSynchronously(
            executablePath: "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", "-R", inlineRequirement, appURL.path]
        ) { message in
            AppUpdateError.signatureVerificationFailed(message)
        }
        guard result.exitCode == 0 else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw AppUpdateError.signatureVerificationFailed(
                detail.isEmpty ? "codesign exited with status \(result.exitCode)" : detail
            )
        }
    }

    private static func isRegularDirectory(atPath path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFDIR
    }

    fileprivate static func runSynchronously(
        executablePath: String,
        arguments: [String],
        makeError: (String) -> AppUpdateError
    ) throws -> (exitCode: Int32, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        let stderrPipe = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = stderrPipe
        do {
            try process.run()
        } catch {
            throw makeError(error.localizedDescription)
        }
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let stderrText = String(data: errData, encoding: .utf8) ?? ""
        return (process.terminationStatus, stderrText)
    }
}

public struct PendingUpdateRelaunch: Equatable, Sendable {
    public let stagedAppURL: URL
    public let targetAppURL: URL
    public let stagingRootURL: URL
    public let parentPID: Int32

    public init(stagedAppURL: URL, targetAppURL: URL, stagingRootURL: URL, parentPID: Int32) {
        self.stagedAppURL = stagedAppURL
        self.targetAppURL = targetAppURL
        self.stagingRootURL = stagingRootURL
        self.parentPID = parentPID
    }
}

public enum AppUpdateInstaller {
    public static func canReplaceBundle(at bundleURL: URL, fileManager: FileManager = .default) -> Bool {
        guard bundleURL.pathExtension.lowercased() == "app" else { return false }
        let path = bundleURL.path
        guard !path.contains("/AppTranslocation/") else { return false }
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        if let values = try? bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]),
           values.volumeIsReadOnly == true {
            return false
        }
        let parentPath = bundleURL.deletingLastPathComponent().path
        return fileManager.isWritableFile(atPath: parentPath) && fileManager.isWritableFile(atPath: path)
    }

    public static func prepareReplacement(
        verifiedAppURL: URL,
        targetAppURL: URL,
        stagingRootURL: URL,
        parentPID: Int32 = getpid()
    ) throws -> PendingUpdateRelaunch {
        let fileManager = FileManager.default
        guard canReplaceBundle(at: targetAppURL, fileManager: fileManager) else {
            throw AppUpdateError.stagingFailed("Target application bundle is not writable: \(targetAppURL.path)")
        }

        let parentDir = targetAppURL.deletingLastPathComponent()
        let siblingStagingRoot = parentDir.appendingPathComponent(
            ".wscommander-update-\(UUID().uuidString)",
            isDirectory: true
        )
        let siblingAppURL = siblingStagingRoot.appendingPathComponent(
            targetAppURL.lastPathComponent,
            isDirectory: true
        )

        do {
            try fileManager.createDirectory(
                at: siblingStagingRoot,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let result = try AppUpdateVerifier.runSynchronously(
                executablePath: "/usr/bin/ditto",
                arguments: [verifiedAppURL.path, siblingAppURL.path]
            ) { message in
                AppUpdateError.stagingFailed(message)
            }
            guard result.exitCode == 0 else {
                let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                throw AppUpdateError.stagingFailed(detail.isEmpty ? "ditto exited with status \(result.exitCode)" : detail)
            }
        } catch {
            try? fileManager.removeItem(at: siblingStagingRoot)
            throw error
        }

        try? fileManager.removeItem(at: stagingRootURL)
        return PendingUpdateRelaunch(
            stagedAppURL: siblingAppURL,
            targetAppURL: targetAppURL,
            stagingRootURL: siblingStagingRoot,
            parentPID: parentPID
        )
    }

    public static func relaunchScriptSource() -> String {
        """
        #!/bin/sh
        set -u
        trap '' HUP
        trap 'rm -f -- "$0"' EXIT
        trap 'exit 130' INT
        trap 'exit 143' TERM

        pid="$1"
        staged="$2"
        target="$3"
        stage_root="$4"
        launch_flag="${5:-1}"

        waited=0
        while kill -0 "$pid" 2>/dev/null; do
            if [ "$waited" -ge 300 ]; then
                exit 1
            fi
            waited=$((waited + 1))
            /bin/sleep 0.1
        done

        backup="${target}.previous.$$"
        /bin/mv "$target" "$backup" || exit 1
        if ! /bin/mv "$staged" "$target"; then
            /bin/mv "$backup" "$target" 2>/dev/null || true
            exit 1
        fi

        /bin/rm -rf -- "$backup" "$stage_root" 2>/dev/null || true
        /usr/bin/xattr -dr com.apple.quarantine "$target" 2>/dev/null || true
        /usr/bin/touch "$target" 2>/dev/null || true
        lsregister='/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister'
        if [ -x "$lsregister" ]; then
            "$lsregister" -f "$target" >/dev/null 2>&1 || true
        fi

        if [ "$launch_flag" = "1" ]; then
            /usr/bin/open -n "$target" >/dev/null 2>&1 || true
        fi
        exit 0
        """
    }

    public static func launchRelaunchHelper(
        _ pending: PendingUpdateRelaunch,
        shouldOpenApp: Bool = true
    ) throws {
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("wscommander-relaunch-\(UUID().uuidString).sh", isDirectory: false)
        do {
            try relaunchScriptSource().write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
        } catch {
            throw AppUpdateError.launchHelperFailed(error.localizedDescription)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            scriptURL.path,
            String(pending.parentPID),
            pending.stagedAppURL.path,
            pending.targetAppURL.path,
            pending.stagingRootURL.path,
            shouldOpenApp ? "1" : "0",
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            try? FileManager.default.removeItem(at: scriptURL)
            throw AppUpdateError.launchHelperFailed(error.localizedDescription)
        }
    }
}
