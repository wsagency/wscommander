import Darwin
import Foundation

// MARK: - Public model

/// Why an application cannot be inspected or uninstalled. The descriptions are plain technical
/// English; the AppKit layer presents localized text based on the case.
public enum AppUninstallerError: Error, LocalizedError, Equatable, Sendable {
    case notAnApplicationBundle(URL)
    case applicationDoesNotExist(URL)
    case protectedSystemApplication(URL, reason: String)
    case protectedLocation(String)

    public var errorDescription: String? {
        switch self {
        case .notAnApplicationBundle(let url):
            return "\(url.path) is not an application bundle."
        case .applicationDoesNotExist(let url):
            return "\(url.path) does not exist."
        case .protectedSystemApplication(let url, let reason):
            return "\(url.path) is a protected system application: \(reason)"
        case .protectedLocation(let path):
            return "\(path) is a protected location."
        }
    }
}

/// The kind of location an application artifact was found in.
public enum AppArtifactCategory: String, CaseIterable, Codable, Sendable, Hashable {
    case applicationBundle
    case applicationSupport
    case caches
    case preferences
    case containers
    case groupContainers
    case logs
    case launchAgents
    case launchDaemons
    case savedState
    case httpStorage
    case webKit
    case applicationScripts
    case pkgReceiptFiles
    case other
}

/// What an application bundle declares about itself, read from `Contents/Info.plist`.
public struct AppBundleMetadata: Equatable, Sendable, Hashable {
    public let bundleURL: URL
    public let displayName: String
    public let bundleIdentifier: String?
    public let executableName: String?
    public let version: String?
    public let appGroupIdentifiers: [String]
    public let isSystemProtected: Bool
    public let systemProtectionReason: String?

    public init(
        bundleURL: URL,
        displayName: String,
        bundleIdentifier: String?,
        executableName: String?,
        version: String?,
        appGroupIdentifiers: [String],
        isSystemProtected: Bool,
        systemProtectionReason: String?
    ) {
        self.bundleURL = bundleURL
        self.displayName = displayName
        self.bundleIdentifier = bundleIdentifier
        self.executableName = executableName
        self.version = version
        self.appGroupIdentifiers = appGroupIdentifiers
        self.isSystemProtected = isSystemProtected
        self.systemProtectionReason = systemProtectionReason
    }
}

/// One file or folder that belongs to an application.
public struct AppArtifact: Identifiable, Equatable, Sendable, Hashable {
    public var id: String { url.standardizedFileURL.path }
    public let url: URL
    public let category: AppArtifactCategory
    public let sizeBytes: UInt64
    public let matchReason: String
    public let isSelectedByDefault: Bool
    public let requiresElevation: Bool

    public init(
        url: URL,
        category: AppArtifactCategory,
        sizeBytes: UInt64,
        matchReason: String,
        isSelectedByDefault: Bool,
        requiresElevation: Bool
    ) {
        self.url = url
        self.category = category
        self.sizeBytes = sizeBytes
        self.matchReason = matchReason
        self.isSelectedByDefault = isSelectedByDefault
        self.requiresElevation = requiresElevation
    }
}

/// A running process whose executable is inside the application bundle.
public struct RunningProcessMatch: Equatable, Sendable, Hashable {
    public let pid: Int32
    public let executablePath: String

    public init(pid: Int32, executablePath: String) {
        self.pid = pid
        self.executablePath = executablePath
    }
}

/// Everything found for one application. A plan is returned even when the application is
/// running, so the caller can show the artifacts together with a warning.
public struct AppUninstallPlan: Equatable, Sendable {
    public let metadata: AppBundleMetadata
    public let artifacts: [AppArtifact]
    public let runningProcesses: [RunningProcessMatch]
    public let inaccessibleLocations: [URL]
    public let totalBytes: UInt64
    public let defaultSelectedBytes: UInt64
    public let isRunning: Bool

    public init(
        metadata: AppBundleMetadata,
        artifacts: [AppArtifact],
        runningProcesses: [RunningProcessMatch],
        inaccessibleLocations: [URL]
    ) {
        self.metadata = metadata
        self.artifacts = artifacts
        self.runningProcesses = runningProcesses
        self.inaccessibleLocations = inaccessibleLocations
        totalBytes = artifacts.reduce(0) { $0 &+ $1.sizeBytes }
        defaultSelectedBytes = artifacts.filter(\.isSelectedByDefault).reduce(0) { $0 &+ $1.sizeBytes }
        isRunning = !runningProcesses.isEmpty
    }
}

/// An application found in one of the application folders.
public struct InstalledApplicationSummary: Identifiable, Equatable, Sendable, Hashable {
    public var id: String { metadata.bundleURL.standardizedFileURL.path }
    public let metadata: AppBundleMetadata
    public let bundleSizeBytes: UInt64

    public init(metadata: AppBundleMetadata, bundleSizeBytes: UInt64) {
        self.metadata = metadata
        self.bundleSizeBytes = bundleSizeBytes
    }
}

/// The folders and services the uninstaller reads. Tests construct isolated environments.
public struct AppUninstallerEnvironment: Sendable {
    public let homeDirectory: URL
    public let userLibraryDirectory: URL
    public let systemLibraryDirectory: URL
    public let applicationSearchDirectories: [URL]
    public let receiptsDirectory: URL
    public let protectedLocations: ProtectedLocations
    public let runningProcessesProvider: @Sendable () -> [RunningProcessMatch]

    public init(
        homeDirectory: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
        userLibraryDirectory: URL? = nil,
        systemLibraryDirectory: URL = URL(fileURLWithPath: "/Library", isDirectory: true),
        applicationSearchDirectories: [URL]? = nil,
        receiptsDirectory: URL = URL(fileURLWithPath: "/var/db/receipts", isDirectory: true),
        protectedLocations: ProtectedLocations? = nil,
        runningProcessesProvider: @escaping @Sendable () -> [RunningProcessMatch] = AppUninstallerEnvironment.liveRunningProcesses
    ) {
        self.homeDirectory = homeDirectory
        self.userLibraryDirectory = userLibraryDirectory ?? homeDirectory.appendingPathComponent("Library", isDirectory: true)
        self.systemLibraryDirectory = systemLibraryDirectory
        self.applicationSearchDirectories = applicationSearchDirectories ?? [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            homeDirectory.appendingPathComponent("Applications", isDirectory: true)
        ]
        self.receiptsDirectory = receiptsDirectory
        self.protectedLocations = protectedLocations ?? ProtectedLocations(homeDirectory: homeDirectory.path)
        self.runningProcessesProvider = runningProcessesProvider
    }

    /// The current user's folders, `/Applications`, `/Library`, `/var/db/receipts`, and the
    /// processes running now.
    public static var live: AppUninstallerEnvironment { AppUninstallerEnvironment() }

    /// Every process whose executable path can be read, through `proc_listallpids` and `proc_pidpath`.
    public static let liveRunningProcesses: @Sendable () -> [RunningProcessMatch] = {
        let estimated = proc_listallpids(nil, 0)
        guard estimated > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(estimated) * 2 + 64)
        let count = pids.withUnsafeMutableBytes { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count))
        }
        guard count > 0 else { return [] }
        var result: [RunningProcessMatch] = []
        var pathBuffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        for pid in pids.prefix(Int(count)) where pid > 0 {
            let length = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
            guard length > 0 else { continue }
            result.append(RunningProcessMatch(pid: pid, executablePath: String(cString: pathBuffer)))
        }
        return result
    }
}

// MARK: - Uninstaller

public enum AppUninstaller {
    /// Names too generic to identify an application by name alone.
    static let genericNameBlocklist: Set<String> = [
        "app", "application", "helper", "agent", "daemon", "updater", "launcher", "service", "client",
        "server", "macos", "test", "tool", "viewer", "editor", "player", "manager", "sync", "cloud", "desktop"
    ]

    /// Folders under `/` whose contents are part of the operating system.
    static let systemPathPrefixes = ["/System", "/usr", "/bin", "/sbin"]

    /// Reads an application bundle's metadata without scanning for its files.
    public static func inspectApplication(at bundleURL: URL, environment: AppUninstallerEnvironment = .live) throws -> AppBundleMetadata {
        try validateBundle(bundleURL)
        return metadata(forValidBundle: bundleURL.standardizedFileURL)
    }

    /// Whether the bundle belongs to macOS and must never be removed, with the reason.
    public static func isSystemProtectedApplication(_ bundleURL: URL) -> (protected: Bool, reason: String?) {
        let path = bundleURL.standardizedFileURL.path
        var candidates = [path]
        if var resolved = CleanupFileSystem.realPath(path) {
            if resolved.hasPrefix("/System/Volumes/Data/") { resolved.removeFirst("/System/Volumes/Data".count) }
            if resolved != path { candidates.append(resolved) }
        }
        for candidate in candidates {
            if let prefix = systemPathPrefixes.first(where: { CleanupFileSystem.isPath(candidate, inside: $0) }) {
                return (true, "Located inside \(prefix), which belongs to macOS.")
            }
            if candidate.lowercased() == "/applications/safari.app" {
                return (true, "Safari is part of macOS.")
            }
        }
        var info = stat()
        if lstat(path, &info) == 0, info.st_flags & UInt32(0x0008_0000) != 0 {
            return (true, "Protected by System Integrity Protection.")
        }
        if candidates.contains(where: { CleanupFileSystem.isPath($0, inside: "/Applications/Utilities") }),
           let identifier = readInfoPlist(URL(fileURLWithPath: path))?["CFBundleIdentifier"] as? String,
           identifier.lowercased().hasPrefix("com.apple.") {
            return (true, "Apple application bundled with macOS (\(identifier)).")
        }
        return (false, nil)
    }

    /// Applications directly inside the search folders, or one folder level below them (such as
    /// `Utilities`), deduplicated and sorted by display name. Bundles are not entered. System-protected
    /// applications such as Safari are left out, so a quick pick list does not offer them; a bundle
    /// chosen another way is still checked by `scan` and refused there.
    public static func discoverInstalledApplications(environment: AppUninstallerEnvironment = .live) -> [InstalledApplicationSummary] {
        var seen = Set<String>()
        var result: [InstalledApplicationSummary] = []
        for bundle in applicationBundles(in: environment.applicationSearchDirectories) {
            let key = CleanupFileSystem.realPath(bundle.path) ?? bundle.path
            guard seen.insert(key).inserted else { continue }
            guard !isSystemProtectedApplication(bundle).protected else { continue }
            let metadata = metadata(forValidBundle: bundle)
            result.append(InstalledApplicationSummary(metadata: metadata, bundleSizeBytes: CleanupFileSystem.size(atPath: bundle.path).bytes))
        }
        return result.sorted {
            let order = $0.metadata.displayName.localizedCaseInsensitiveCompare($1.metadata.displayName)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    /// Finds the application bundle and the files it left in the Library folders and package receipts.
    public static func scan(applicationAt bundleURL: URL, environment: AppUninstallerEnvironment = .live) throws -> AppUninstallPlan {
        try validateBundle(bundleURL)
        let bundle = bundleURL.standardizedFileURL
        let protection = isSystemProtectedApplication(bundle)
        if protection.protected {
            throw AppUninstallerError.protectedSystemApplication(bundleURL, reason: protection.reason ?? "Protected system application.")
        }
        if let refusal = environment.protectedLocations.refusal(for: bundle.path) {
            throw AppUninstallerError.protectedLocation(refusal.path)
        }
        let metadata = metadata(forValidBundle: bundle)
        let matcher = ArtifactMatcher(metadata: metadata)
        var candidates: [Candidate] = [
            Candidate(path: bundle.path, category: .applicationBundle, reason: "Application bundle", strong: true, userDomain: true)
        ]
        var inaccessible: [URL] = []

        let userLocations: [(String, AppArtifactCategory)] = [
            ("Application Support", .applicationSupport), ("Caches", .caches), ("Preferences", .preferences),
            ("Preferences/ByHost", .preferences), ("Containers", .containers), ("Group Containers", .groupContainers),
            ("Logs", .logs), ("LaunchAgents", .launchAgents), ("Saved Application State", .savedState),
            ("HTTPStorages", .httpStorage), ("WebKit", .webKit), ("Application Scripts", .applicationScripts)
        ]
        let systemLocations: [(String, AppArtifactCategory)] = [
            ("Application Support", .applicationSupport), ("Caches", .caches), ("Preferences", .preferences),
            ("LaunchAgents", .launchAgents), ("LaunchDaemons", .launchDaemons), ("Logs", .logs)
        ]
        for (library, locations, userDomain) in [
            (environment.userLibraryDirectory, userLocations, true),
            (environment.systemLibraryDirectory, systemLocations, false)
        ] {
            for (relative, category) in locations {
                let root = library.appendingPathComponent(relative, isDirectory: true)
                switch CleanupFileSystem.list(root.path) {
                case .missing: continue
                case .inaccessible: inaccessible.append(root)
                case .entries(let names):
                    for name in names {
                        guard let match = matcher.match(name, category: category) else { continue }
                        candidates.append(Candidate(
                            path: root.appendingPathComponent(name).path, category: category,
                            reason: match.reason, strong: match.strong, userDomain: userDomain
                        ))
                    }
                }
            }
        }

        let receipts = receiptCandidates(matcher: matcher, environment: environment, inaccessible: &inaccessible)
        candidates.append(contentsOf: receipts)

        let artifacts = finalize(candidates, environment: environment)
        let running = runningProcesses(in: bundle, provider: environment.runningProcessesProvider)
        return AppUninstallPlan(metadata: metadata, artifacts: artifacts, runningProcesses: running, inaccessibleLocations: inaccessible)
    }

    /// The selected artifacts that may be moved to the Trash, without children of selected folders,
    /// and those refused as protected.
    public static func filterTrashableURLs(
        from artifacts: [AppArtifact],
        selectedIDs: Set<String>,
        protectedLocations: ProtectedLocations = ProtectedLocations()
    ) -> (trashable: [URL], skippedProtected: [URL]) {
        // Protected entries are set aside first, so a protected folder does not hide the entries inside it.
        let selected = CleanupFileSystem.unique(artifacts.filter { selectedIDs.contains($0.id) }.map(\.url))
        let refusals = protectedLocations.refusals(for: selected.map(\.path))
        var allowed: [URL] = [], skipped: [URL] = []
        for (url, refusal) in zip(selected, refusals) {
            if refusal != nil || isSystemProtectedApplication(url).protected || CleanupFileSystem.isRestricted(url.path) {
                skipped.append(url)
            } else {
                allowed.append(url)
            }
        }
        return (CleanupFileSystem.removingDescendants(allowed), skipped)
    }

    // MARK: Bundle reading

    static func validateBundle(_ bundleURL: URL) throws {
        let path = bundleURL.standardizedFileURL.path
        var link = stat()
        guard lstat(path, &link) == 0 else { throw AppUninstallerError.applicationDoesNotExist(bundleURL) }
        if link.st_mode & S_IFMT == S_IFLNK {
            var target = stat()
            guard stat(path, &target) == 0 else { throw AppUninstallerError.applicationDoesNotExist(bundleURL) }
            // Trashing a link would leave the real bundle behind; the bundle itself must be chosen.
            throw AppUninstallerError.notAnApplicationBundle(bundleURL)
        }
        guard link.st_mode & S_IFMT == S_IFDIR, bundleURL.pathExtension.lowercased() == "app" else {
            throw AppUninstallerError.notAnApplicationBundle(bundleURL)
        }
    }

    static func readInfoPlist(_ bundleURL: URL) -> [String: Any]? {
        let url = bundleURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    static func metadata(forValidBundle bundle: URL) -> AppBundleMetadata {
        let info = readInfoPlist(bundle) ?? [:]
        func string(_ key: String) -> String? {
            guard let value = info[key] as? String else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        var groups: [String] = []
        for key in ["com.apple.security.application-groups", "AppGroups", "GroupContainers"] {
            if let values = info[key] as? [String] { groups.append(contentsOf: values) }
            if let value = info[key] as? String { groups.append(value) }
        }
        var uniqueGroups: [String] = []
        for group in groups.map({ $0.trimmingCharacters(in: .whitespaces) }) where !group.isEmpty && !uniqueGroups.contains(group) {
            uniqueGroups.append(group)
        }
        let protection = isSystemProtectedApplication(bundle)
        return AppBundleMetadata(
            bundleURL: bundle,
            displayName: string("CFBundleDisplayName") ?? string("CFBundleName") ?? bundle.deletingPathExtension().lastPathComponent,
            bundleIdentifier: string("CFBundleIdentifier"),
            executableName: string("CFBundleExecutable"),
            version: string("CFBundleShortVersionString") ?? string("CFBundleVersion"),
            appGroupIdentifiers: uniqueGroups,
            isSystemProtected: protection.protected,
            systemProtectionReason: protection.reason
        )
    }

    /// `.app` directories in the folders and one folder level below them; links are not followed.
    static func applicationBundles(in directories: [URL]) -> [URL] {
        var result: [URL] = []
        for directory in directories {
            guard case .entries(let names) = CleanupFileSystem.list(directory.path) else { continue }
            for name in names where !name.hasPrefix(".") {
                let url = directory.appendingPathComponent(name, isDirectory: true)
                guard CleanupFileSystem.fileType(url.path) == S_IFDIR else { continue }
                if url.pathExtension.lowercased() == "app" {
                    result.append(url.standardizedFileURL)
                } else if case .entries(let inner) = CleanupFileSystem.list(url.path) {
                    for innerName in inner where !innerName.hasPrefix(".") && (innerName as NSString).pathExtension.lowercased() == "app" {
                        let innerURL = url.appendingPathComponent(innerName, isDirectory: true)
                        if CleanupFileSystem.fileType(innerURL.path) == S_IFDIR { result.append(innerURL.standardizedFileURL) }
                    }
                }
            }
        }
        return result
    }

    // MARK: Matching

    struct Candidate {
        let path: String
        let category: AppArtifactCategory
        let reason: String
        let strong: Bool
        let userDomain: Bool
        var alwaysUnselected = false
    }

    struct ArtifactMatcher {
        let bundleIdentifier: String?
        let groupIdentifiers: [String]
        let nameTokens: [String]
        let displayName: String

        init(metadata: AppBundleMetadata) {
            bundleIdentifier = metadata.bundleIdentifier?.lowercased()
            groupIdentifiers = metadata.appGroupIdentifiers.map { $0.lowercased() }
            displayName = metadata.displayName
            var tokens: [String] = []
            for raw in [metadata.displayName, metadata.executableName, metadata.bundleURL.deletingPathExtension().lastPathComponent] {
                guard let raw else { continue }
                let token = AppUninstaller.normalizedName(raw)
                if AppUninstaller.isUsableNameToken(token), !tokens.contains(token) { tokens.append(token) }
            }
            nameTokens = tokens
        }

        /// Whether `name` is the identifier or a dotted extension of it (`id.plist`, `id.helper`, `id.UUID.plist`).
        private static func matches(_ name: String, identifier: String) -> Bool {
            name == identifier || name.hasPrefix(identifier + ".")
        }

        /// `name` without a leading ten-character team identifier, as in `ABCDE12345.com.example.app`.
        private static func strippingTeamIdentifier(_ name: String) -> String? {
            let parts = name.split(separator: ".", maxSplits: 1)
            guard parts.count == 2, parts[0].count == 10, parts[0].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
            return String(parts[1])
        }

        func match(_ entryName: String, category: AppArtifactCategory) -> (strong: Bool, reason: String)? {
            let name = entryName.lowercased()
            if let id = bundleIdentifier {
                if Self.matches(name, identifier: id) {
                    return (true, "Matches bundle identifier \(id)")
                }
                if category == .groupContainers, let stripped = Self.strippingTeamIdentifier(name), Self.matches(stripped, identifier: id) {
                    return (true, "Group container for bundle identifier \(id)")
                }
            }
            for group in groupIdentifiers {
                if Self.matches(name, identifier: group) ||
                    (Self.strippingTeamIdentifier(name).map { Self.matches($0, identifier: group) } ?? false) {
                    return (true, "Matches declared app group \(group)")
                }
            }
            let keys = Set([AppUninstaller.normalizedName(entryName), AppUninstaller.normalizedName((entryName as NSString).deletingPathExtension)])
            if let token = nameTokens.first(where: { keys.contains($0) }) {
                return (false, "Name matches application name \(token)")
            }
            return nil
        }
    }

    static func normalizedName(_ value: String) -> String {
        String(value.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    static func isUsableNameToken(_ token: String) -> Bool {
        token.count >= 4 && !genericNameBlocklist.contains(token)
    }

    // MARK: Receipts

    static func receiptCandidates(matcher: ArtifactMatcher, environment: AppUninstallerEnvironment, inaccessible: inout [URL]) -> [Candidate] {
        guard let id = matcher.bundleIdentifier else { return [] }
        let root = environment.receiptsDirectory
        let names: [String]
        switch CleanupFileSystem.list(root.path) {
        case .missing: return []
        case .inaccessible: inaccessible.append(root); return []
        case .entries(let entries): names = entries
        }
        let idParts = id.split(separator: ".")
        let vendor = idParts.count >= 3 ? idParts.prefix(2).joined(separator: ".") + "." : nil
        func receiptMatches(_ base: String) -> Bool {
            let lower = base.lowercased()
            if lower == id || lower.hasPrefix(id + ".") { return true }
            guard let vendor, lower.hasPrefix(vendor) else { return false }
            let tail = normalizedName(String(lower.dropFirst(vendor.count)))
            return matcher.nameTokens.contains { tail.contains($0) }
        }
        var bases: [String: (plist: String?, bom: String?)] = [:]
        for name in names {
            let ext = (name as NSString).pathExtension.lowercased()
            guard ext == "plist" || ext == "bom" else { continue }
            let base = (name as NSString).deletingPathExtension
            guard receiptMatches(base) else { continue }
            var entry = bases[base] ?? (nil, nil)
            if ext == "plist" { entry.plist = name } else { entry.bom = name }
            bases[base] = entry
        }
        var result: [Candidate] = []
        for base in bases.keys.sorted() {
            let entry = bases[base]!
            var installPrefix = "/"
            if let plistName = entry.plist {
                let url = root.appendingPathComponent(plistName)
                let receipt = (try? Data(contentsOf: url)).flatMap {
                    (try? PropertyListSerialization.propertyList(from: $0, format: nil)) as? [String: Any]
                }
                if let packageID = receipt?["PackageIdentifier"] as? String, !receiptMatches(packageID) { continue }
                if let prefix = receipt?["InstallPrefixPath"] as? String, !prefix.isEmpty {
                    installPrefix = prefix.hasPrefix("/") ? prefix : "/" + prefix
                }
                result.append(Candidate(path: url.path, category: .pkgReceiptFiles, reason: "Installer receipt \(base)",
                                        strong: true, userDomain: false, alwaysUnselected: true))
            }
            if let bomName = entry.bom {
                let url = root.appendingPathComponent(bomName)
                result.append(Candidate(path: url.path, category: .pkgReceiptFiles, reason: "Installer bill of materials \(base)",
                                        strong: true, userDomain: false, alwaysUnselected: true))
                for path in installedPaths(fromBOM: url, installPrefix: installPrefix) {
                    result.append(Candidate(path: path, category: .pkgReceiptFiles, reason: "Installed by package \(base)",
                                            strong: false, userDomain: false, alwaysUnselected: true))
                }
            }
        }
        return result
    }

    /// Runs `/usr/bin/lsbom -f -s` on one receipt bill of materials.
    static func installedPaths(fromBOM bomURL: URL, installPrefix: String) -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/lsbom")
        process.arguments = ["-f", "-s", bomURL.path]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return [] }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return [] }
        return parseBOMListing(String(decoding: data, as: UTF8.self), installPrefix: installPrefix)
    }

    /// Absolute, existing paths from `lsbom` output. Lines with `..`, paths in system folders, and
    /// missing entries are dropped. At most `limit` paths are returned.
    static func parseBOMListing(_ listing: String, installPrefix: String = "/", limit: Int = 5000) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        let prefix = URL(fileURLWithPath: installPrefix.isEmpty ? "/" : installPrefix).standardizedFileURL.path
        for rawLine in listing.split(whereSeparator: \.isNewline) {
            guard result.count < limit else { break }
            let line = rawLine.split(separator: "\t", maxSplits: 1).first.map(String.init) ?? ""
            guard !line.isEmpty else { continue }
            let components = line.split(separator: "/", omittingEmptySubsequences: true)
            guard !components.contains(".."), !components.isEmpty else { continue }
            let relative = components.filter { $0 != "." }.joined(separator: "/")
            guard !relative.isEmpty else { continue }
            let absolute = prefix == "/" ? "/" + relative : prefix + "/" + relative
            guard !systemPathPrefixes.contains(where: { CleanupFileSystem.isPath(absolute, inside: $0) }) else { continue }
            guard CleanupFileSystem.fileType(absolute) != nil, seen.insert(absolute).inserted else { continue }
            result.append(absolute)
        }
        return result
    }

    // MARK: Finishing

    static func finalize(_ candidates: [Candidate], environment: AppUninstallerEnvironment) -> [AppArtifact] {
        // One candidate per path, preferring a strong match.
        var best: [String: Candidate] = [:]
        for candidate in candidates {
            let path = URL(fileURLWithPath: candidate.path).standardizedFileURL.path
            if let existing = best[path], existing.strong || !candidate.strong { continue }
            best[path] = candidate
        }
        let paths = best.keys.sorted()
        let refusals = environment.protectedLocations.refusals(for: paths)
        let allowed = zip(paths, refusals).compactMap { path, refusal -> URL? in
            guard refusal == nil, !systemPathPrefixes.contains(where: { CleanupFileSystem.isPath(path, inside: $0) }),
                  !CleanupFileSystem.isRestricted(path) else { return nil }
            return URL(fileURLWithPath: path)
        }
        var artifacts: [AppArtifact] = []
        for path in CleanupFileSystem.removingDescendants(allowed).map(\.path) {
            guard let candidate = best[path] else { continue }
            let elevation = CleanupFileSystem.requiresElevation(path)
            let selected = candidate.strong && candidate.userDomain && !elevation && !candidate.alwaysUnselected
            artifacts.append(AppArtifact(
                url: URL(fileURLWithPath: path),
                category: candidate.category,
                sizeBytes: CleanupFileSystem.size(atPath: path).bytes,
                matchReason: candidate.reason,
                isSelectedByDefault: selected,
                requiresElevation: elevation
            ))
        }
        return artifacts.sorted { lhs, rhs in
            let lhsOrder = AppArtifactCategory.allCases.firstIndex(of: lhs.category)!
            let rhsOrder = AppArtifactCategory.allCases.firstIndex(of: rhs.category)!
            return lhsOrder == rhsOrder ? lhs.id < rhs.id : lhsOrder < rhsOrder
        }
    }

    static func runningProcesses(in bundle: URL, provider: () -> [RunningProcessMatch]) -> [RunningProcessMatch] {
        var roots = [bundle.standardizedFileURL.path]
        if let resolved = CleanupFileSystem.realPath(bundle.path), !roots.contains(resolved) { roots.append(resolved) }
        return provider().filter { process in
            roots.contains { CleanupFileSystem.isPath(process.executablePath, inside: $0) }
        }
    }
}

// MARK: - File system helpers shared by the uninstaller and the cleaner

enum CleanupFileSystem {
    enum Listing {
        case missing
        case inaccessible
        case entries([String])
    }

    /// The names in a folder, sorted, without following a link at `path` itself.
    static func list(_ path: String) -> Listing {
        guard let type = fileType(path) else { return .missing }
        guard type == S_IFDIR else { return .missing }
        guard let directory = opendir(path) else {
            return (errno == EACCES || errno == EPERM) ? .inaccessible : .missing
        }
        defer { closedir(directory) }
        var names: [String] = []
        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: entry.pointee.d_name)) {
                    String(cString: $0)
                }
            }
            if name != ".", name != ".." { names.append(name) }
        }
        return .entries(names.sorted())
    }

    /// The `S_IFMT` bits of the entry itself (a link is a link), or nil when it does not exist.
    static func fileType(_ path: String) -> mode_t? {
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_mode & S_IFMT : nil
    }

    static func modificationDate(_ path: String) -> Date? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000)
    }

    /// The bytes of the regular files at or under `path`. Links are never followed and count as
    /// nothing, so a link to a large folder (or a broken link) adds no size. `rootInaccessible`
    /// is true when `path` is a folder that cannot be read.
    static func size(atPath path: String) -> (bytes: UInt64, rootInaccessible: Bool) {
        var info = stat()
        guard lstat(path, &info) == 0 else { return (0, false) }
        switch info.st_mode & S_IFMT {
        case S_IFREG: return (UInt64(max(0, info.st_size)), false)
        case S_IFDIR: break
        default: return (0, false)
        }
        var total: UInt64 = 0
        var pending = [path]
        var first = true
        var rootInaccessible = false
        var seenInodes = Set<[UInt64]>()
        while let directory = pending.popLast() {
            let listing = list(directory)
            guard case .entries(let names) = listing else {
                if first, case .inaccessible = listing { rootInaccessible = true }
                first = false
                continue
            }
            first = false
            for name in names {
                let child = directory + "/" + name
                var childInfo = stat()
                guard lstat(child, &childInfo) == 0 else { continue }
                switch childInfo.st_mode & S_IFMT {
                case S_IFDIR:
                    pending.append(child)
                case S_IFREG:
                    if childInfo.st_nlink > 1, !seenInodes.insert([UInt64(childInfo.st_dev), UInt64(childInfo.st_ino)]).inserted { continue }
                    total &+= UInt64(max(0, childInfo.st_size))
                default:
                    continue
                }
            }
        }
        return (total, rootInaccessible)
    }

    static func realPath(_ path: String) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        return realpath(path, &buffer) == nil ? nil : String(cString: buffer)
    }

    /// Whether `path` is `folder` or inside it.
    static func isPath(_ path: String, inside folder: String) -> Bool {
        if folder == "/" { return path.hasPrefix("/") }
        let folder = folder.hasSuffix("/") ? String(folder.dropLast()) : folder
        return path == folder || path.hasPrefix(folder + "/")
    }

    /// Whether System Integrity Protection marks the entry as restricted (`SF_RESTRICTED`).
    static func isRestricted(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_flags & UInt32(0x0008_0000) != 0
    }

    /// Whether moving the entry needs administrator rights: its folder is not writable, or it
    /// belongs to root while this process does not run as root.
    static func requiresElevation(_ path: String) -> Bool {
        let parent = (path as NSString).deletingLastPathComponent
        if access(parent, W_OK) != 0 { return true }
        var info = stat()
        return lstat(path, &info) == 0 && info.st_uid == 0 && getuid() != 0
    }

    /// The standardized URLs without duplicates, in their first order.
    static func unique(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        return urls.map(\.standardizedFileURL).filter { seen.insert($0.path).inserted }
    }

    /// The URLs without duplicates and without any URL inside another URL of the list, in path order.
    static func removingDescendants(_ urls: [URL]) -> [URL] {
        let standardized = urls.map(\.standardizedFileURL)
        var kept = Set<String>()
        var result: [URL] = []
        for url in standardized.sorted(by: { $0.path.count == $1.path.count ? $0.path < $1.path : $0.path.count < $1.path.count }) {
            let path = url.path
            var ancestor = path
            var covered = false
            while true {
                if kept.contains(ancestor) { covered = true; break }
                let parent = (ancestor as NSString).deletingLastPathComponent
                if parent == ancestor || parent.isEmpty { break }
                ancestor = parent
            }
            if covered { continue }
            kept.insert(path)
            result.append(url)
        }
        return result.sorted { $0.path < $1.path }
    }
}
