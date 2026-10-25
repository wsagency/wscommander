import XCTest
@testable import WscommanderCore

final class QuickFilterKeyActionTests: XCTestCase {
    private func classify(_ characters: String, _ ignoring: String? = nil, keyCode: UInt16 = 0,
                         flags: UInt = 0, filter: String = "") -> QuickFilterKeyAction {
        QuickFilterKeyClassifier.classify(characters: characters,
            charactersIgnoringModifiers: ignoring ?? characters, keyCode: keyCode,
            modifierFlagsRawValue: flags, filterText: filter)
    }

    func testNavigationAndFunctionKeysPassThroughWithFunctionAndKeypadFlags() {
        let events: [(UInt16, String)] = [(126, "\u{F700}"), (125, "\u{F701}"),
            (123, "\u{F702}"), (124, "\u{F703}"), (115, "\u{F729}"),
            (119, "\u{F72B}"), (116, "\u{F72C}"), (121, "\u{F72D}"),
            (99, "\u{F706}"), (118, "\u{F776}"), (0, "\u{F7FF}")]
        for (code, chars) in events {
            XCTAssertEqual(classify(chars, keyCode: code, flags: (1 << 23) | (1 << 21)), .passThrough,
                           "keyCode=\(code), chars=\(chars.unicodeScalars.first!.value)")
        }
    }

    func testCommandAndControlModifiedPrintableKeysPassThrough() {
        XCTAssertEqual(classify("x", flags: 1 << 20), .passThrough)
        XCTAssertEqual(classify("x", flags: 1 << 18), .passThrough)
    }

    func testCroatianAndOptionProducedCharactersAppend() {
        XCTAssertEqual(classify("č"), .append("č"))
        XCTAssertEqual(classify("@", "v", flags: 1 << 19), .append("@"))
    }

    func testBackspaceDeletesOneExtendedGraphemeOrPassesThroughWhenEmpty() {
        XCTAssertEqual(classify("\u{7F}", keyCode: 51, filter: "fč"), .deleteLast)
        XCTAssertEqual(classify("\u{7F}", keyCode: 51, filter: "fe\u{301}"), .deleteLast)
        XCTAssertEqual(classify("\u{7F}", keyCode: 51, filter: "f👩‍👩‍👧‍👦"), .deleteLast)
        XCTAssertEqual(classify("\u{7F}", keyCode: 51), .passThrough)
    }

    func testEscapeClearsOnlyNonemptyFilter() {
        XCTAssertEqual(classify("\u{1B}", keyCode: 53, filter: "fi"), .clear)
        XCTAssertEqual(classify("\u{1B}", keyCode: 53), .passThrough)
    }

    func testSpaceAndTextNavigationKeysRespectFilterSemantics() {
        XCTAssertEqual(classify(" ", keyCode: 49), .passThrough)
        XCTAssertEqual(classify(" ", keyCode: 49, filter: "fi"), .append(" "))
        XCTAssertEqual(classify("\t", keyCode: 48), .passThrough)
        XCTAssertEqual(classify("\r", keyCode: 36), .passThrough)
    }
    func testPaneNavigationBindingsRemainPresetScoped() throws {
        let registry = try CommandRegistry(definitions: BuiltInCommands.definitions)
        let parent = try XCTUnwrap(registry.command(id: "navigation.goParent"))
        let up = try XCTUnwrap(registry.command(id: "pane.cursorUp"))
        let down = try XCTUnwrap(registry.command(id: "pane.cursorDown"))
        let escape = try XCTUnwrap(registry.command(id: "view.cancelBranchListing"))
        for preset in KeyBindingPreset.allCases {
            XCTAssertTrue(parent.bindings(for: preset).allSatisfy { $0.scope == .pane })
            XCTAssertTrue(up.bindings(for: preset).allSatisfy { $0.scope == .paneBrief })
            XCTAssertTrue(down.bindings(for: preset).allSatisfy { $0.scope == .paneBrief })
            XCTAssertTrue(escape.bindings(for: preset).allSatisfy { $0.scope == .pane })
            XCTAssertTrue(parent.bindings(for: preset).contains(KeyBinding(key: .deleteBackward, scope: .pane)))
            XCTAssertTrue(up.bindings(for: preset).contains(KeyBinding(key: .arrow(.up), scope: .paneBrief)))
            XCTAssertTrue(down.bindings(for: preset).contains(KeyBinding(key: .arrow(.down), scope: .paneBrief)))
            XCTAssertTrue(escape.bindings(for: preset).contains(KeyBinding(key: .escape, scope: .pane)))
        }
    }

}
