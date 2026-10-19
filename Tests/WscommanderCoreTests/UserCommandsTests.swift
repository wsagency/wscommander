import Foundation
import XCTest
@testable import WscommanderCore

final class UserCommandsTests: XCTestCase {
    func testOrderedCommandsAndVersionedStoreRoundTrip() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let commands = try UserCommands(entries: [
            UserCommandEntry(title: "Copy", symbolName: "doc.on.doc", kind: .shell(command: "cp"), parameterTemplate: "%P %T"),
            UserCommandEntry(title: "Editor", symbolName: "pencil", kind: .openApplication(bundlePath: "/Applications/Edit.app")),
            UserCommandEntry(title: "Refresh", symbolName: "arrow.clockwise", kind: .internalCommand(identifier: "refresh"))
        ])
        var reordered = commands
        try reordered.move(from: 2, to: 0)
        XCTAssertEqual(reordered.entries.map(\.title), ["Refresh", "Copy", "Editor"])

        let store = UserCommandsStore(url: root.appendingPathComponent("nested/user-commands.json"))
        try store.save(reordered)
        XCTAssertEqual(try store.load(), reordered)
        let document = try JSONSerialization.jsonObject(with: Data(contentsOf: store.url)) as? [String: Any]
        XCTAssertEqual(document?["schemaVersion"] as? Int, UserCommandsStore.currentSchemaVersion)
    }

    func testStoreRejectsInvalidDocumentsAndUnknownVersions() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("commands.json")
        let store = UserCommandsStore(url: file)

        try "invalid".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try store.load()) { error in
            XCTAssertEqual(error as? UserCommandsError, .invalidDocument)
        }
        try "{\"schemaVersion\":99,\"entries\":[]}".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try store.load()) { error in
            XCTAssertEqual(error as? UserCommandsError, .unsupportedSchemaVersion(99))
        }
    }

    func testEveryParameterTokenIsExpandedAndShellQuotedSafely() {
        let parameters = UserCommandParameters(
            sourcePath: "/tmp/source file's $name.txt",
            targetPath: "/tmp/target; touch INJECTED",
            currentFileName: "report final.tar.gz",
            selectedNames: ["one file.txt", "quote'and $dollar"],
            selectedPaths: ["/tmp/one file.txt", "/tmp/quote'and $dollar"]
        )
        let expanded = UserCommands.expandParameters(
            in: "cp %P %T -- %N %n %E %S %F %%",
            using: parameters
        )

        XCTAssertEqual(
            expanded,
            "cp '/tmp/source file'\\''s $name.txt' '/tmp/target; touch INJECTED' -- 'report final.tar.gz' 'report final.tar' 'gz' 'one file.txt' 'quote'\\''and $dollar' '/tmp/one file.txt' '/tmp/quote'\\''and $dollar' %"
        )
    }

    func testParameterExpansionUsesSourceNameWhenCurrentNameIsAbsent() {
        let parameters = UserCommandParameters(sourcePath: "/tmp/a folder/archive.tar.gz")
        let expanded = UserCommands.expandParameters(in: "%N|%n|%E", using: parameters)
        XCTAssertEqual(expanded, "'archive.tar.gz'|'archive.tar'|'gz'")
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
