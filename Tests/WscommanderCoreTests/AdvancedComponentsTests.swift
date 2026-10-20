import Foundation
import XCTest
@testable import WscommanderCore

final class AdvancedComponentsTests: XCTestCase {
    func testCommandLineHistoryKeepsNewestUniqueCommandsAndLimit() {
        var history = CommandLineHistory()
        history.add("first")
        history.add("second")
        history.add("first")
        XCTAssertEqual(history.commands, ["first", "second"])
        for index in 0..<(CommandLineHistory.maximumCount + 5) { history.add("command-\(index)") }
        XCTAssertEqual(history.commands.count, CommandLineHistory.maximumCount)
        XCTAssertEqual(history.commands.first, "command-\(CommandLineHistory.maximumCount + 4)")
    }

    func testUserCommandParameterExpansionQuotesPathsWithApostrophes() {
        let parameters = UserCommandParameters(sourcePath: "/tmp/source's", targetPath: "/tmp/target", currentFileName: "file name.txt", selectedNames: ["file name.txt"], selectedPaths: ["/tmp/file name.txt"])
        let expanded = UserCommands.expandParameters(in: "%P %T %N %S %F", using: parameters)
        XCTAssertEqual(expanded, "'/tmp/source'\\''s' '/tmp/target' 'file name.txt' 'file name.txt' '/tmp/file name.txt'")
    }

    func testHotlistStoreRoundTripsOrderedGroupedAndShortcutEntries() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DirectoryHotlistStore(url: directory.appendingPathComponent("hotlist.json"))
        let expected = try DirectoryHotlist(entries: [
            DirectoryHotlistEntry(name: "Source", path: "/tmp/source", group: "Project", shortcutIndex: 1),
            DirectoryHotlistEntry(name: "Target", path: "/tmp/target")
        ])
        try store.save(expected)
        XCTAssertEqual(try store.load(), expected)
    }
}
