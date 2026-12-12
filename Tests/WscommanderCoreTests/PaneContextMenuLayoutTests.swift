import XCTest
@testable import WscommanderCore

final class PaneContextMenuLayoutTests: XCTestCase {
    private let registry = try! CommandRegistry(definitions: BuiltInCommands.definitions)

    private func items(_ target: PaneContextMenuTarget, _ kind: PaneLocationKind,
                       _ capabilities: PaneCapabilities) -> [PaneContextMenuItem] {
        PaneContextMenuLayout.items(for: target, locationKind: kind, capabilities: capabilities) {
            self.registry.command(id: $0)?.availability
        }
    }

    private func commands(_ items: [PaneContextMenuItem]) -> [String] {
        items.compactMap { if case .command(let id) = $0 { id.rawValue } else { nil } }
    }

    private let remoteCapabilities = PaneCapabilities.localWritable.subtracting(.watch)
    private let selections: [PaneContextMenuSelection] = [
        .singleFile, .singleFolder, .files(3), .folders(2), .mixed(files: 2, folders: 1)
    ]

    func testEveryTemplateCommandIsARegisteredBuiltInCommand() {
        for item in PaneContextMenuLayout.entryItems + PaneContextMenuLayout.emptyAreaItems {
            if case .command(let id) = item { XCTAssertNotNil(registry.command(id: id), id.rawValue) }
        }
    }

    func testSingleFileMenuContainsAllFileActionsInOrder() {
        let menu = items(.entries(.singleFile), .local, .localWritable)
        XCTAssertEqual(menu.first, .command("pane.open"))
        XCTAssertEqual(menu[1], .openWith)
        XCTAssertTrue(menu.contains(.share))
        XCTAssertEqual(commands(menu), [
            "pane.open", "file.getInfo", "file.inspect", "file.edit", "view.quickLook", "file.copy", "file.move", "file.rename",
            "file.trash", "archive.pack", "mark.copyPaths", "file.revealFinder", "file.createFolder"
        ])
    }

    func testSelectionClassifiesFilesAndFolders() {
        XCTAssertTrue(PaneContextMenuSelection.singleFile.isSingleFile)
        XCTAssertFalse(PaneContextMenuSelection.singleFile.isMultiple)
        XCTAssertTrue(PaneContextMenuSelection.singleFolder.isSingleFolder)
        XCTAssertTrue(PaneContextMenuSelection.singleFolder.hasFolders)
        XCTAssertFalse(PaneContextMenuSelection.singleFolder.isSingleFile)
        XCTAssertTrue(PaneContextMenuSelection.files(2).isMultiple)
        XCTAssertFalse(PaneContextMenuSelection.files(2).isSingleFile)
        XCTAssertFalse(PaneContextMenuSelection.files(2).hasFolders)
        XCTAssertFalse(PaneContextMenuSelection.folders(2).isSingleFolder)
        let mixed = PaneContextMenuSelection.mixed(files: 2, folders: 1)
        XCTAssertEqual(mixed.totalCount, 3)
        XCTAssertTrue(mixed.isMultiple && mixed.hasFolders)
    }

    func testSelectionCountsEntriesWithoutTheParentRow() {
        func entry(_ name: String, _ kind: PaneEntryKind) -> PaneEntry {
            let url = URL(fileURLWithPath: "/tmp/\(name)")
            return PaneEntry(id: .local(url.path), reference: .local(url), name: name, kind: kind, size: nil, modifiedAt: nil)
        }
        let selection = PaneContextMenuSelection(entries: [
            entry("..", .directory), entry("folder", .directory), entry("a.txt", .file), entry("link", .symbolicLink)
        ])
        XCTAssertEqual(selection, .mixed(files: 2, folders: 1))
        XCTAssertEqual(PaneContextMenuSelection(entries: [entry("a.txt", .file)]), .singleFile)
        XCTAssertEqual(PaneContextMenuSelection(entries: [entry("folder", .directory)]), .singleFolder)
    }

    func testSingleFolderHidesViewEditAndOpenWithButKeepsRename() {
        XCTAssertEqual(items(.entries(.singleFolder), .local, .localWritable), [
            .command("pane.open"), .separator,
            .command("file.getInfo"), .command("view.quickLook"), .separator,
            .command("file.copy"), .command("file.move"), .command("file.rename"), .command("file.trash"), .separator,
            .command("archive.pack"), .separator,
            .command("mark.copyPaths"), .command("file.revealFinder"), .share, .separator,
            .command("file.createFolder")
        ])
    }

    func testMultipleFilesKeepOpenWithAndOfferBatchRename() {
        let menu = items(.entries(.files(3)), .local, .localWritable)
        XCTAssertEqual(menu[1], .openWith)
        XCTAssertTrue(menu.contains(.share))
        XCTAssertEqual(commands(menu), [
            "pane.open", "file.getInfo", "view.quickLook", "file.copy", "file.move", "file.batchRename", "file.trash",
            "archive.pack", "mark.copyPaths", "file.revealFinder", "file.createFolder"
        ])
    }

    func testMultipleFoldersAndMixedSelectionsHideFileOnlyItemsAndOfferBatchRename() {
        for selection in [PaneContextMenuSelection.folders(2), .mixed(files: 2, folders: 1), .mixed(files: 1, folders: 1)] {
            let menu = items(.entries(selection), .local, .localWritable)
            XCTAssertFalse(menu.contains(.openWith), "\(selection)")
            XCTAssertTrue(menu.contains(.share), "\(selection)")
            XCTAssertEqual(commands(menu), [
                "pane.open", "file.getInfo", "view.quickLook", "file.copy", "file.move", "file.batchRename", "file.trash",
                "archive.pack", "mark.copyPaths", "file.revealFinder", "file.createFolder"
            ], "\(selection)")
        }
    }

    func testViewEditOpenWithAndRenameRulesHoldOnEveryLocationKind() {
        for kind in [PaneLocationKind.local, .archive, .remote] {
            for capabilities in [PaneCapabilities(), .localWritable, remoteCapabilities] {
                for selection in selections {
                    let menu = items(.entries(selection), kind, capabilities)
                    let ids = commands(menu)
                    let context = "\(kind) \(capabilities.rawValue) \(selection)"
                    if !selection.isSingleFile {
                        XCTAssertFalse(ids.contains("file.inspect"), context)
                        XCTAssertFalse(ids.contains("file.edit"), context)
                    }
                    XCTAssertEqual(menu.contains(.openWith), kind == .local && !selection.hasFolders, context)
                    XCTAssertEqual(ids.contains("file.rename"), !selection.isMultiple && capabilities.contains(.rename), context)
                    XCTAssertEqual(ids.contains("file.batchRename"),
                                   selection.isMultiple && kind == .local && capabilities.contains(.rename), context)
                }
            }
        }
    }

    func testArchiveAndRemoteMenusPerSelection() {
        XCTAssertEqual(commands(items(.entries(.singleFolder), .archive, [])), ["pane.open", "file.getInfo", "file.copy"])
        XCTAssertEqual(commands(items(.entries(.mixed(files: 2, folders: 1)), .archive, [])), ["pane.open", "file.getInfo", "file.copy"])
        XCTAssertEqual(commands(items(.entries(.singleFile), .remote, remoteCapabilities)), [
            "pane.open", "file.getInfo", "file.inspect", "file.copy", "file.move", "file.rename", "file.trash", "file.createFolder"
        ])
        XCTAssertEqual(commands(items(.entries(.singleFolder), .remote, remoteCapabilities)), [
            "pane.open", "file.getInfo", "file.copy", "file.move", "file.rename", "file.trash", "file.createFolder"
        ])
        // Batch Rename is local-only, so a remote multi-selection offers no rename at all.
        for selection in [PaneContextMenuSelection.files(3), .folders(2), .mixed(files: 2, folders: 1)] {
            XCTAssertEqual(commands(items(.entries(selection), .remote, remoteCapabilities)), [
                "pane.open", "file.getInfo", "file.copy", "file.move", "file.trash", "file.createFolder"
            ], "\(selection)")
        }
    }

    func testTitlesNameTheItemCountAndTheFolderSizeAction() {
        let mixed = PaneContextMenuTarget.entries(.mixed(files: 2, folders: 1))
        XCTAssertEqual(PaneContextMenuLayout.title(for: "file.trash", target: mixed), .itemCount(3))
        XCTAssertEqual(PaneContextMenuLayout.title(for: "archive.pack", target: mixed), .itemCount(3))
        XCTAssertEqual(PaneContextMenuLayout.title(for: "mark.copyPaths", target: mixed), .itemCount(3))
        XCTAssertEqual(PaneContextMenuLayout.title(for: "file.copy", target: mixed), .standard)
        XCTAssertEqual(PaneContextMenuLayout.title(for: "view.quickLook", target: mixed), .folderSize)
        XCTAssertEqual(PaneContextMenuLayout.title(for: "view.quickLook", target: .entries(.singleFolder)), .folderSize)
        XCTAssertEqual(PaneContextMenuLayout.title(for: "view.quickLook", target: .entries(.files(3))), .standard)
        XCTAssertEqual(PaneContextMenuLayout.title(for: "file.trash", target: .entries(.singleFile)), .standard)
        XCTAssertEqual(PaneContextMenuLayout.title(for: "file.trash", target: .entries(.singleFolder)), .standard)
        XCTAssertEqual(PaneContextMenuLayout.title(for: "file.trash", target: .emptyArea), .standard)
    }

    func testReadOnlyArchiveHidesLocalOnlyAndMutatingCommands() {
        let menu = items(.entries(.singleFile), .archive, [])
        XCTAssertFalse(menu.contains(.openWith))
        XCTAssertFalse(menu.contains(.share))
        XCTAssertEqual(commands(menu), ["pane.open", "file.getInfo", "file.inspect", "file.copy"])
    }

    func testWritableArchiveKeepsMoveAndMutatingCommands() {
        let menu = commands(items(.entries(.singleFile), .archive, .localWritable))
        XCTAssertTrue(menu.contains("file.move"))
        XCTAssertTrue(menu.contains("file.rename"))
        XCTAssertTrue(menu.contains("file.trash"))
    }

    func testRemoteKeepsCapabilityBackedCommands() {
        let menu = commands(items(.entries(.singleFile), .remote, remoteCapabilities))
        XCTAssertTrue(menu.contains("file.move"))
        XCTAssertTrue(menu.contains("file.rename"))
        XCTAssertTrue(menu.contains("file.trash"))
        XCTAssertTrue(menu.contains("file.createFolder"))
        XCTAssertFalse(menu.contains("file.revealFinder"))
        XCTAssertFalse(menu.contains("archive.pack"))
        XCTAssertFalse(menu.contains("mark.copyPaths"))
    }

    func testEmptyAreaMenuAndPasteNeedsWritableLocation() {
        XCTAssertEqual(items(.emptyArea, .local, .localWritable), [
            .command("file.createFolder"), .command("file.pasteClipboard"), .separator,
            .command("navigation.refresh"), .command("view.toggleHiddenFiles")
        ])
        XCTAssertEqual(items(.emptyArea, .archive, []), [
            .command("navigation.refresh"), .command("view.toggleHiddenFiles")
        ])
    }

    func testSeparatorsNeverLeadTrailOrRepeat() {
        for kind in [PaneLocationKind.local, .archive, .remote] {
            for capabilities in [PaneCapabilities(), .localWritable] {
                for target in selections.map(PaneContextMenuTarget.entries) + [.emptyArea] {
                    let menu = items(target, kind, capabilities)
                    XCTAssertNotEqual(menu.first, .separator)
                    XCTAssertNotEqual(menu.last, .separator)
                    XCTAssertFalse(zip(menu, menu.dropFirst()).contains { $0 == .separator && $1 == .separator })
                }
            }
        }
    }
}
