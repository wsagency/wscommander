import Foundation
import XCTest
@testable import WscommanderCore

final class FullDiskAccessTests: XCTestCase {
    private var temporaryRoot: URL!

    override func setUpWithError() throws {
        temporaryRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("wsc-fda-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let temporaryRoot, FileManager.default.fileExists(atPath: temporaryRoot.path) {
            try? FileManager.default.contentsOfDirectory(at: temporaryRoot, includingPropertiesForKeys: nil).forEach {
                try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: $0.path)
            }
            try? FileManager.default.removeItem(at: temporaryRoot)
        }
    }

    func testCheckStatusWithReadableMissingAndUnreadableProbes() throws {
        let missingFile = temporaryRoot.appendingPathComponent("missing.db")
        let readableFile = temporaryRoot.appendingPathComponent("readable.txt")
        let lockedFile = temporaryRoot.appendingPathComponent("locked.txt")
        let readableDir = temporaryRoot.appendingPathComponent("readable-dir", isDirectory: true)
        let lockedDir = temporaryRoot.appendingPathComponent("locked-dir", isDirectory: true)

        try Data("ok".utf8).write(to: readableFile)
        try Data("secret".utf8).write(to: lockedFile)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedFile.path)
        try FileManager.default.createDirectory(at: readableDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: lockedDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedDir.path)

        XCTAssertEqual(FullDiskAccessInspector.checkStatus(probePaths: [missingFile]), .notGranted)
        XCTAssertEqual(FullDiskAccessInspector.checkStatus(probePaths: [lockedFile]), .notGranted)
        XCTAssertEqual(FullDiskAccessInspector.checkStatus(probePaths: [lockedDir]), .notGranted)
        XCTAssertEqual(FullDiskAccessInspector.checkStatus(probePaths: [missingFile, lockedFile, readableFile]), .granted)
        XCTAssertEqual(FullDiskAccessInspector.checkStatus(probePaths: [lockedDir, readableDir]), .granted)
    }

    func testIsPermissionDeniedErrorDetectsDirectAndNestedPermissionErrors() {
        XCTAssertTrue(FullDiskAccessInspector.isPermissionDeniedError(POSIXError(.EPERM)))
        XCTAssertTrue(FullDiskAccessInspector.isPermissionDeniedError(POSIXError(.EACCES)))
        XCTAssertTrue(FullDiskAccessInspector.isPermissionDeniedError(CocoaError(.fileReadNoPermission)))
        XCTAssertTrue(FullDiskAccessInspector.isPermissionDeniedError(NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))))
        XCTAssertTrue(FullDiskAccessInspector.isPermissionDeniedError(NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))))
        XCTAssertTrue(FullDiskAccessInspector.isPermissionDeniedError(NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)))

        let nested = NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileReadUnknownError,
            userInfo: [NSUnderlyingErrorKey: POSIXError(.EPERM)]
        )
        XCTAssertTrue(FullDiskAccessInspector.isPermissionDeniedError(nested))

        XCTAssertFalse(FullDiskAccessInspector.isPermissionDeniedError(POSIXError(.ENOENT)))
        XCTAssertFalse(FullDiskAccessInspector.isPermissionDeniedError(CocoaError(.fileNoSuchFile)))
    }

    func testShouldPresentOnboardingOnLaunchRespectsCompletionAndTestGuards() {
        XCTAssertTrue(FullDiskAccessInspector.shouldPresentOnboardingOnLaunch(
            completedVersion: 0,
            environment: [:],
            arguments: ["/Applications/WS Commander.app/Contents/MacOS/Wscommander"]
        ))

        XCTAssertFalse(FullDiskAccessInspector.shouldPresentOnboardingOnLaunch(
            completedVersion: FullDiskAccessInspector.currentOnboardingVersion,
            environment: [:],
            arguments: []
        ))

        for envKey in [
            "WSCOMMANDER_SMOKE_HOME",
            "WSCOMMANDER_DISABLE_ONBOARDING",
            "XCTestConfigurationFilePath",
            "XCTestBundlePath",
            "XCTestSessionIdentifier",
        ] {
            XCTAssertFalse(
                FullDiskAccessInspector.shouldPresentOnboardingOnLaunch(
                    completedVersion: 0,
                    environment: [envKey: "1"],
                    arguments: []
                ),
                "Expected \(envKey) to suppress launch onboarding."
            )
        }

        XCTAssertFalse(FullDiskAccessInspector.shouldPresentOnboardingOnLaunch(
            completedVersion: 0,
            environment: [:],
            arguments: ["Wscommander", "-UITesting"]
        ))
        XCTAssertFalse(FullDiskAccessInspector.shouldPresentOnboardingOnLaunch(
            completedVersion: 0,
            environment: [:],
            arguments: ["Wscommander", "-XCTest"]
        ))
    }
}
