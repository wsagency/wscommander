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
            UserCommandEntry(title: "Refresh", symbolName: "arrow.clockwise", kind: .internalCommand(identifier: "refresh")),
            UserCommandEntry(title: "Direct Copy", symbolName: "doc.on.doc", kind: .directSMBCopy(routePath: "~/Library/Application Support/Wscommander/direct-copy.json"))
        ])
        var reordered = commands
        try reordered.move(from: 2, to: 0)
        XCTAssertEqual(reordered.entries.map(\.title), ["Refresh", "Copy", "Editor", "Direct Copy"])

        let store = UserCommandsStore(url: root.appendingPathComponent("nested/user-commands.json"))
        try store.save(reordered)
        XCTAssertEqual(try store.load(), reordered)
        let document = try JSONSerialization.jsonObject(with: Data(contentsOf: store.url)) as? [String: Any]
        XCTAssertEqual(document?["schemaVersion"] as? Int, UserCommandsStore.currentSchemaVersion)
    }
    func testVersionOneInternalCommandsMigrateToStableRegistryIdentifiers() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("commands.json")
        let old = try UserCommands(entries: [
            UserCommandEntry(title: "Refresh", symbolName: "arrow.clockwise", kind: .internalCommand(identifier: "refresh")),
            UserCommandEntry(title: "Parent", symbolName: "arrow.up", kind: .internalCommand(identifier: "up")),
            UserCommandEntry(title: "Home", symbolName: "house", kind: .internalCommand(identifier: "home")),
            UserCommandEntry(title: "Tree", symbolName: "tree", kind: .internalCommand(identifier: "tree")),
            UserCommandEntry(title: "Custom", symbolName: "play", kind: .internalCommand(identifier: "plugin.custom"))
        ])
        let legacy = LegacyUserCommandsDocument(schemaVersion: 1, entries: old.entries)
        try JSONEncoder().encode(legacy).write(to: file)

        let loaded = try UserCommandsStore(url: file).load()
        let identifiers = loaded.entries.compactMap { entry -> String? in
            guard case .internalCommand(let identifier) = entry.kind else { return nil }
            return identifier
        }
        XCTAssertEqual(identifiers, ["navigation.refresh", "navigation.goParent", "navigation.goHome", "view.toggleDirectoryTree", "plugin.custom"])
        let migrated = try JSONDecoder().decode(LegacyUserCommandsDocument.self, from: Data(contentsOf: file))
        XCTAssertEqual(migrated.schemaVersion, UserCommandsStore.currentSchemaVersion)
        let persistedIdentifiers = migrated.entries.compactMap { entry -> String? in
            guard case .internalCommand(let identifier) = entry.kind else { return nil }
            return identifier
        }
        XCTAssertEqual(persistedIdentifiers, identifiers)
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
private struct LegacyUserCommandsDocument: Codable {
    let schemaVersion: Int
    let entries: [UserCommandEntry]
}
