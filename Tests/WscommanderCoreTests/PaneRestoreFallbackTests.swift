import Foundation
import XCTest
@testable import WscommanderCore

final class PaneRestoreFallbackTests: XCTestCase {
    private let home = URL(fileURLWithPath: "/Users/tester", isDirectory: true)

    func testDeletedLocalFolderFallsBackToNearestExistingAncestor() {
        let existing: Set<String> = ["/Users/tester", "/Users/tester/Projects"]
        let next = PaneRestoreFallback.next(
            after: .local(URL(fileURLWithPath: "/Users/tester/Projects/gone/deeper", isDirectory: true)),
            home: home, directoryExists: { existing.contains($0.path) }, fileExists: { _ in false }
        )
        XCTAssertEqual(next, .local(URL(fileURLWithPath: "/Users/tester/Projects", isDirectory: true)))
    }

    func testUnmountedVolumeFallsBackToHomeInsteadOfVolumesOrRoot() {
        let next = PaneRestoreFallback.next(
            after: .local(URL(fileURLWithPath: "/Volumes/USB/Photos", isDirectory: true)),
            home: home, directoryExists: { ["/", "/Volumes", "/Users/tester"].contains($0.path) }, fileExists: { _ in false }
        )
        XCTAssertEqual(next, .local(home))
    }

    func testResidualUnmountedVolumeDirectoryFallsBackToHome() {
        let existing: Set<String> = ["/", "/Volumes", "/Volumes/X", "/Volumes/X/stale", "/Users/tester"]
        for saved in ["/Volumes/X/docs", "/Volumes/X/stale/docs"] {
            let next = PaneRestoreFallback.next(
                after: .local(URL(fileURLWithPath: saved, isDirectory: true)), home: home,
                directoryExists: { existing.contains($0.path) }, fileExists: { _ in false }, isMountPoint: { _ in false }
            )
            XCTAssertEqual(next, .local(home), saved)
        }
        let archive = PaneLocation.archive(archiveURL: URL(fileURLWithPath: "/Volumes/X/bundle.zip"), innerPath: "docs")
        XCTAssertEqual(PaneRestoreFallback.next(after: archive, home: home, directoryExists: { existing.contains($0.path) },
                                                fileExists: { _ in false }, isMountPoint: { _ in false }), .local(home))
    }

    func testMountedVolumeFallsBackToNearestAncestorOnThatVolume() {
        let existing: Set<String> = ["/", "/Volumes", "/Volumes/X", "/Users/tester"]
        var probed: [String] = []
        let next = PaneRestoreFallback.next(
            after: .local(URL(fileURLWithPath: "/Volumes/X/docs/old", isDirectory: true)), home: home,
            directoryExists: { existing.contains($0.path) }, fileExists: { _ in false },
            isMountPoint: { probed.append($0.path); return $0.path == "/Volumes/X" }
        )
        XCTAssertEqual(next, .local(URL(fileURLWithPath: "/Volumes/X", isDirectory: true)))
        XCTAssertEqual(probed, ["/Volumes/X"])
    }

    func testTrackerAppliesUnmountedVolumeCheck() {
        let tab = UUID()
        let saved = PaneLocation.local(URL(fileURLWithPath: "/Volumes/X/docs", isDirectory: true))
        var tracker = PaneRestoreTracker(tabIDs: [tab])
        XCTAssertTrue(tracker.beginLoad(tab: tab, destination: saved, isReload: true))
        XCTAssertEqual(tracker.loadFailed(tab: tab, location: saved, isMissing: true, home: home,
                                          directoryExists: { ["/Volumes/X", "/Users/tester"].contains($0.path) },
                                          fileExists: { _ in false }, isMountPoint: { _ in false }), .local(home))
    }

    func testIsMountPointDistinguishesMountsFromOrdinaryDirectories() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertFalse(PaneRestoreFallback.isMountPoint(root))
        XCTAssertFalse(PaneRestoreFallback.isMountPoint(root.appendingPathComponent("missing")))
        XCTAssertTrue(PaneRestoreFallback.isMountPoint(URL(fileURLWithPath: "/", isDirectory: true)))
    }

    func testFailedHomeHasNoFurtherFallback() {
        XCTAssertNil(PaneRestoreFallback.next(after: .local(home), home: home,
                                              directoryExists: { _ in true }, fileExists: { _ in true }))
    }

    func testExistingArchiveStepsToInnerParent() {
        let archive = URL(fileURLWithPath: "/Users/tester/bundle.zip")
        let next = PaneRestoreFallback.next(
            after: .archive(archiveURL: archive, innerPath: "docs/old"), home: home,
            directoryExists: { _ in true }, fileExists: { $0 == archive }
        )
        XCTAssertEqual(next, .archive(archiveURL: archive, innerPath: "docs"))
    }

    func testMissingArchiveFallsBackToContainingFolder() {
        let archive = URL(fileURLWithPath: "/Users/tester/Downloads/bundle.zip")
        let next = PaneRestoreFallback.next(
            after: .archive(archiveURL: archive, innerPath: "docs"), home: home,
            directoryExists: { $0.path == "/Users/tester/Downloads" }, fileExists: { _ in false }
        )
        XCTAssertEqual(next, .local(URL(fileURLWithPath: "/Users/tester/Downloads", isDirectory: true)))
    }

    func testRemoteStepsToParentThenHomeAtRoot() {
        XCTAssertEqual(PaneRestoreFallback.next(after: .remote(profileID: "p", path: "/srv/www/gone"), home: home),
                       .remote(profileID: "p", path: "/srv/www"))
        XCTAssertEqual(PaneRestoreFallback.next(after: .remote(profileID: "p", path: "/srv"), home: home),
                       .remote(profileID: "p", path: "/"))
        XCTAssertEqual(PaneRestoreFallback.next(after: .remote(profileID: "p", path: "/"), home: home), .local(home))
    }

    func testRealFilesystemDeletedDirectoryResolvesToSurvivingParent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let kept = root.appendingPathComponent("kept", isDirectory: true)
        let removed = kept.appendingPathComponent("removed", isDirectory: true)
        try FileManager.default.createDirectory(at: removed, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.removeItem(at: removed)
        XCTAssertEqual(PaneRestoreFallback.next(after: .local(removed), home: home), .local(kept.standardizedFileURL))
    }

    // MARK: - Missing-location classification

    private let anyError = NSError(domain: "test", code: 1)

    func testLocalLocationIsMissingOnlyWhenNothingOrAFileIsThere() {
        let url = URL(fileURLWithPath: "/Users/tester/folder", isDirectory: true)
        XCTAssertTrue(PaneRestoreFallback.isLocationMissing(.local(url), error: anyError, probe: { _ in .missing }))
        XCTAssertTrue(PaneRestoreFallback.isLocationMissing(.local(url), error: anyError, probe: { _ in .file }))
        XCTAssertFalse(PaneRestoreFallback.isLocationMissing(.local(url), error: anyError, probe: { _ in .directory }))
        XCTAssertFalse(PaneRestoreFallback.isLocationMissing(.local(url), error: anyError, probe: { _ in .inaccessible }))
    }

    func testArchiveLocationIsMissingOnlyWhenTheArchiveFileIsGone() {
        let location = PaneLocation.archive(archiveURL: URL(fileURLWithPath: "/Users/tester/a.zip"), innerPath: "docs")
        XCTAssertTrue(PaneRestoreFallback.isLocationMissing(location, error: anyError, probe: { _ in .missing }))
        XCTAssertTrue(PaneRestoreFallback.isLocationMissing(location, error: anyError, probe: { _ in .directory }))
        XCTAssertFalse(PaneRestoreFallback.isLocationMissing(location, error: anyError, probe: { _ in .file }))
        XCTAssertFalse(PaneRestoreFallback.isLocationMissing(location, error: anyError, probe: { _ in .inaccessible }))
    }

    func testRemoteLocationIsMissingOnlyForConfirmedNotFound() {
        let location = PaneLocation.remote(profileID: "p", path: "/srv/gone")
        XCTAssertTrue(PaneRestoreFallback.isLocationMissing(location, error: RemoteFileSystemError.notFound("/srv/gone")))
        let kept: [Error] = [
            RemoteFileSystemError.authenticationFailed, RemoteFileSystemError.connectionLost("reset"),
            RemoteFileSystemError.permissionDenied("/srv/gone"), RemoteFileSystemError.io("timeout"), anyError
        ]
        for error in kept { XCTAssertFalse(PaneRestoreFallback.isLocationMissing(location, error: error), "\(error)") }
    }

    func testRealFilesystemPermissionDeniedFolderIsNotMissing() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let locked = root.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? FileManager.default.removeItem(at: root)
        }
        let denied = POSIXError(.EACCES)
        XCTAssertEqual(PaneRestoreFallback.probe(locked), .directory)
        XCTAssertFalse(PaneRestoreFallback.isLocationMissing(.local(locked), error: denied))
        // Inside an unsearchable folder nothing can be confirmed missing, so the saved location is kept.
        XCTAssertEqual(PaneRestoreFallback.probe(locked.appendingPathComponent("gone")), .inaccessible)
        XCTAssertFalse(PaneRestoreFallback.isLocationMissing(.local(locked.appendingPathComponent("gone")), error: denied))
        let file = root.appendingPathComponent("file.txt")
        try Data().write(to: file)
        XCTAssertEqual(PaneRestoreFallback.probe(file.appendingPathComponent("child")), .missing)
    }

    // MARK: - Per-tab restore eligibility

    private let missing = PaneLocation.local(URL(fileURLWithPath: "/Users/tester/gone", isDirectory: true))
    private let surviving = { (url: URL) in url.path == "/Users/tester" }

    func testRestoredTabFallsBackOnFirstReloadAndFollowsFallbackChain() {
        let tab = UUID()
        var tracker = PaneRestoreTracker(tabIDs: [tab])
        XCTAssertTrue(tracker.beginLoad(tab: tab, destination: missing, isReload: true))
        let next = tracker.loadFailed(tab: tab, location: missing, isMissing: true, home: home,
                                      directoryExists: surviving, fileExists: { _ in false })
        XCTAssertEqual(next, .local(home))
        XCTAssertTrue(tracker.beginLoad(tab: tab, destination: .local(home), isReload: false))
        tracker.loadCommitted(tab: tab)
        XCTAssertFalse(tracker.beginLoad(tab: tab, destination: .local(home), isReload: true))
    }

    func testFailureThatIsNotMissingConsumesEligibilityWithoutFallback() {
        let tab = UUID()
        var tracker = PaneRestoreTracker(tabIDs: [tab])
        XCTAssertTrue(tracker.beginLoad(tab: tab, destination: missing, isReload: true))
        XCTAssertNil(tracker.loadFailed(tab: tab, location: missing, isMissing: false, home: home))
        XCTAssertFalse(tracker.beginLoad(tab: tab, destination: missing, isReload: true))
    }

    func testRefreshAfterCommittedLoadAndNavigationNeverFallsBack() {
        let tabA = UUID(), tabB = UUID()
        let locationB = PaneLocation.local(URL(fileURLWithPath: "/Users/tester/b", isDirectory: true))
        var tracker = PaneRestoreTracker(tabIDs: [tabA, tabB])
        XCTAssertTrue(tracker.beginLoad(tab: tabA, destination: missing, isReload: true))
        tracker.loadCommitted(tab: tabA)
        XCTAssertFalse(tracker.beginLoad(tab: tabA, destination: locationB, isReload: false))
        XCTAssertFalse(tracker.beginLoad(tab: tabA, destination: locationB, isReload: true))
        XCTAssertTrue(tracker.beginLoad(tab: tabB, destination: locationB, isReload: true))
    }

    func testNavigatingBeforeTheFirstLoadFinishesConsumesEligibility() {
        let tab = UUID()
        var tracker = PaneRestoreTracker(tabIDs: [tab])
        XCTAssertTrue(tracker.beginLoad(tab: tab, destination: missing, isReload: true))
        XCTAssertFalse(tracker.beginLoad(tab: tab, destination: .local(home), isReload: false))
        XCTAssertFalse(tracker.beginLoad(tab: tab, destination: missing, isReload: true))
    }

    func testTabsSharingAMissingLocationEachFallBack() {
        let first = UUID(), second = UUID()
        var tracker = PaneRestoreTracker(tabIDs: [first, second])
        for tab in [first, second] {
            XCTAssertTrue(tracker.beginLoad(tab: tab, destination: missing, isReload: true))
            XCTAssertEqual(tracker.loadFailed(tab: tab, location: missing, isMissing: true, home: home,
                                              directoryExists: surviving, fileExists: { _ in false }), .local(home))
            XCTAssertTrue(tracker.beginLoad(tab: tab, destination: .local(home), isReload: false))
            tracker.loadCommitted(tab: tab)
        }
    }

    func testUnrestoredTabsAreNeverEligible() {
        var tracker = PaneRestoreTracker(tabIDs: [UUID()])
        XCTAssertFalse(tracker.beginLoad(tab: UUID(), destination: missing, isReload: true))
    }

    func testPaneTabIDsFollowTabsThroughCreateMoveAndClose() {
        let a = PaneLocation.local(URL(fileURLWithPath: "/a")), b = PaneLocation.local(URL(fileURLWithPath: "/b"))
        var tabs = PaneTabs(locations: [a, b], activeIndex: 0, home: .local(home))
        let original = tabs.ids
        XCTAssertEqual(Set(original).count, 2)
        tabs.createTab(at: a)
        let created = tabs.activeID
        XCTAssertFalse(original.contains(created))
        tabs.moveTab(from: 2, to: 0)
        XCTAssertEqual(tabs.ids, [created] + original)
        XCTAssertEqual(tabs.activeID, created)
        tabs.switchToTab(at: 1)
        tabs.closeActiveTab()
        XCTAssertEqual(tabs.ids, [created, original[1]])
        XCTAssertEqual(tabs.navigations.map(\.location), [a, b])
    }
}
