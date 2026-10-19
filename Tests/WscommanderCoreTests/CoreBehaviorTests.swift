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

final class PaneTabsTests: XCTestCase {
    func testTabsKeepIndependentNavigationHistoriesWhenSwitching() throws {
        let home = URL(fileURLWithPath: "/Users/test", isDirectory: true)
        var tabs = PaneTabs(paths: ["/tmp/left", "/tmp/right"], activeIndex: 0, home: home)
        let left = try XCTUnwrap(tabs.activeNavigation.prepare(.open(URL(fileURLWithPath: "/tmp/left/child", isDirectory: true))))
        var navigation = tabs.activeNavigation
        _ = try navigation.commit(left)
        tabs.activeNavigation = navigation
        XCTAssertTrue(tabs.switchToTab(at: 1))
        XCTAssertEqual(tabs.activeNavigation.location.path, "/tmp/right")
        XCTAssertNil(try tabs.activeNavigation.prepare(.back))
        XCTAssertTrue(tabs.switchToTab(at: 0))
        XCTAssertEqual(tabs.activeNavigation.location.path, "/tmp/left/child")
        XCTAssertNotNil(try tabs.activeNavigation.prepare(.back))
    }

    func testClosingActiveTabSelectsAdjacentTabAndCannotCloseLastTab() {
        var tabs = PaneTabs(paths: ["/tmp/one", "/tmp/two", "/tmp/three"], activeIndex: 1, home: URL(fileURLWithPath: "/Users/test", isDirectory: true))
        XCTAssertTrue(tabs.closeActiveTab())
        XCTAssertEqual(tabs.activeIndex, 1)
        XCTAssertEqual(tabs.activeNavigation.location.path, "/tmp/three")
        XCTAssertTrue(tabs.closeActiveTab())
        XCTAssertEqual(tabs.activeIndex, 0)
        XCTAssertFalse(tabs.closeActiveTab())
        XCTAssertEqual(tabs.navigations.map { $0.location.path }, ["/tmp/one"])
        XCTAssertFalse(tabs.switchToTab(at: 4))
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
    func testSortHeaderToggleUsesTypedColumn() {
        XCTAssertEqual(DirectorySort.nameAscending.toggled(for: .extension), .extensionAscending)
        XCTAssertEqual(DirectorySort.extensionAscending.toggled(for: .extension), .extensionDescending)
        XCTAssertEqual(DirectorySort.extensionDescending.toggled(for: .size), .sizeAscending)
    }
    func testSortingByExtensionSizeAndDateKeepsDirectoriesFirst() {
        let entries = [
            FileEntry(url: URL(fileURLWithPath: "/x/b.txt"), name: "b.txt", isDirectory: false, size: 5, modifiedAt: Date(timeIntervalSince1970: 20)),
            FileEntry(url: URL(fileURLWithPath: "/x/a.md"), name: "a.md", isDirectory: false, size: 1, modifiedAt: Date(timeIntervalSince1970: 10)),
            FileEntry(url: URL(fileURLWithPath: "/x/folder"), name: "folder", isDirectory: true, size: 0, modifiedAt: nil)
        ]
        XCTAssertEqual(DirectoryView(entries: entries, sort: .extensionAscending, filter: "").entries.map(\.name), ["folder", "a.md", "b.txt"])
        XCTAssertEqual(DirectoryView(entries: entries, sort: .sizeDescending, filter: "").entries.map(\.name), ["folder", "b.txt", "a.md"])
        XCTAssertEqual(DirectoryView(entries: entries, sort: .dateAscending, filter: "").entries.map(\.name), ["folder", "a.md", "b.txt"])
        XCTAssertEqual(DirectoryView(entries: entries, sort: .extensionDescending, filter: "").entries.map(\.name), ["folder", "b.txt", "a.md"])
        XCTAssertEqual(DirectoryView(entries: entries, sort: .sizeAscending, filter: "").entries.map(\.name), ["folder", "a.md", "b.txt"])
        XCTAssertEqual(DirectoryView(entries: entries, sort: .dateDescending, filter: "").entries.map(\.name), ["folder", "b.txt", "a.md"])
    }

    func testSortingByAttributesAndToggle() {
        let entries = [
            FileEntry(url: URL(fileURLWithPath: "/x/write.txt"), name: "write.txt", isDirectory: false, size: 1, modifiedAt: nil, attributes: "-rw--"),
            FileEntry(url: URL(fileURLWithPath: "/x/read.txt"), name: "read.txt", isDirectory: false, size: 1, modifiedAt: nil, attributes: "-r---")
        ]
        XCTAssertEqual(DirectorySort.nameAscending.toggled(for: .attributes), .attributesAscending)
        XCTAssertEqual(DirectorySort.attributesAscending.toggled(for: .attributes), .attributesDescending)
        XCTAssertEqual(DirectoryView(entries: entries, sort: .attributesAscending, filter: "").entries.map(\.name), ["read.txt", "write.txt"])
    }

    func testLocalListingPopulatesModeAttributesAndMetadata() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("fixture".utf8).write(to: directory.appendingPathComponent("visible.txt"))
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("folder"), withIntermediateDirectories: false)
        try Data("hidden".utf8).write(to: directory.appendingPathComponent(".hidden"))

        let entries = try await LocalDirectoryListing().list(directory)
        let file = try XCTUnwrap(entries.first { $0.name == "visible.txt" })
        let folder = try XCTUnwrap(entries.first { $0.name == "folder" })
        let hidden = try XCTUnwrap(entries.first { $0.name == ".hidden" })
        XCTAssertEqual(file.size, 7)
        XCTAssertNotNil(file.modifiedAt)
        XCTAssertTrue(file.attributes.hasPrefix("-"))
        XCTAssertTrue(file.attributes.contains("r"))
        XCTAssertTrue(folder.isDirectory)
        XCTAssertTrue(folder.attributes.hasPrefix("d"))
        XCTAssertTrue(hidden.attributes.contains("h"))
    }


    func testWildcardPatternsSupportMultiplePatternsAndQuestionMark() {
        let matcher = FileNamePattern.Matcher(patterns: "*.md; *.txt")
        XCTAssertTrue(matcher.matches("Notes.TXT"))
        XCTAssertFalse(matcher.matches("notes.log"))
        let anyCharacter = FileNamePattern.Matcher(patterns: "a?.log")
        XCTAssertTrue(anyCharacter.matches("a1.log"))
        XCTAssertFalse(anyCharacter.matches("abc.log"))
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
final class LocalDirectoryListingParityTests: XCTestCase {
    func testBulkListingMatchesFileManagerMetadataAndPreservesNames() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let file = directory.appendingPathComponent("regular.bin")
        try Data("sized payload".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o751, .modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: file.path)
        let folder = directory.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let hidden = directory.appendingPathComponent(".hidden")
        try Data("hidden".utf8).write(to: hidden)
        let nfdName = "cafe\u{301}.txt"
        let unicode = directory.appendingPathComponent(nfdName)
        try Data("unicode".utf8).write(to: unicode)
        try FileManager.default.createSymbolicLink(atPath: directory.appendingPathComponent("file-link").path, withDestinationPath: file.path)
        try FileManager.default.createSymbolicLink(atPath: directory.appendingPathComponent("folder-link").path, withDestinationPath: folder.path)

        let expectedNames = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .map(\.lastPathComponent)
        let entries = try await LocalDirectoryListing().list(directory)
        XCTAssertEqual(Set(entries.map(\.name)), Set(expectedNames))
        XCTAssertEqual(entries.count, expectedNames.count)

        let values = try file.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
        let entry = try XCTUnwrap(entries.first { $0.name == file.lastPathComponent })
        XCTAssertEqual(entry.url, directory.appendingPathComponent(file.lastPathComponent, isDirectory: false))
        XCTAssertEqual(entry.isDirectory, values.isDirectory ?? false)
        XCTAssertEqual(entry.size, Int64(values.fileSize ?? -1))
        XCTAssertEqual(entry.modifiedAt, values.contentModificationDate)
        XCTAssertEqual(entry.attributes, "-rwx")

        let folderEntry = try XCTUnwrap(entries.first { $0.name == "folder" })
        XCTAssertTrue(folderEntry.isDirectory)
        XCTAssertEqual(folderEntry.size, 0)
        XCTAssertTrue(folderEntry.attributes.hasPrefix("d"))
        let hiddenEntry = try XCTUnwrap(entries.first { $0.name == ".hidden" })
        XCTAssertTrue(hiddenEntry.attributes.contains("h"))
        let fileLink = try XCTUnwrap(entries.first { $0.name == "file-link" })
        XCTAssertFalse(fileLink.isDirectory)
        XCTAssertTrue(fileLink.attributes.hasSuffix("l"))
        XCTAssertEqual(fileLink.size, Int64(try FileManager.default.destinationOfSymbolicLink(atPath: fileLink.url.path).utf8.count))
        let folderLink = try XCTUnwrap(entries.first { $0.name == "folder-link" })
        XCTAssertTrue(folderLink.isDirectory)
        XCTAssertTrue(folderLink.attributes.hasSuffix("l"))
        XCTAssertEqual(folderLink.size, Int64(try FileManager.default.destinationOfSymbolicLink(atPath: folderLink.url.path).utf8.count))
    }

    func testEmptyDirectoryAndPreCancelledListing() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let emptyEntries = try await LocalDirectoryListing().list(directory)
        XCTAssertTrue(emptyEntries.isEmpty)

        let task = Task { try await LocalDirectoryListing().list(directory) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancelled listing")
        } catch is CancellationError {
        }
    }
}

final class WorkspacePersistenceTests: XCTestCase {
    func testCurrentWorkspaceRoundTripsPaneLocationsAndWindowState() throws {
        let store = WorkspaceStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("workspace.json"))
        let original = WorkspaceState(
            leftPath: "/tmp/left-active", rightPath: "/tmp/right",
            leftSort: .extensionAscending, rightSort: .sizeDescending,
            windowX: 320, windowY: 120, windowWidth: 1180, windowHeight: 720,
            showHiddenFiles: true, leftTabPaths: ["/tmp/left", "/tmp/left-active"],
            rightTabPaths: ["/tmp/right"], leftActiveTabIndex: 1
        )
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
        XCTAssertEqual(state.leftSort, .nameAscending)
        XCTAssertEqual(state.rightSort, .nameAscending)
        XCTAssertFalse(state.showHiddenFiles)
    }
    func testVersionsOneThroughThreeMigrateToSingleTabs() throws {
        for version in 1...3 {
            let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("workspace.json")
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let json = #"{"version":\#(version),"leftPath":"/tmp/left-v\#(version)","rightPath":"/tmp/right-v\#(version)","sort":"nameDescending","showHiddenFiles":true,"recentPaths":["/tmp/recent"]}"#
            try Data(json.utf8).write(to: fileURL)

            let state = try WorkspaceStore(fileURL: fileURL).load()
            XCTAssertEqual(state.leftTabPaths, ["/tmp/left-v\(version)"])
            XCTAssertEqual(state.rightTabPaths, ["/tmp/right-v\(version)"])
            XCTAssertEqual(state.leftActiveTabIndex, 0)
            XCTAssertEqual(state.rightActiveTabIndex, 0)
            XCTAssertEqual(state.leftSort, .nameDescending)
            XCTAssertEqual(state.rightSort, .nameDescending)
            XCTAssertTrue(state.showHiddenFiles)
            XCTAssertEqual(state.recentPaths, ["/tmp/recent"])
        }
    }
    func testVersionFourWorkspaceMigratesOneSortToBothPanes() throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("workspace.json")
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let json = #"{"version":4,"leftPath":"/tmp/left","rightPath":"/tmp/right","leftTabPaths":["/tmp/left"],"rightTabPaths":["/tmp/right"],"leftActiveTabIndex":0,"rightActiveTabIndex":0,"sort":"sizeDescending"}"#
        try Data(json.utf8).write(to: fileURL)
        let state = try WorkspaceStore(fileURL: fileURL).load()
        XCTAssertEqual(state.leftSort, .sizeDescending)
        XCTAssertEqual(state.rightSort, .sizeDescending)
    }
    func testVersionFiveRequiresTwoValidPaneSortsAndDoesNotWriteLegacySort() throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("workspace.json")
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let store = WorkspaceStore(fileURL: fileURL)
        try store.save(WorkspaceState(leftPath: "/tmp/left", rightPath: "/tmp/right", leftSort: .dateAscending, rightSort: .sizeDescending))
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any])
        XCTAssertNil(document["sort"])
        XCTAssertEqual(document["leftSort"] as? String, DirectorySort.dateAscending.rawValue)
        XCTAssertEqual(document["rightSort"] as? String, DirectorySort.sizeDescending.rawValue)

        let common = #""version":5,"leftPath":"/tmp/left","rightPath":"/tmp/right","leftTabPaths":["/tmp/left"],"rightTabPaths":["/tmp/right"],"leftActiveTabIndex":0,"rightActiveTabIndex":0,"#
        for sortFields in [#""leftSort":"dateAscending""#, #""leftSort":"unknown","rightSort":"sizeDescending""#] {
            try Data("{\(common)\(sortFields)}".utf8).write(to: fileURL)
            XCTAssertThrowsError(try store.load()) { error in
                XCTAssertEqual(error as? WorkspaceStoreError, .invalidDocument)
            }
        }
    }
}
