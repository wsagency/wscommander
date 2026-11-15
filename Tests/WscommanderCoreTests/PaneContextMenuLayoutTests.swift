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

    func testEveryTemplateCommandIsARegisteredBuiltInCommand() {
        for item in PaneContextMenuLayout.entryItems + PaneContextMenuLayout.emptyAreaItems {
            if case .command(let id) = item { XCTAssertNotNil(registry.command(id: id), id.rawValue) }
        }
    }

    func testLocalEntryMenuContainsAllFileActionsInOrder() {
        let menu = items(.entries, .local, .localWritable)
        XCTAssertEqual(menu.first, .command("pane.open"))
        XCTAssertEqual(menu[1], .openWith)
        XCTAssertTrue(menu.contains(.share))
        XCTAssertEqual(commands(menu), [
            "pane.open", "file.inspect", "file.edit", "view.quickLook", "file.copy", "file.move", "file.rename",
            "file.trash", "archive.pack", "mark.copyPaths", "file.revealFinder", "file.createFolder"
        ])
    }

    func testReadOnlyArchiveHidesLocalOnlyAndMutatingCommands() {
        let menu = items(.entries, .archive, [])
        XCTAssertFalse(menu.contains(.openWith))
        XCTAssertFalse(menu.contains(.share))
        XCTAssertEqual(commands(menu), ["pane.open", "file.inspect", "file.copy"])
    }

    func testWritableArchiveKeepsMoveAndMutatingCommands() {
        let menu = commands(items(.entries, .archive, .localWritable))
        XCTAssertTrue(menu.contains("file.move"))
        XCTAssertTrue(menu.contains("file.rename"))
        XCTAssertTrue(menu.contains("file.trash"))
    }

    func testRemoteKeepsCapabilityBackedCommands() {
        let menu = commands(items(.entries, .remote, PaneCapabilities.localWritable.subtracting(.watch)))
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
                for target in [PaneContextMenuTarget.entries, .emptyArea] {
                    let menu = items(target, kind, capabilities)
                    XCTAssertNotEqual(menu.first, .separator)
                    XCTAssertNotEqual(menu.last, .separator)
                    XCTAssertFalse(zip(menu, menu.dropFirst()).contains { $0 == .separator && $1 == .separator })
                }
            }
        }
    }
}
