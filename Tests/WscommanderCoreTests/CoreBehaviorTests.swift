import Foundation
import XCTest
import WscommanderCore

final class PaneNavigationTests: XCTestCase {
    private func local(_ path: String) -> PaneLocation { .local(URL(fileURLWithPath: path, isDirectory: true)) }
    func testBackForwardAndHomeRestoreLocations() throws {
        var navigation = PaneNavigation(location: local("/tmp"), home: local("/Users/test"))
        _ = try navigation.commit(XCTUnwrap(navigation.prepare(.openLocation(local("/tmp/one")))))
        _ = try navigation.commit(XCTUnwrap(navigation.prepare(.openLocation(local("/tmp/two")))))
        XCTAssertEqual(try navigation.commit(XCTUnwrap(navigation.prepare(.back))), local("/tmp/one"))
        XCTAssertEqual(try navigation.commit(XCTUnwrap(navigation.prepare(.back))), local("/tmp"))
        XCTAssertNil(try navigation.prepare(.back))
        XCTAssertEqual(try navigation.commit(XCTUnwrap(navigation.prepare(.forward))), local("/tmp/one"))
        XCTAssertEqual(try navigation.commit(XCTUnwrap(navigation.prepare(.forward))), local("/tmp/two"))
        XCTAssertNil(try navigation.prepare(.forward))
        XCTAssertEqual(try navigation.commit(XCTUnwrap(navigation.prepare(.home))), local("/Users/test"))
        XCTAssertEqual(navigation.recentLocations, [local("/tmp"), local("/tmp/one"), local("/tmp/two"), local("/Users/test")])
    }

    func testUncommittedLocationNavigationLeavesLocationAndHistoryUntouched() throws {
        let navigation = PaneNavigation(location: local("/tmp/start"), home: local("/Users/test"))
        let pending = try XCTUnwrap(navigation.prepare(.openLocation(local("/tmp/missing"))))
        XCTAssertEqual(pending.destination, local("/tmp/missing"))
        XCTAssertEqual(navigation.location, local("/tmp/start"))
        XCTAssertEqual(navigation.recentLocations, [local("/tmp/start")])
        XCTAssertNil(try navigation.prepare(.back))
    }

    func testStaleNavigationPlanCannotReplaceNewerCommittedLocation() throws {
        var navigation = PaneNavigation(location: local("/tmp/start"), home: local("/Users/test"))
        let stale = try XCTUnwrap(navigation.prepare(.openLocation(local("/tmp/slow"))))
        let current = try XCTUnwrap(navigation.prepare(.openLocation(local("/tmp/fast"))))
        _ = try navigation.commit(current)
        XCTAssertThrowsError(try navigation.commit(stale)) { error in
            XCTAssertEqual(error as? NavigationError, .stalePlan)
        }
        XCTAssertEqual(navigation.location, local("/tmp/fast"))
    }

    func testOpeningAfterGoingBackDiscardsForwardHistory() throws {
        var navigation = PaneNavigation(location: local("/tmp/a"), home: local("/Users/test"))
        _ = try navigation.commit(XCTUnwrap(navigation.prepare(.openLocation(local("/tmp/b")))))
        _ = try navigation.commit(XCTUnwrap(navigation.prepare(.back)))
        _ = try navigation.commit(XCTUnwrap(navigation.prepare(.openLocation(local("/tmp/c")))))
        XCTAssertNil(try navigation.prepare(.forward))
        XCTAssertEqual(navigation.location, local("/tmp/c"))
    }
}

final class PaneTabsTests: XCTestCase {
    private func local(_ path: String) -> PaneLocation { .local(URL(fileURLWithPath: path, isDirectory: true)) }
    func testTabsKeepIndependentNavigationHistoriesWhenSwitching() throws {
        var tabs = PaneTabs(locations: [local("/tmp/left"), local("/tmp/right")], activeIndex: 0, home: local("/Users/test"))
        let left = try XCTUnwrap(tabs.activeNavigation.prepare(.openLocation(local("/tmp/left/child"))))
        var navigation = tabs.activeNavigation
        _ = try navigation.commit(left)
        tabs.activeNavigation = navigation
        XCTAssertTrue(tabs.switchToTab(at: 1))
        XCTAssertEqual(tabs.activeNavigation.location, local("/tmp/right"))
        XCTAssertNil(try tabs.activeNavigation.prepare(.back))
        XCTAssertTrue(tabs.switchToTab(at: 0))
        XCTAssertEqual(tabs.activeNavigation.location, local("/tmp/left/child"))
        XCTAssertNotNil(try tabs.activeNavigation.prepare(.back))
    }
    func testClosingActiveTabSelectsAdjacentTabAndCannotCloseLastTab() {
        var tabs = PaneTabs(locations: [local("/tmp/one"), local("/tmp/two"), local("/tmp/three")], activeIndex: 1, home: local("/Users/test"))
        XCTAssertTrue(tabs.closeActiveTab())
        XCTAssertEqual(tabs.activeIndex, 1)
        XCTAssertEqual(tabs.activeNavigation.location, local("/tmp/three"))
        XCTAssertTrue(tabs.closeActiveTab())
        XCTAssertEqual(tabs.activeIndex, 0)
        XCTAssertFalse(tabs.closeActiveTab())
        XCTAssertEqual(tabs.navigations.map(\.location), [local("/tmp/one")])
        XCTAssertFalse(tabs.switchToTab(at: 4))
    }
    func testViewModesStayWithTheirTabsWhenTabsChange() {
        var tabs = PaneTabs(
            locations: [local("/tmp/one"), local("/tmp/two"), local("/tmp/three")],
            activeIndex: 1,
            home: local("/Users/test"),
            viewModes: [.full, .brief, .thumbnails]
        )
        XCTAssertEqual(tabs.activeViewMode, .brief)
        XCTAssertTrue(tabs.moveTab(from: 0, to: 2))
        XCTAssertEqual(tabs.viewModes, [.brief, .thumbnails, .full])
        XCTAssertEqual(tabs.activeIndex, 0)
        tabs.activeViewMode = .thumbnails
        XCTAssertEqual(tabs.viewModes[0], .thumbnails)
        XCTAssertEqual(tabs.createTab(at: local("/tmp/four")), 3)
        XCTAssertEqual(tabs.activeViewMode, .thumbnails)
        XCTAssertTrue(tabs.closeActiveTab())
        XCTAssertEqual(tabs.viewModes, [.thumbnails, .thumbnails, .full])
    }

}
final class PaneListingModelTests: XCTestCase {
    private func local(_ path: String) -> PaneLocation { .local(URL(fileURLWithPath: path, isDirectory: true)) }

    func testNavigationCommitsOnlyAfterNewestListingAndPublishesGeneration() throws {
        var model = PaneListingModel(navigation: PaneNavigation(location: local("/tmp/start"), home: local("/tmp")))
        let stale = try XCTUnwrap(model.begin(.openLocation(local("/tmp/slow"))))
        let current = try XCTUnwrap(model.begin(.openLocation(local("/tmp/fast"))))
        let listing = PaneListing(entries: [], capabilities: .localWritable)

        XCTAssertFalse(model.commit(stale, listing: listing))
        XCTAssertEqual(model.navigation.location, local("/tmp/start"))
        XCTAssertTrue(model.commit(current, listing: listing))
        XCTAssertEqual(model.navigation.location, local("/tmp/fast"))
        XCTAssertEqual(model.snapshot.location, local("/tmp/fast"))
        XCTAssertEqual(model.snapshot.generation, 1)
    }

    func testRefreshPreservesPendingNavigationDestination() throws {
        var model = PaneListingModel(navigation: PaneNavigation(location: local("/tmp/start"), home: local("/tmp")))
        let initial = model.beginRefresh()
        XCTAssertTrue(model.commit(initial, listing: PaneListing(entries: [], capabilities: [])))
        let pending = try XCTUnwrap(model.begin(.openLocation(local("/tmp/destination"))))

        let refreshed = model.beginRefresh()

        XCTAssertEqual(refreshed.destination, local("/tmp/destination"))
        XCTAssertFalse(model.commit(pending, listing: PaneListing(entries: [], capabilities: .localWritable)))
        XCTAssertTrue(model.commit(refreshed, listing: PaneListing(entries: [], capabilities: .localWritable)))
        XCTAssertEqual(model.navigation.location, local("/tmp/destination"))
        XCTAssertEqual(model.snapshot.location, local("/tmp/destination"))
    }
    func testRefreshTakingOverNavigationKeepsItsCursorTarget() throws {
        var model = PaneListingModel(navigation: PaneNavigation(location: local("/tmp/parent/child"), home: local("/tmp")))
        let initial = model.beginRefresh()
        XCTAssertTrue(model.commit(initial, listing: PaneListing(entries: [], capabilities: [])))
        let up = try XCTUnwrap(model.begin(.openLocation(local("/tmp/parent")), selecting: "child"))
        XCTAssertEqual(up.cursorTargetName, "child")

        let refreshed = model.beginRefresh()

        XCTAssertEqual(refreshed.destination, local("/tmp/parent"))
        XCTAssertEqual(refreshed.cursorTargetName, "child")
        XCTAssertEqual(model.beginRefresh(selecting: "other").cursorTargetName, "other")
        let takeover = model.beginRefresh()
        XCTAssertEqual(takeover.cursorTargetName, "other")
        XCTAssertTrue(model.commit(takeover, listing: PaneListing(entries: [], capabilities: .localWritable)))
        XCTAssertEqual(model.navigation.location, local("/tmp/parent"))
        XCTAssertNil(model.beginRefresh().cursorTargetName)
    }
    func testFailedLoadLeavesCommittedNavigationAndSnapshotUntouched() throws {
        var model = PaneListingModel(navigation: PaneNavigation(location: local("/tmp/start"), home: local("/tmp")))
        let initial = model.beginRefresh()
        XCTAssertTrue(model.commit(initial, listing: PaneListing(entries: [], capabilities: [])))
        let beforeFailure = model.snapshot
        let failed = try XCTUnwrap(model.begin(.openLocation(local("/tmp/missing"))))

        XCTAssertEqual(model.navigation.location, local("/tmp/start"))
        XCTAssertEqual(model.snapshot.location, beforeFailure.location)
        XCTAssertEqual(model.snapshot.generation, beforeFailure.generation)
        model.cancel(failed)
        XCTAssertEqual(model.navigation.location, local("/tmp/start"))
        XCTAssertEqual(model.snapshot.generation, beforeFailure.generation)
    }
}

final class PaneSelectionModelTests: XCTestCase {
    private func entry(_ name: String) -> PaneEntry {
        let path = "/tmp/\(name)"
        let url = URL(fileURLWithPath: path, isDirectory: name == "..")
        return PaneEntry(id: .local(path), reference: .local(url), name: name,
                         kind: name == ".." ? .directory : .file, size: nil, modifiedAt: nil)
    }

    func testSelectionUsesEntryIdentityAndNeverMarksParentRow() {
        let parent = entry("..")
        let first = entry("same.txt")
        let second = PaneEntry(id: .local("/tmp/other/same.txt"),
                               reference: .local(URL(fileURLWithPath: "/tmp/other/same.txt")),
                               name: "same.txt", kind: .file, size: nil, modifiedAt: nil)
        var selection = PaneSelectionModel(cursorID: parent.id)
        selection.setSelection([parent.id, first.id], entries: [parent, first, second])

        XCTAssertEqual(selection.selectedEntries(in: [parent, first, second]).map(\.id), [first.id])
        XCTAssertEqual(selection.cursorID, parent.id)
    }

    func testRefreshReconcilesRemovedIDsAndKeepsCursorWhenEntrySurvives() {
        let first = entry("first.txt")
        let second = entry("second.txt")
        var selection = PaneSelectionModel(selectedIDs: [first.id, second.id], cursorID: first.id)

        selection.reconcile(entries: [second], preserveSelection: true)

        XCTAssertEqual(selection.selectedIDs, [second.id])
        XCTAssertEqual(selection.cursorID, first.id == second.id ? first.id : second.id)
    }

    func testNeighborAfterRemovalSelectsNextThenPreviousThenNil() {
        let parent = entry("..")
        let a = entry("a.txt")
        let b = entry("b.txt")
        let c = entry("c.txt")
        let d = entry("d.txt")
        let all = [parent, a, b, c, d]

        // Removing middle item lands on the next surviving item.
        XCTAssertEqual(
            PaneSelectionModel.neighborEntryID(afterRemovalFrom: all, previousCursorIndex: 2, remainingEntries: [parent, a, c, d]),
            c.id
        )
        // Removing contiguous block lands on first surviving item after the block.
        XCTAssertEqual(
            PaneSelectionModel.neighborEntryID(afterRemovalFrom: all, previousCursorIndex: 2, remainingEntries: [parent, a, d]),
            d.id
        )
        // Removing last item(s) falls back to the nearest surviving item before the cursor.
        XCTAssertEqual(
            PaneSelectionModel.neighborEntryID(afterRemovalFrom: all, previousCursorIndex: 4, remainingEntries: [parent, a, b, c]),
            c.id
        )
        XCTAssertEqual(
            PaneSelectionModel.neighborEntryID(afterRemovalFrom: all, previousCursorIndex: 3, remainingEntries: [parent, a, b]),
            b.id
        )
        // Removing non-contiguous items with cursor at the end lands on the nearest surviving item before it.
        XCTAssertEqual(
            PaneSelectionModel.neighborEntryID(afterRemovalFrom: [parent, a, b, c], previousCursorIndex: 3, remainingEntries: [parent, b]),
            b.id
        )
        // Removing every real entry returns nil so the caller lands on "..".
        XCTAssertNil(
            PaneSelectionModel.neighborEntryID(afterRemovalFrom: [parent, a], previousCursorIndex: 1, remainingEntries: [parent])
        )
        // Directories without ".." work at index 0 too.
        XCTAssertEqual(
            PaneSelectionModel.neighborEntryID(afterRemovalFrom: [a, b, c], previousCursorIndex: 0, remainingEntries: [b, c]),
            b.id
        )
    }
}

final class PathAutocompleteTests: XCTestCase {
    func testParsesRootAbsoluteAndTildePaths() {
        let root = PathAutocomplete.parse(input: "/", homeDirectory: "/Users/alice", showHiddenFiles: false)
        XCTAssertEqual(root?.directoryURL.path, "/")
        XCTAssertEqual(root?.displayPrefix, "/")
        XCTAssertEqual(root?.fragment, "")
        XCTAssertEqual(root?.includeHidden, false)

        let partial = PathAutocomplete.parse(input: "/Volumes/App", homeDirectory: "/Users/alice", showHiddenFiles: false)
        XCTAssertEqual(partial?.directoryURL.path, "/Volumes")
        XCTAssertEqual(partial?.displayPrefix, "/Volumes/")
        XCTAssertEqual(partial?.fragment, "App")

        let tilde = PathAutocomplete.parse(input: "~", homeDirectory: "/Users/alice", showHiddenFiles: false)
        XCTAssertEqual(tilde?.directoryURL.path, "/Users/alice")
        XCTAssertEqual(tilde?.displayPrefix, "~/")
        XCTAssertEqual(tilde?.fragment, "")

        let tildeHidden = PathAutocomplete.parse(input: "~/.con", homeDirectory: "/Users/alice", showHiddenFiles: false)
        XCTAssertEqual(tildeHidden?.directoryURL.path, "/Users/alice")
        XCTAssertEqual(tildeHidden?.displayPrefix, "~/")
        XCTAssertEqual(tildeHidden?.fragment, ".con")
        XCTAssertEqual(tildeHidden?.includeHidden, true)

        XCTAssertNil(PathAutocomplete.parse(input: "archive:/tmp/a.zip!/", homeDirectory: "/Users/alice", showHiddenFiles: false))
        XCTAssertNil(PathAutocomplete.parse(input: "remote:nas:/", homeDirectory: "/Users/alice", showHiddenFiles: false))
    }

    func testMatchesPrioritizeExactCaseThenCaseInsensitiveAndRespectHiddenFlag() throws {
        let query = try XCTUnwrap(PathAutocomplete.parse(input: "/Volumes/a", homeDirectory: "/Users/alice", showHiddenFiles: false))
        let matches = PathAutocomplete.match(directoryNames: ["AppleTV", "alpha", "Beta", ".app", "archive"], for: query)
        XCTAssertEqual(matches.map(\.displayPath), ["/Volumes/alpha/", "/Volumes/archive/", "/Volumes/AppleTV/"])

        let hiddenQuery = try XCTUnwrap(PathAutocomplete.parse(input: "/Volumes/.a", homeDirectory: "/Users/alice", showHiddenFiles: false))
        let hiddenMatches = PathAutocomplete.match(directoryNames: ["AppleTV", ".alpha", ".beta"], for: hiddenQuery)
        XCTAssertEqual(hiddenMatches.map(\.displayPath), ["/Volumes/.alpha/"])
    }

    func testListsOnlySubdirectoriesIncludingDirectorySymlinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("path-autocomplete-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("FolderB", isDirectory: true), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("FolderA", isDirectory: true), withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: root.appendingPathComponent("plain.txt"))
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("LinkToA"),
            withDestinationURL: root.appendingPathComponent("FolderA", isDirectory: true)
        )
        let names = Set(PathAutocomplete.listSubdirectories(in: root))
        XCTAssertEqual(names, ["FolderA", "FolderB", "LinkToA"])
    }
}

final class PaneVisibleRowsTests: XCTestCase {
    private func entry(_ name: String, kind: PaneEntryKind = .file, size: UInt64? = 1) -> PaneEntry {
        let path = "/tmp/\(name)"
        let url = URL(fileURLWithPath: path, isDirectory: kind == .directory)
        return PaneEntry(id: .local(path), reference: .local(url), name: name, kind: kind,
                         size: size, modifiedAt: nil)
    }

    func testFiltersHiddenSelectionAndNameQueryBeforeSorting() {
        let hidden = entry(".hidden")
        let first = entry("alpha.txt")
        let second = entry("beta.txt")
        let input = PaneVisibleRowsInput(
            sourceEntries: [hidden, second, first],
            showHiddenFiles: false,
            showOnlySelected: true,
            selectedIDs: [hidden.id, first.id],
            query: "ALP",
            sort: .nameDescending,
            locale: Locale(identifier: "en_US_POSIX"),
            recursiveSizes: [:],
            metadataSortValues: [:],
            directoriesFirst: false,
            sortCaseSensitive: false,
            preserveInputOrder: false
        )

        XCTAssertEqual(PaneVisibleRows.prepare(input).entries.map(\.name), ["alpha.txt"])
    }

    func testSortsDirectoriesFirstAndNaturalNames() {
        let entries = [
            entry("file10.txt"),
            entry("file2.txt"),
            entry("folder", kind: .directory, size: 0),
            entry("Alpha.txt")
        ]
        let input = PaneVisibleRowsInput(
            sourceEntries: entries,
            showHiddenFiles: true,
            showOnlySelected: false,
            selectedIDs: [],
            query: "",
            sort: .nameAscending,
            locale: Locale(identifier: "en_US_POSIX"),
            recursiveSizes: [:],
            metadataSortValues: [:],
            directoriesFirst: true,
            sortCaseSensitive: false,
            preserveInputOrder: false
        )

        XCTAssertEqual(PaneVisibleRows.prepare(input).entries.map(\.name),
                       ["folder", "Alpha.txt", "file2.txt", "file10.txt"])
    }

    func testMetadataSortUsesValuesAndPlacesUnavailableValuesLast() {
        let alpha = entry("alpha.txt")
        let beta = entry("beta.txt")
        let gamma = entry("gamma.txt")
        let input = PaneVisibleRowsInput(
            sourceEntries: [alpha, beta, gamma],
            showHiddenFiles: true,
            showOnlySelected: false,
            selectedIDs: [],
            query: "",
            sort: .kindAscending,
            locale: Locale(identifier: "en_US_POSIX"),
            recursiveSizes: [:],
            metadataSortValues: [alpha.id: "zeta", beta.id: "alpha"],
            directoriesFirst: false,
            sortCaseSensitive: false,
            preserveInputOrder: false
        )

        XCTAssertEqual(PaneVisibleRows.prepare(input).entries.map(\.name), ["beta.txt", "alpha.txt", "gamma.txt"])
    }

    func testStatisticsExcludeParentRowAndUseRecursiveDirectorySizes() {
        let parent = entry("..", kind: .directory, size: 0)
        let folder = entry("folder", kind: .directory, size: 0)
        let file = entry("file.txt", size: 5)
        let input = PaneVisibleRowsInput(
            sourceEntries: [parent, folder, file],
            showHiddenFiles: true,
            showOnlySelected: false,
            selectedIDs: [],
            query: "",
            sort: .nameAscending,
            locale: Locale(identifier: "en_US_POSIX"),
            recursiveSizes: [folder.id: 7],
            metadataSortValues: [:],
            directoriesFirst: false,
            sortCaseSensitive: false,
            preserveInputOrder: true
        )
        let result = PaneVisibleRows.prepare(input)

        XCTAssertEqual(result.statistics.entryCount, 2)
        XCTAssertEqual(result.statistics.folderCount, 1)
        XCTAssertEqual(result.statistics.fileCount, 1)
        XCTAssertEqual(result.statistics.totalSize, 12)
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

        // The listing is asked for by a task that is cancelled by then, however the two are
        // scheduled. Before, the task could list the empty folder before `cancel()` ran.
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try await LocalDirectoryListing().list(directory)
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancelled listing")
        } catch is CancellationError {
        }
    }
}

final class WorkspacePersistenceTests: XCTestCase {
    private func local(_ path: String) -> PaneLocation { .local(URL(fileURLWithPath: path, isDirectory: true)) }
    func testCurrentWorkspaceRoundTripsPaneLocationsAndWindowStateWithoutLegacyPathFields() throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("workspace.json")
        let store = WorkspaceStore(fileURL: fileURL)
        let archive = PaneLocation.archive(archiveURL: URL(fileURLWithPath: "/tmp/data.zip"), innerPath: "folder")
        let remote = PaneLocation.remote(profileID: "server-1", path: "/folder")
        let original = WorkspaceState(
            leftLocation: archive, rightLocation: remote,
            leftTabLocations: [local("/tmp/left"), archive], rightTabLocations: [remote],
            leftTabViewModes: [.brief, .thumbnails], rightTabViewModes: [.full],
            leftSort: .extensionAscending, rightSort: .sizeDescending,
            windowX: 320, windowY: 120, windowWidth: 1180, windowHeight: 720,
            showHiddenFiles: true, recentLocations: [archive, remote], leftActiveTabIndex: 1
        )
        try store.save(original)
        XCTAssertEqual(try store.load(), original)
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any])
        XCTAssertEqual(document["version"] as? Int, 7)
        XCTAssertNil(document["leftPath"])
        XCTAssertNil(document["rightPath"])
        XCTAssertNil(document["recentPaths"])
    }
    func testMissingWorkspaceUsesProvidedDefaultLocation() throws {
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("workspace.json")
        let defaultLocation = local("/tmp/workspace-default")

        let state = try WorkspaceStore(fileURL: fileURL).load(defaultLocation: defaultLocation)

        XCTAssertEqual(state.leftLocation, defaultLocation)
        XCTAssertEqual(state.rightLocation, defaultLocation)
        XCTAssertEqual(state.leftTabLocations, [defaultLocation])
        XCTAssertEqual(state.rightTabLocations, [defaultLocation])
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
    }

    func testVersionSixWorkspaceMigratesEveryTabToFullView() throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("workspace.json")
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }
        let leftTabs = [local("/tmp/left"), local("/tmp/left2")]
        let rightTabs = [local("/tmp/right")]
        let document: [String: Any] = [
            "version": 6,
            "leftTabLocations": try JSONSerialization.jsonObject(with: JSONEncoder().encode(leftTabs)),
            "rightTabLocations": try JSONSerialization.jsonObject(with: JSONEncoder().encode(rightTabs)),
            "leftActiveTabIndex": 1,
            "rightActiveTabIndex": 0,
            "leftSort": "nameAscending",
            "rightSort": "dateDescending",
            "recentLocations": []
        ]
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: document).write(to: fileURL)
        let state = try WorkspaceStore(fileURL: fileURL).load()
        XCTAssertEqual(state.leftTabViewModes, [.full, .full])
        XCTAssertEqual(state.rightTabViewModes, [.full])
        XCTAssertEqual(state.leftActiveTabIndex, 1)
    }

    func testVersionSevenRejectsViewModeCountThatDoesNotMatchTabs() throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("workspace.json")
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }
        let leftTabs = [local("/tmp/left"), local("/tmp/left2")]
        let rightTabs = [local("/tmp/right")]
        let document: [String: Any] = [
            "version": 7,
            "leftTabLocations": try JSONSerialization.jsonObject(with: JSONEncoder().encode(leftTabs)),
            "rightTabLocations": try JSONSerialization.jsonObject(with: JSONEncoder().encode(rightTabs)),
            "leftTabViewModes": ["brief"],
            "rightTabViewModes": ["full"],
            "leftActiveTabIndex": 0,
            "rightActiveTabIndex": 0,
            "leftSort": "nameAscending",
            "rightSort": "nameAscending",
            "recentLocations": []
        ]
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: document).write(to: fileURL)
        XCTAssertThrowsError(try WorkspaceStore(fileURL: fileURL).load()) { error in
            XCTAssertEqual(error as? WorkspaceStoreError, .invalidDocument)
        }
    }

    func testVersionOneWorkspaceMigratesMissingPreferencesToDefaults() throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("workspace.json")
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"version":1,"leftPath":"/tmp/left","rightPath":"/tmp/right"}"#.utf8).write(to: fileURL)
        let state = try WorkspaceStore(fileURL: fileURL).load()
        XCTAssertEqual(state.leftLocation, local("/tmp/left"))
        XCTAssertEqual(state.rightLocation, local("/tmp/right"))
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
            XCTAssertEqual(state.leftTabLocations, [local("/tmp/left-v\(version)")])
            XCTAssertEqual(state.rightTabLocations, [local("/tmp/right-v\(version)")])
            XCTAssertEqual(state.leftActiveTabIndex, 0)
            XCTAssertEqual(state.rightActiveTabIndex, 0)
            XCTAssertEqual(state.leftSort, .nameDescending)
            XCTAssertEqual(state.rightSort, .nameDescending)
            XCTAssertTrue(state.showHiddenFiles)
            XCTAssertEqual(state.recentLocations, [local("/tmp/recent")])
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

    func testVersionFiveRequiresTwoValidPaneSorts() throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("workspace.json")
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let store = WorkspaceStore(fileURL: fileURL)
        let common = #""version":5,"leftPath":"/tmp/left","rightPath":"/tmp/right","leftTabPaths":["/tmp/left"],"rightTabPaths":["/tmp/right"],"leftActiveTabIndex":0,"rightActiveTabIndex":0,"#
        for sortFields in [#""leftSort":"dateAscending","rightSort":"sizeDescending""#, #""leftSort":"unknown","rightSort":"sizeDescending""#] {
            try Data("{\(common)\(sortFields)}".utf8).write(to: fileURL)
            if sortFields.contains("unknown") {
                XCTAssertThrowsError(try store.load()) { error in
                    XCTAssertEqual(error as? WorkspaceStoreError, .invalidDocument)
                }
            } else {
                let migrated = try store.load()
                XCTAssertEqual(migrated.leftSort, .dateAscending)
                XCTAssertEqual(migrated.rightSort, .sizeDescending)
            }
        }
    }
}

final class ThumbnailCacheTests: XCTestCase {
    func testCacheKeyUsesStandardizedURLModificationTimeAndSize() {
        let modifiedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let key = ThumbnailCacheKey(url: URL(fileURLWithPath: "/tmp/a/../photo.png"), modifiedAt: modifiedAt, size: 42)
        let sameFile = ThumbnailCacheKey(url: URL(fileURLWithPath: "/tmp/photo.png"), modifiedAt: modifiedAt, size: 42)

        XCTAssertEqual(key, sameFile)
        XCTAssertNotEqual(key, ThumbnailCacheKey(url: sameFile.url, modifiedAt: modifiedAt.addingTimeInterval(1), size: 42))
        XCTAssertNotEqual(key, ThumbnailCacheKey(url: sameFile.url, modifiedAt: modifiedAt, size: 43))
    }

    func testThumbnailCacheEvictsLeastRecentlyUsedEntry() {
        var cache = ThumbnailLRUCache(maximumEntries: 2)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let first = ThumbnailCacheKey(url: URL(fileURLWithPath: "/tmp/first.png"), modifiedAt: date, size: 1)
        let second = ThumbnailCacheKey(url: URL(fileURLWithPath: "/tmp/second.png"), modifiedAt: date, size: 2)
        let third = ThumbnailCacheKey(url: URL(fileURLWithPath: "/tmp/third.png"), modifiedAt: date, size: 3)
        cache.insert(Data([1]), for: first)
        cache.insert(Data([2]), for: second)
        XCTAssertEqual(cache.value(for: first), Data([1]))
        cache.insert(Data([3]), for: third)

        XCTAssertNil(cache.value(for: second))
        XCTAssertEqual(cache.value(for: first), Data([1]))
        XCTAssertEqual(cache.value(for: third), Data([3]))
        XCTAssertEqual(cache.count, 2)
    }
}

final class PaneStatusModelTests: XCTestCase {
    private func local(_ path: String) -> PaneLocation { .local(URL(fileURLWithPath: path, isDirectory: true)) }

    func testSizeFormattingUsesInjectedLocaleAndStatusModelCountsEntries() {
        let file = PaneEntry(id: .local("/tmp/file"), reference: .local(URL(fileURLWithPath: "/tmp/file")),
                             name: "file", kind: .file, size: 5_120, modifiedAt: nil)
        let stats = PaneEntryStatistics(entries: [file])
        let english = Locale(identifier: "en_US")
        let croatian = Locale(identifier: "hr_HR")
        XCTAssertEqual(PaneStatusModel.formatSize(5_120, format: .bytes, locale: english), "5,120 bytes")
        XCTAssertEqual(PaneStatusModel.formatSize(-1, format: .bytes, locale: english), "0 bytes")
        XCTAssertEqual(PaneStatusModel.formatSize(5_120, format: .bytes, locale: croatian), "5.120 bajtova")
        XCTAssertEqual(PaneStatusModel.formatSize(1, format: .bytes, locale: croatian), "1 bajt")
        XCTAssertEqual(PaneStatusModel.formatSize(2, format: .bytes, locale: croatian), "2 bajta")
        XCTAssertEqual(PaneStatusModel.formatSize(5, format: .bytes, locale: croatian), "5 bajtova")

        let summary = PaneStatusModel.summary(visible: stats, selected: stats, sizeFormat: .bytes,
                                              branch: nil, locale: english)
        XCTAssertEqual(summary.selectedSizeText, "5,120 bytes")
        XCTAssertEqual(summary.visibleSizeText, "5,120 bytes")
        XCTAssertEqual(summary.selectedFileCount, 1)
        XCTAssertEqual(summary.visibleFileCount, 1)
        XCTAssertEqual(summary.selectedFolderCount, 0)
        XCTAssertEqual(summary.visibleFolderCount, 0)
    }

    func testCroatianStatusModelReportsFileAndFolderCountInputs() {
        for count in [1, 2, 5] {
            let entries = (0..<count).flatMap { index -> [PaneEntry] in
                let fileURL = URL(fileURLWithPath: "/tmp/file-\(index).txt")
                let folderURL = URL(fileURLWithPath: "/tmp/folder-\(index)", isDirectory: true)
                return [
                    PaneEntry(id: .local(fileURL.path), reference: .local(fileURL), name: fileURL.lastPathComponent,
                              kind: .file, size: 12, modifiedAt: nil),
                    PaneEntry(id: .local(folderURL.path), reference: .local(folderURL), name: folderURL.lastPathComponent,
                              kind: .directory, size: 0, modifiedAt: nil)
                ]
            }
            let summary = PaneStatusModel.summary(
                visible: PaneEntryStatistics(entries: entries), selected: PaneEntryStatistics(),
                sizeFormat: .bytes, branch: nil, locale: Locale(identifier: "hr_HR")
            )
            XCTAssertEqual(summary.selectedFileCount, 0)
            XCTAssertEqual(summary.visibleFileCount, count)
            XCTAssertEqual(summary.selectedFolderCount, 0)
            XCTAssertEqual(summary.visibleFolderCount, count)
        }
    }

    func testCroatianStatusModelFormatsSelectedAndVisibleSizes() {
        let file = PaneEntry(id: .local("/tmp/file"), reference: .local(URL(fileURLWithPath: "/tmp/file")),
                             name: "file", kind: .file, size: 12, modifiedAt: nil)
        let summary = PaneStatusModel.summary(
            visible: PaneEntryStatistics(entries: [file]), selected: PaneEntryStatistics(),
            sizeFormat: .bytes, branch: nil, locale: Locale(identifier: "hr_HR")
        )
        XCTAssertEqual(summary.selectedSizeText, "0 bajtova")
        XCTAssertEqual(summary.visibleSizeText, "12 bajtova")
    }

    func testBranchStatusSummaryPreservesProgressAndUnavailablePaths() {
        let branch = PaneBranchStatus(selectedOnly: false, entryCount: 42, isLoading: true,
                                      cancelled: false, truncated: true, inaccessiblePaths: ["/tmp/private"])
        let summary = PaneStatusModel.summary(visible: PaneEntryStatistics(), selected: PaneEntryStatistics(),
                                              sizeFormat: .dynamic, branch: branch)
        XCTAssertEqual(summary.branch?.entryCount, 42)
        XCTAssertEqual(summary.branch?.isLoading, true)
        XCTAssertEqual(summary.branch?.truncated, true)
        XCTAssertEqual(summary.toolTip, "/tmp/private")
    }
}

final class BonjourDiscoveryModelTests: XCTestCase {
    private struct FakeBrowser {
        mutating func publish(_ additions: [BonjourServiceRecord], removing removals: [BonjourServiceRecord] = [], to state: inout NearbyServersState) {
            state.apply(additions, removing: removals)
        }
    }

    func testBonjourTypeSchemeAndURLFormatting() throws {
        XCTAssertEqual(BonjourServerProtocol.smb.displayScheme, "smb")
        XCTAssertEqual(BonjourServerProtocol.afp.displayScheme, "afp")
        XCTAssertEqual(BonjourServerProtocol.webdav.displayScheme, "http")
        XCTAssertEqual(BonjourServerProtocol.webdavs.displayScheme, "https")
        XCTAssertEqual(BonjourServerProtocol.sftp.displayScheme, "sftp")
        XCTAssertEqual(BonjourServerProtocol.ssh.displayScheme, "sftp")
        XCTAssertEqual(BonjourServerProtocol.ftp.displayScheme, "ftp")
        XCTAssertEqual(BonjourAddressFormatter.url(for: .smb, host: "nas.local", port: 445)?.absoluteString, "smb://nas.local/")
        XCTAssertEqual(BonjourAddressFormatter.url(for: .smb, host: "nas.local", port: 1445)?.absoluteString, "smb://nas.local:1445/")
        XCTAssertEqual(BonjourAddressFormatter.url(for: .afp, host: "nas.local", port: 548)?.absoluteString, "afp://nas.local/")
        XCTAssertEqual(BonjourAddressFormatter.url(for: .webdav, host: "nas.local", port: 8080)?.absoluteString, "http://nas.local:8080/")
        XCTAssertEqual(BonjourAddressFormatter.url(for: .webdavs, host: "nas.local", port: 443)?.absoluteString, "https://nas.local/")
        XCTAssertEqual(BonjourAddressFormatter.url(for: .smb, host: "fe80::1", port: 445)?.absoluteString, "smb://[fe80::1]/")
        XCTAssertEqual(BonjourAddressFormatter.url(for: .smb, host: "File server Ω.local", port: 445)?.absoluteString, "smb://File%20server%20%CE%A9.local/")
    }

    func testNearbyServerGroupingAndLiveAddRemoveUpdateState() throws {
        let smb = BonjourServiceRecord(name: "NAS", domain: "local.", type: .smb)
        let webdav = BonjourServiceRecord(name: "NAS", domain: "local.", type: .webdav)
        let other = BonjourServiceRecord(name: "Backup", domain: "local.", type: .sftp)
        var state = NearbyServersState()
        var browser = FakeBrowser()
        browser.publish([smb, other], to: &state)
        XCTAssertEqual(state.servers.count, 2)
        browser.publish([webdav], to: &state)
        let nas = try XCTUnwrap(state.servers.first { $0.name == "NAS" })
        XCTAssertEqual(nas.services, [.smb, .webdav])
        browser.publish([], removing: [smb], to: &state)
        XCTAssertEqual(try XCTUnwrap(state.servers.first { $0.name == "NAS" }).services, [.webdav])
        browser.publish([], removing: [webdav], to: &state)
        XCTAssertEqual(state.servers.map(\.name), ["Backup"])
        browser.publish([BonjourServiceRecord(name: "NAS", domain: "local.", type: .smb)], to: &state)
        XCTAssertEqual(state.servers.count, 2)
    }
}

final class LocationPickerFilterTests: XCTestCase {
    private let sampleEntries: [LocationPickerFilterEntry] = [
        .init(id: "current", kind: .item, title: "Macintosh HD", searchableText: "/Users/klukacin/projects/wscommander"),
        .init(id: "sep-recent", kind: .separator, title: ""),
        .init(id: "header-recent", kind: .header, title: "Recent"),
        .init(id: "recent-0", kind: .item, title: "/Users/klukacin/projects/devops/projects/chat.wsagency.io"),
        .init(id: "recent-1", kind: .item, title: "/Volumes/Downloads/photos"),
        .init(id: "sep-local", kind: .separator, title: ""),
        .init(id: "home", kind: .item, title: "Home", searchableText: "/Users/klukacin"),
        .init(id: "vol-0", kind: .item, title: "RAID1 · 10,38 TB free", searchableText: "RAID1 /Volumes/RAID1"),
        .init(id: "sep-network", kind: .separator, title: ""),
        .init(id: "network-volumes", kind: .item, title: "Network Volumes…"),
        .init(id: "net-0", kind: .item, title: "Šareno NAS", searchableText: "smb://sareno.local/share")
    ]

    func testEmptyOrWhitespaceQueryReturnsAllEntriesUnchanged() {
        XCTAssertEqual(LocationPickerFilter.filter(sampleEntries, query: ""), sampleEntries)
        XCTAssertEqual(LocationPickerFilter.filter(sampleEntries, query: "   \t\n "), sampleEntries)
    }

    func testSingleTokenMatchesCaseAndDiacriticInsensitivelyAndPrunesEmptySections() {
        let filtered = LocationPickerFilter.filter(sampleEntries, query: "chat")
        XCTAssertEqual(filtered.map(\.id), ["header-recent", "recent-0"])

        let accented = LocationPickerFilter.filter(sampleEntries, query: "SARENO")
        XCTAssertEqual(accented.map(\.id), ["net-0"])
    }

    func testMultiTokenMatchesAcrossTitleAndSearchableTextWithoutLeadingTrailingOrDuplicateSeparators() {
        let filtered = LocationPickerFilter.filter(sampleEntries, query: "klukacin devops")
        XCTAssertEqual(filtered.map(\.id), ["header-recent", "recent-0"])

        let multiSection = LocationPickerFilter.filter(sampleEntries, query: "klukacin")
        XCTAssertEqual(multiSection.map(\.id), [
            "current",
            "sep-recent",
            "header-recent",
            "recent-0",
            "sep-local",
            "home"
        ])
        XCTAssertNotEqual(multiSection.first?.kind, .separator)
        XCTAssertNotEqual(multiSection.last?.kind, .separator)
    }

    func testZeroMatchesReturnsEmptyArray() {
        XCTAssertTrue(LocationPickerFilter.filter(sampleEntries, query: "nonexistent-volume-xyz").isEmpty)
    }
}
