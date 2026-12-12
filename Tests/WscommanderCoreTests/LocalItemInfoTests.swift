import Darwin
import XCTest
@testable import WscommanderCore

final class LocalItemInfoTests: XCTestCase {
    func testSelectionUsesDistinctRootModesAndRecursiveSizes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("tiny.txt")
        try Data("hello".utf8).write(to: file)
        try Data("world".utf8).write(to: folder.appendingPathComponent("nested.txt"))
        XCTAssertEqual(chmod(file.path, 0o600), 0)
        XCTAssertEqual(chmod(folder.path, 0o750), 0)
        let entries = [PaneEntry(id: .local(file.path), reference: .local(file), name: "tiny.txt",
                                 kind: .file, size: nil, modifiedAt: nil),
                       PaneEntry(id: .local(folder.path), reference: .local(folder), name: "folder",
                                 kind: .directory, size: nil, modifiedAt: nil)]
        let summary = LocalSelectionInfo(entries)
        XCTAssertEqual(summary.contents, 1)
        XCTAssertEqual(summary.bytes, 10)
        XCTAssertEqual(summary.modes, [0o600, 0o750])
        XCTAssertFalse(summary.incomplete)
        try FileManager.default.removeItem(at: file)
        let partial = LocalSelectionInfo(entries)
        XCTAssertTrue(partial.incomplete)
        XCTAssertEqual(partial.bytes, 5)
    }

    func testFlagsAndDigestStayBoundToInspectedVersion() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("sample.txt")
        try Data("abc".utf8).write(to: url)
        defer { _ = chflags(url.path, 0) }
        let entry = PaneEntry(id: .local(url.path), reference: .local(url), name: url.lastPathComponent,
                              kind: .file, size: 3, modifiedAt: nil)
        let info = try await LocalItemInfo(entry: entry, allowingRename: true)
        XCTAssertNotNil(info.renameSource)
        XCTAssertEqual(info.bytes, 3)
        XCTAssertEqual(try info.digest(.crc32), "352441c2")
        XCTAssertEqual(try info.digest(.sha256), try FileChecksums.digest(url, algorithm: .sha256))
        XCTAssertEqual(try info.digest(.blake3), try FileChecksums.digest(url, algorithm: .blake3))
        try info.changeFlags(hidden: true)
        let hidden = try await LocalItemInfo(entry: entry, allowingRename: false, replacing: info)
        XCTAssertTrue(hidden.attributes.isHidden)
        XCTAssertNil(hidden.renameSource)
        try hidden.changeFlags(locked: true)
        let locked = try await LocalItemInfo(entry: entry, allowingRename: true, replacing: hidden)
        XCTAssertNil(locked.renameSource)
        XCTAssertTrue(locked.attributes.isLocked)
        try locked.changeFlags(locked: false)
        let unlocked = try await LocalItemInfo(entry: entry, allowingRename: true, replacing: locked)
        XCTAssertTrue(unlocked.attributes.isHidden)
        try FileManager.default.moveItem(at: url, to: root.appendingPathComponent("original.txt"))
        try Data("xyz".utf8).write(to: url)
        XCTAssertThrowsError(try unlocked.changeFlags(hidden: true))
        XCTAssertThrowsError(try unlocked.digest(.sha256))
        XCTAssertFalse(try FileAttributesEditing.read(url).isHidden)
        let fresh = try await LocalItemInfo(entry: entry, allowingRename: true)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: "original.txt")
        XCTAssertThrowsError(try fresh.changeFlags(hidden: false))
        let linkEntry = PaneEntry(id: .local(url.path), reference: .local(url), name: url.lastPathComponent,
                                  kind: .symbolicLink, size: nil, modifiedAt: nil)
        let link = try await LocalItemInfo(entry: linkEntry, allowingRename: true)
        XCTAssertFalse(link.canChangeFlags)
        XCTAssertNil(link.renameSource)
        XCTAssertThrowsError(try link.changeFlags(hidden: false))
        XCTAssertTrue(try FileAttributesEditing.read(root.appendingPathComponent("original.txt")).isHidden)
    }
}
