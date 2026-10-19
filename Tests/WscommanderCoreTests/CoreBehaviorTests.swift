import Foundation
import XCTest
import WscommanderCore

final class PaneNavigationTests: XCTestCase {
    func testBackForwardAndHomeRestoreLocations() throws {
        var navigation = PaneNavigation(location: URL(fileURLWithPath: "/tmp", isDirectory: true), home: URL(fileURLWithPath: "/Users/test", isDirectory: true))
        let one = try XCTUnwrap(navigation.prepare(.open(URL(fileURLWithPath: "/tmp/one", isDirectory: true))))
        _ = try navigation.commit(one)
        let two = try XCTUnwrap(navigation.prepare(.open(URL(fileURLWithPath: "/tmp/two", isDirectory: true))))
        _ = try navigation.commit(two)

        let backOne = try XCTUnwrap(navigation.prepare(.back))
        XCTAssertEqual(try navigation.commit(backOne).path, "/tmp/one")
        let backRoot = try XCTUnwrap(navigation.prepare(.back))
        XCTAssertEqual(try navigation.commit(backRoot).path, "/tmp")
        XCTAssertNil(try navigation.prepare(.back))
        let forwardOne = try XCTUnwrap(navigation.prepare(.forward))
        XCTAssertEqual(try navigation.commit(forwardOne).path, "/tmp/one")
        let forwardTwo = try XCTUnwrap(navigation.prepare(.forward))
        XCTAssertEqual(try navigation.commit(forwardTwo).path, "/tmp/two")
        XCTAssertNil(try navigation.prepare(.forward))
        let home = try XCTUnwrap(navigation.prepare(.home))
        XCTAssertEqual(try navigation.commit(home).path, "/Users/test")
        XCTAssertEqual(navigation.recentLocations.map(\.path), ["/tmp", "/tmp/one", "/tmp/two", "/Users/test"])
    }

    func testUncommittedPathNavigationLeavesLocationAndHistoryUntouched() throws {
        let navigation = PaneNavigation(location: URL(fileURLWithPath: "/tmp/start", isDirectory: true), home: URL(fileURLWithPath: "/Users/test", isDirectory: true))
        let pending = try XCTUnwrap(navigation.prepare(.open(URL(fileURLWithPath: "/tmp/missing", isDirectory: true))))

        XCTAssertEqual(pending.destination.path, "/tmp/missing")
        XCTAssertEqual(navigation.location.path, "/tmp/start")
        XCTAssertEqual(navigation.recentLocations.map(\.path), ["/tmp/start"])
        XCTAssertNil(try navigation.prepare(.back))
    }

    func testStaleNavigationPlanCannotReplaceNewerCommittedLocation() throws {
        var navigation = PaneNavigation(location: URL(fileURLWithPath: "/tmp/start", isDirectory: true), home: URL(fileURLWithPath: "/Users/test", isDirectory: true))
        let stale = try XCTUnwrap(navigation.prepare(.open(URL(fileURLWithPath: "/tmp/slow", isDirectory: true))))
        let current = try XCTUnwrap(navigation.prepare(.open(URL(fileURLWithPath: "/tmp/fast", isDirectory: true))))
        _ = try navigation.commit(current)

        XCTAssertThrowsError(try navigation.commit(stale)) { error in
            XCTAssertEqual(error as? NavigationError, .stalePlan)
        }
        XCTAssertEqual(navigation.location.path, "/tmp/fast")
    }

    func testOpeningAfterGoingBackDiscardsForwardHistory() throws {
        var navigation = PaneNavigation(location: URL(fileURLWithPath: "/tmp/a", isDirectory: true), home: URL(fileURLWithPath: "/Users/test", isDirectory: true))
        _ = try navigation.commit(XCTUnwrap(navigation.prepare(.open(URL(fileURLWithPath: "/tmp/b", isDirectory: true)))))
        _ = try navigation.commit(XCTUnwrap(navigation.prepare(.back)))
        _ = try navigation.commit(XCTUnwrap(navigation.prepare(.open(URL(fileURLWithPath: "/tmp/c", isDirectory: true)))))

        XCTAssertNil(try navigation.prepare(.forward))
        XCTAssertEqual(navigation.location.path, "/tmp/c")
    }
}

final class DirectoryViewTests: XCTestCase {
    func testSortingIsDeterministicAndDirectoriesPrecedeFiles() {
        let entries = [
            FileEntry(url: URL(fileURLWithPath: "/x/z.txt"), name: "z.txt", isDirectory: false, size: 5, modifiedAt: nil),
            FileEntry(url: URL(fileURLWithPath: "/x/beta"), name: "beta", isDirectory: true, size: 0, modifiedAt: nil),
            FileEntry(url: URL(fileURLWithPath: "/x/Alpha"), name: "Alpha", isDirectory: true, size: 0, modifiedAt: nil),
            FileEntry(url: URL(fileURLWithPath: "/x/a.txt"), name: "a.txt", isDirectory: false, size: 1, modifiedAt: nil)
        ]

        XCTAssertEqual(DirectoryView(entries: entries, sort: .nameAscending, filter: "").entries.map(\.name), ["Alpha", "beta", "a.txt", "z.txt"])
        XCTAssertEqual(DirectoryView(entries: entries, sort: .nameDescending, filter: "").entries.map(\.name), ["beta", "Alpha", "z.txt", "a.txt"])
    }

    func testQuickFilterMatchesNamesWithoutChangingBackingSnapshot() {
        let entries = [
            FileEntry(url: URL(fileURLWithPath: "/x/Report.txt"), name: "Report.txt", isDirectory: false, size: 1, modifiedAt: nil),
            FileEntry(url: URL(fileURLWithPath: "/x/notes.md"), name: "notes.md", isDirectory: false, size: 1, modifiedAt: nil)
        ]

        let view = DirectoryView(entries: entries, sort: .nameAscending, filter: "REP")
        XCTAssertEqual(view.entries.map(\.name), ["Report.txt"])
        XCTAssertEqual(entries.count, 2)
    }
}

final class WorkspacePersistenceTests: XCTestCase {
    func testCurrentWorkspaceRoundTripsPaneLocationsAndWindowState() throws {
        let store = WorkspaceStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("workspace.json"))
        let original = WorkspaceState(leftPath: "/tmp/left", rightPath: "/tmp/right", sort: .nameDescending, windowX: 320, windowY: 120, windowWidth: 1180, windowHeight: 720, showHiddenFiles: true)
        try store.save(original)

        XCTAssertEqual(try store.load(), original)
    }

    func testVersionOneWorkspaceMigratesMissingPreferencesToDefaults() throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("workspace.json")
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"version":1,"leftPath":"/tmp/left","rightPath":"/tmp/right"}"#.utf8).write(to: fileURL)

        let state = try WorkspaceStore(fileURL: fileURL).load()
        XCTAssertEqual(state.leftPath, "/tmp/left")
        XCTAssertEqual(state.rightPath, "/tmp/right")
        XCTAssertEqual(state.sort, .nameAscending)
        XCTAssertFalse(state.showHiddenFiles)
    }
}
