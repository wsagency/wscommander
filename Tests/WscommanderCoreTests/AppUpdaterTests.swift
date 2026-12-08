import CryptoKit
import Foundation
import XCTest
@testable import WscommanderCore

final class AppUpdaterTests: XCTestCase {
    func testAppVersionParsingAndComparison() throws {
        let v10 = try XCTUnwrap(AppVersion(string: "1.0.10", build: 11))
        let v11 = try XCTUnwrap(AppVersion(string: "v1.0.11 Beta", build: 12))
        let v10NewerBuild = try XCTUnwrap(AppVersion(string: "V1.0.10", build: 12))
        let v10NoBuild = try XCTUnwrap(AppVersion(string: "1.0.10"))

        XCTAssertLessThan(v10, v11)
        XCTAssertLessThan(v10, v10NewerBuild)
        XCTAssertEqual(v10, v10NoBuild)
        XCTAssertFalse(v10 < v10NoBuild)
        XCTAssertNil(AppVersion(string: ""))
        XCTAssertNil(AppVersion(string: "Beta"))
        XCTAssertNil(AppVersion(string: "1.0.beta"))
    }

    func testDecodeManifestValidAndRejectsUntrustedOrMalformedPayloads() throws {
        let validSHA = String(repeating: "a", count: 64)
        let validJSON = Data("""
        {
          "product": "WS Commander",
          "version": "1.0.11",
          "stage": "Beta",
          "versionLabel": "1.0.11 Beta",
          "build": "12",
          "releaseDate": "2026-12-05",
          "minMacOS": "13.0",
          "downloadUrl": "https://github.com/wsagency/wscommander/releases/download/v1.0.11/WS-Commander-1.0.11-universal-notarized.zip",
          "downloadFile": "WS-Commander-1.0.11-universal-notarized.zip",
          "sha256": "\(validSHA.uppercased())",
          "releaseNotesUrl": "https://github.com/wsagency/wscommander/releases/tag/v1.0.11"
        }
        """.utf8)

        let release = try AppUpdateRelease.decodeManifest(from: validJSON)
        XCTAssertEqual(release.version, "1.0.11")
        XCTAssertEqual(release.versionLabel, "1.0.11 Beta")
        XCTAssertEqual(release.build, 12)
        XCTAssertEqual(release.sha256, validSHA)
        XCTAssertEqual(release.downloadFile, "WS-Commander-1.0.11-universal-notarized.zip")

        let httpURLJSON = Data("""
        {"version":"1.0.11","downloadUrl":"http://github.com/wsagency/wscommander/releases/download/v1.0.11/a.zip","sha256":"\(validSHA)"}
        """.utf8)
        XCTAssertThrowsError(try AppUpdateRelease.decodeManifest(from: httpURLJSON)) { error in
            XCTAssertEqual(error as? AppUpdateError, .untrustedDownloadURL("http://github.com/wsagency/wscommander/releases/download/v1.0.11/a.zip"))
        }

        let untrustedHostJSON = Data("""
        {"version":"1.0.11","downloadUrl":"https://evil.example.com/wscommander.zip","sha256":"\(validSHA)"}
        """.utf8)
        XCTAssertThrowsError(try AppUpdateRelease.decodeManifest(from: untrustedHostJSON)) { error in
            XCTAssertEqual(error as? AppUpdateError, .untrustedDownloadURL("https://evil.example.com/wscommander.zip"))
        }

        let fileURLJSON = Data("""
        {"version":"1.0.11","downloadUrl":"file:///tmp/wscommander.zip","sha256":"\(validSHA)"}
        """.utf8)
        XCTAssertThrowsError(try AppUpdateRelease.decodeManifest(from: fileURLJSON)) { error in
            guard case .untrustedDownloadURL = error as? AppUpdateError else {
                return XCTFail("Unexpected error: \(error)")
            }
        }

        let badSHAJSON = Data("""
        {"version":"1.0.11","downloadUrl":"https://github.com/a/b.zip","sha256":"deadbeef"}
        """.utf8)
        XCTAssertThrowsError(try AppUpdateRelease.decodeManifest(from: badSHAJSON)) { error in
            XCTAssertEqual(error as? AppUpdateError, .invalidChecksumFormat)
        }
    }

    func testAutomaticCheckPolicyRespectsIntervalToggleAndTestEnvironments() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        XCTAssertFalse(UpdateCheckPolicy.shouldRunAutomaticCheck(
            isEnabled: false,
            lastCheckDate: nil,
            now: now,
            environment: [:],
            arguments: []
        ))
        XCTAssertTrue(UpdateCheckPolicy.shouldRunAutomaticCheck(
            isEnabled: true,
            lastCheckDate: nil,
            now: now,
            environment: [:],
            arguments: []
        ))
        XCTAssertFalse(UpdateCheckPolicy.shouldRunAutomaticCheck(
            isEnabled: true,
            lastCheckDate: now.addingTimeInterval(-3600),
            now: now,
            environment: [:],
            arguments: []
        ))
        XCTAssertTrue(UpdateCheckPolicy.shouldRunAutomaticCheck(
            isEnabled: true,
            lastCheckDate: now.addingTimeInterval(-UpdateCheckPolicy.automaticCheckInterval - 1),
            now: now,
            environment: [:],
            arguments: []
        ))

        for envKey in ["WSCOMMANDER_SMOKE_HOME", "WSCOMMANDER_DISABLE_AUTO_UPDATE", "XCTestConfigurationFilePath"] {
            XCTAssertFalse(UpdateCheckPolicy.shouldRunAutomaticCheck(
                isEnabled: true,
                lastCheckDate: nil,
                now: now,
                environment: [envKey: "1"],
                arguments: []
            ), envKey)
        }
        XCTAssertFalse(UpdateCheckPolicy.shouldRunAutomaticCheck(
            isEnabled: true,
            lastCheckDate: nil,
            now: now,
            environment: [:],
            arguments: ["-UITesting"]
        ))
    }

    func testMacOSCompatibilityComparison() {
        let macOS14 = OperatingSystemVersion(majorVersion: 14, minorVersion: 2, patchVersion: 0)
        XCTAssertTrue(UpdateCheckPolicy.isMacOSCompatible(minMacOS: nil, currentVersion: macOS14))
        XCTAssertTrue(UpdateCheckPolicy.isMacOSCompatible(minMacOS: "13.0", currentVersion: macOS14))
        XCTAssertTrue(UpdateCheckPolicy.isMacOSCompatible(minMacOS: "14.2", currentVersion: macOS14))
        XCTAssertFalse(UpdateCheckPolicy.isMacOSCompatible(minMacOS: "15.0", currentVersion: macOS14))
        XCTAssertFalse(UpdateCheckPolicy.isMacOSCompatible(minMacOS: "14.2.1", currentVersion: macOS14))
    }

    func testEvaluateOutcomesForUpdateUpToDateSkippedAndIncompatible() {
        let sha = String(repeating: "b", count: 64)
        let url = URL(string: "https://github.com/wsagency/wscommander/releases/download/v1.0.11/WS-Commander-1.0.11-universal-notarized.zip")!
        let release = AppUpdateRelease(
            version: "1.0.11",
            stage: "Beta",
            versionLabel: "1.0.11 Beta",
            build: 12,
            minMacOS: "13.0",
            downloadURL: url,
            downloadFile: "WS-Commander-1.0.11-universal-notarized.zip",
            sha256: sha
        )
        let os14 = OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0)

        XCTAssertEqual(
            AppUpdateChecker.evaluate(
                release: release,
                currentVersion: "1.0.10",
                currentBuild: 11,
                skippedVersion: nil,
                userInitiated: false,
                currentOSVersion: os14
            ),
            .updateAvailable(release)
        )

        XCTAssertEqual(
            AppUpdateChecker.evaluate(
                release: release,
                currentVersion: "1.0.11",
                currentBuild: 12,
                skippedVersion: nil,
                userInitiated: false,
                currentOSVersion: os14
            ),
            .upToDate(currentVersion: "1.0.11", currentBuild: 12, latestVersion: "1.0.11")
        )

        XCTAssertEqual(
            AppUpdateChecker.evaluate(
                release: release,
                currentVersion: "1.0.10",
                currentBuild: 11,
                skippedVersion: "1.0.11",
                userInitiated: false,
                currentOSVersion: os14
            ),
            .skipped(release)
        )

        XCTAssertEqual(
            AppUpdateChecker.evaluate(
                release: release,
                currentVersion: "1.0.10",
                currentBuild: 11,
                skippedVersion: "1.0.11",
                userInitiated: true,
                currentOSVersion: os14
            ),
            .updateAvailable(release)
        )

        let os12 = OperatingSystemVersion(majorVersion: 12, minorVersion: 7, patchVersion: 0)
        XCTAssertEqual(
            AppUpdateChecker.evaluate(
                release: release,
                currentVersion: "1.0.10",
                currentBuild: 11,
                skippedVersion: nil,
                userInitiated: true,
                currentOSVersion: os12
            ),
            .incompatibleMacOS(release, required: "13.0")
        )
    }

    func testSHA256AndBundleMetadataVerification() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wscommander-updater-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("payload.zip")
        let payload = Data("wscommander-update-payload".utf8)
        try payload.write(to: fileURL)
        let expectedHex = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        try AppUpdateVerifier.verifySHA256(of: fileURL, expectedHex: expectedHex)

        let tamperedHex = String(repeating: expectedHex.first == "0" ? "1" : "0", count: 64)
        XCTAssertThrowsError(try AppUpdateVerifier.verifySHA256(of: fileURL, expectedHex: tamperedHex)) { error in
            XCTAssertEqual(error as? AppUpdateError, .checksumMismatch(expected: tamperedHex, actual: expectedHex))
        }

        let appURL = tempDir.appendingPathComponent("WS Commander.app", isDirectory: true)
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contentsURL, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": AppUpdateVerifier.expectedBundleIdentifier,
            "CFBundleShortVersionString": "1.0.11",
            "CFBundleVersion": "12",
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: contentsURL.appendingPathComponent("Info.plist"))

        try AppUpdateVerifier.verifyBundleMetadata(appURL: appURL, expectedVersion: "1.0.11")

        XCTAssertThrowsError(
            try AppUpdateVerifier.verifyBundleMetadata(appURL: appURL, expectedBundleIdentifier: "com.other.App", expectedVersion: "1.0.11")
        ) { error in
            XCTAssertEqual(error as? AppUpdateError, .bundleIdentifierMismatch(expected: "com.other.App", actual: AppUpdateVerifier.expectedBundleIdentifier))
        }

        XCTAssertThrowsError(
            try AppUpdateVerifier.verifyBundleMetadata(appURL: appURL, expectedVersion: "1.0.12")
        ) { error in
            XCTAssertEqual(error as? AppUpdateError, .versionMismatch(expected: "1.0.12", actual: "1.0.11"))
        }
    }

    func testExtractArchiveAcceptsValidBundleAndRejectsSymlinkBundle() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wscommander-zip-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let srcDir = tempDir.appendingPathComponent("src", isDirectory: true)
        let appDir = srcDir.appendingPathComponent("WS Commander.app/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        try Data("ok".utf8).write(to: appDir.appendingPathComponent("marker.txt"))

        let zipURL = tempDir.appendingPathComponent("update.zip")
        let dittoZip = Process()
        dittoZip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        dittoZip.arguments = ["-c", "-k", "--keepParent", srcDir.appendingPathComponent("WS Commander.app").path, zipURL.path]
        try dittoZip.run()
        dittoZip.waitUntilExit()
        XCTAssertEqual(dittoZip.terminationStatus, 0)

        let extractDir = tempDir.appendingPathComponent("out", isDirectory: true)
        let extracted = try AppUpdateVerifier.extractArchive(zipURL: zipURL, into: extractDir)
        XCTAssertEqual(extracted.lastPathComponent, "WS Commander.app")
        XCTAssertTrue(FileManager.default.fileExists(atPath: extracted.appendingPathComponent("Contents/marker.txt").path))

        // Symlinked .app bundle must be rejected
        let symlinkSrc = tempDir.appendingPathComponent("sym-src", isDirectory: true)
        try FileManager.default.createDirectory(at: symlinkSrc, withIntermediateDirectories: true)
        let realOutside = tempDir.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: realOutside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: symlinkSrc.appendingPathComponent("WS Commander.app"),
            withDestinationURL: realOutside
        )
        let symZipURL = tempDir.appendingPathComponent("sym.zip")
        let dittoSym = Process()
        dittoSym.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        dittoSym.arguments = ["-c", "-k", "--keepParent", symlinkSrc.appendingPathComponent("WS Commander.app").path, symZipURL.path]
        try dittoSym.run()
        dittoSym.waitUntilExit()
        XCTAssertEqual(dittoSym.terminationStatus, 0)

        let symExtractDir = tempDir.appendingPathComponent("sym-out", isDirectory: true)
        XCTAssertThrowsError(try AppUpdateVerifier.extractArchive(zipURL: symZipURL, into: symExtractDir)) { error in
            XCTAssertEqual(error as? AppUpdateError, .missingAppBundleInArchive)
        }
    }

    func testCanReplaceBundleAndEndToEndSwapPlusRollback() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wscommander-swap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let targetApp = tempDir.appendingPathComponent("WS Commander.app", isDirectory: true)
        try FileManager.default.createDirectory(at: targetApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try Data("v10".utf8).write(to: targetApp.appendingPathComponent("Contents/version.txt"))

        XCTAssertTrue(AppUpdateInstaller.canReplaceBundle(at: targetApp))
        XCTAssertFalse(AppUpdateInstaller.canReplaceBundle(at: tempDir.appendingPathComponent("NotAnApp.txt")))
        XCTAssertFalse(AppUpdateInstaller.canReplaceBundle(at: URL(fileURLWithPath: "/private/var/folders/xx/T/AppTranslocation/1234/d/WS Commander.app")))

        let extractRoot = tempDir.appendingPathComponent("extract", isDirectory: true)
        let verifiedNewApp = extractRoot.appendingPathComponent("WS Commander.app", isDirectory: true)
        try FileManager.default.createDirectory(at: verifiedNewApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try Data("v11".utf8).write(to: verifiedNewApp.appendingPathComponent("Contents/version.txt"))

        // Use a non-existent PID so wait loop returns immediately.
        let pending = try AppUpdateInstaller.prepareReplacement(
            verifiedAppURL: verifiedNewApp,
            targetAppURL: targetApp,
            stagingRootURL: extractRoot,
            parentPID: 999_999
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: extractRoot.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pending.stagedAppURL.path))

        // Execute relaunch helper synchronously via /bin/sh with launch_flag=0 to verify atomic swap & cleanup.
        let scriptSource = AppUpdateInstaller.relaunchScriptSource()
        XCTAssertTrue(scriptSource.contains("trap '' HUP"))
        XCTAssertTrue(scriptSource.contains("lsregister"))

        let scriptFile = tempDir.appendingPathComponent("relaunch.sh")
        try scriptSource.write(to: scriptFile, atomically: true, encoding: .utf8)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [
            scriptFile.path,
            "999999",
            pending.stagedAppURL.path,
            pending.targetAppURL.path,
            pending.stagingRootURL.path,
            "0",
        ]
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)
        XCTAssertEqual(
            try String(contentsOf: targetApp.appendingPathComponent("Contents/version.txt"), encoding: .utf8),
            "v11"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: pending.stagingRootURL.path))

        // Rollback check: missing staged bundle leaves target intact with original contents.
        let missingStaged = tempDir.appendingPathComponent("does-not-exist.app", isDirectory: true)
        let rollbackScript = tempDir.appendingPathComponent("rollback.sh")
        try AppUpdateInstaller.relaunchScriptSource().write(to: rollbackScript, atomically: true, encoding: .utf8)
        let failProc = Process()
        failProc.executableURL = URL(fileURLWithPath: "/bin/sh")
        failProc.arguments = [
            rollbackScript.path,
            "999999",
            missingStaged.path,
            targetApp.path,
            tempDir.appendingPathComponent("unused-stage").path,
            "0",
        ]
        try failProc.run()
        failProc.waitUntilExit()
        XCTAssertNotEqual(failProc.terminationStatus, 0)
        XCTAssertEqual(
            try String(contentsOf: targetApp.appendingPathComponent("Contents/version.txt"), encoding: .utf8),
            "v11"
        )
    }

    func testLegacyGeneralSettingsDefaultsAutomaticallyCheckForUpdatesToTrue() throws {
        let legacyJSON = Data("""
        {
          "showHiddenFiles": true,
          "confirmDestructiveOperations": false,
          "quickSearchMode": "typeSelect"
        }
        """.utf8)
        let decoded = try JSONDecoder().decode(GeneralSettings.self, from: legacyJSON)
        XCTAssertTrue(decoded.showHiddenFiles)
        XCTAssertFalse(decoded.confirmDestructiveOperations)
        XCTAssertEqual(decoded.quickSearchMode, .typeSelect)
        XCTAssertTrue(decoded.automaticallyCheckForUpdates)
    }

    func testVerifyCodeSignatureEnforcesInlineRequirement() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wscommander-codesign-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let appURL = tempDir.appendingPathComponent("TestApp.app", isDirectory: true)
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        let macOSURL = contentsURL.appendingPathComponent("MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOSURL, withIntermediateDirectories: true)

        let plist: [String: Any] = [
            "CFBundleIdentifier": "io.wsagency.Wscommander.test",
            "CFBundleExecutable": "TestApp",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.0.0",
            "CFBundleVersion": "1",
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: contentsURL.appendingPathComponent("Info.plist"))

        let executableURL = macOSURL.appendingPathComponent("TestApp")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: executableURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executableURL.path)

        let removeSig = Process()
        removeSig.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        removeSig.arguments = ["--remove-signature", executableURL.path]
        try removeSig.run()
        removeSig.waitUntilExit()
        XCTAssertEqual(removeSig.terminationStatus, 0)

        let matchingRequirement = #"identifier "io.wsagency.Wscommander.test""#
        XCTAssertThrowsError(try AppUpdateVerifier.verifyCodeSignature(appURL: appURL, requirement: matchingRequirement)) { error in
            guard case .signatureVerificationFailed = error as? AppUpdateError else {
                return XCTFail("Unexpected error for unsigned app: \(error)")
            }
        }

        let adHocSign = Process()
        adHocSign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        adHocSign.arguments = ["--force", "--sign", "-", "--identifier", "io.wsagency.Wscommander.test", appURL.path]
        try adHocSign.run()
        adHocSign.waitUntilExit()
        XCTAssertEqual(adHocSign.terminationStatus, 0)

        try AppUpdateVerifier.verifyCodeSignature(appURL: appURL, requirement: matchingRequirement)
        try AppUpdateVerifier.verifyCodeSignature(appURL: appURL, requirement: "=\(matchingRequirement)")

        let wrongRequirement = #"identifier "io.wsagency.OtherApp""#
        XCTAssertThrowsError(try AppUpdateVerifier.verifyCodeSignature(appURL: appURL, requirement: wrongRequirement)) { error in
            guard case .signatureVerificationFailed = error as? AppUpdateError else {
                return XCTFail("Unexpected error for mismatched requirement: \(error)")
            }
        }

        for emptyRequirement in ["   ", "="] {
            XCTAssertThrowsError(try AppUpdateVerifier.verifyCodeSignature(appURL: appURL, requirement: emptyRequirement)) { error in
                guard case .signatureVerificationFailed = error as? AppUpdateError else {
                    return XCTFail("Unexpected error for empty requirement: \(error)")
                }
            }
        }
    }

    func testAutomationCommandPolicyDeniesCheckForUpdates() {
        XCTAssertTrue(AutomationCommandPolicy.deniedCommands.contains("application.checkForUpdates"))
        XCTAssertFalse(AutomationCommandPolicy.allowedCommands.contains("application.checkForUpdates"))
    }
}
