import Foundation
import XCTest
@testable import WscommanderCore

final class DirectoryHotlistTests: XCTestCase {
    func testHotlistAddRenameRemoveMoveAndReorder() throws {
        var hotlist = try DirectoryHotlist()
        let first = try hotlist.add(name: "Projects", path: "/Users/test/Projects", group: "Work", shortcutIndex: 1)
        let second = try hotlist.add(name: "Downloads", path: "/Users/test/Downloads", shortcutIndex: 2)
        let third = try hotlist.add(name: "Archive", path: "/Users/test/Archive")

        try hotlist.rename(at: 1, to: "Incoming")
        try hotlist.move(from: 2, to: 0)
        XCTAssertEqual(hotlist.entries.map(\.id), [third.id, first.id, second.id])
        XCTAssertEqual(hotlist.entries[2].name, "Incoming")

        try hotlist.reorder(by: [second.id, third.id, first.id])
        XCTAssertEqual(hotlist.entries.map(\.id), [second.id, third.id, first.id])
        XCTAssertEqual(try hotlist.remove(at: 1), third)
        XCTAssertEqual(hotlist.entries.map(\.id), [second.id, first.id])
    }

    func testAddCurrentDirectoryDeduplicatesStandardizedPaths() throws {
        var hotlist = try DirectoryHotlist()
        let directory = URL(fileURLWithPath: "/tmp/hotlist/../hotlist", isDirectory: true)

        XCTAssertTrue(try hotlist.addCurrentDirectory(directory, name: "Hotlist"))
        XCTAssertFalse(try hotlist.addCurrentDirectory(
            URL(fileURLWithPath: "/tmp/hotlist", isDirectory: true),
            name: "Duplicate"
        ))
        XCTAssertEqual(hotlist.entries.count, 1)
        XCTAssertEqual(hotlist.entries[0].path, "/tmp/hotlist")
    }

    func testVersionedStoreRoundTripsAndCreatesMissingStore() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DirectoryHotlistStore(url: directory.appendingPathComponent("hotlist.json"))

        XCTAssertEqual(try store.load(), try DirectoryHotlist())
        var hotlist = try DirectoryHotlist()
        try hotlist.add(name: "Home", path: "/Users/test", group: "Places", shortcutIndex: 4)
        try store.save(hotlist)

        let loaded = try store.load()
        XCTAssertEqual(loaded, hotlist)
        let document = try JSONSerialization.jsonObject(with: Data(contentsOf: store.url)) as? [String: Any]
        XCTAssertEqual(document?["schemaVersion"] as? Int, DirectoryHotlistStore.currentSchemaVersion)
    }

    func testStoreRejectsUnsupportedVersionAndInvalidDocument() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("hotlist.json")
        let store = DirectoryHotlistStore(url: url)

        try "{\"schemaVersion\":99,\"entries\":[]}".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try store.load()) { error in
            guard case DirectoryHotlistError.unsupportedSchemaVersion(99) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }

        try "not json".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try store.load()) { error in
            guard case DirectoryHotlistError.invalidDocument = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
