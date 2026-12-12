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
        let entry = try await listedEntry(url)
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
        let fresh = try await LocalItemInfo(entry: listedEntry(url), allowingRename: true)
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

    private func listedEntry(_ url: URL) async throws -> PaneEntry {
        let listing = try await LocalPaneLocationProvider().list(.local(url.deletingLastPathComponent()))
        let entry = try XCTUnwrap(listing.entries.first { $0.name == url.lastPathComponent })
        XCTAssertNotNil(entry.localIdentity)
        return entry
    }

    func testReplacementsBetweenListingAndInspectorCannotBeEdited() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        for size in [5, 20] {
            let url = root.appendingPathComponent("sample-\(size)")
            try Data("hello".utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
            let entry = try await listedEntry(url)
            try FileManager.default.moveItem(at: url, to: url.appendingPathExtension("original"))
            try Data(repeating: 88, count: size).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
            let replacement = try await listedEntry(url)
            XCTAssertEqual(entry.modifiedAt, replacement.modifiedAt)
            XCTAssertNotEqual(entry.localIdentity, replacement.localIdentity)
            do {
                _ = try await LocalItemInfo(entry: entry, allowingRename: true)
                XCTFail("Stale listing accepted a replacement")
            } catch let error as CorePOSIXError {
                XCTAssertEqual(error.code, ESTALE)
            }
            let unverified = PaneEntry(id: entry.id, reference: entry.reference, name: entry.name, kind: .file,
                                       size: replacement.size, modifiedAt: replacement.modifiedAt)
            let metadata = try await LocalItemInfo(entry: unverified, allowingRename: true)
            XCTAssertNil(metadata.renameSource)
            XCTAssertFalse(metadata.canChangeFlags)
            XCTAssertThrowsError(try metadata.changeFlags(hidden: true))
            XCTAssertFalse(try FileAttributesEditing.read(url).isHidden)
        }
    }

    func testWriteOnlyOwnedFileCannotOfferDescriptorFlagEdits() async throws {
        guard geteuid() != 0 else { throw XCTSkip("Root can open a write-only file for reading") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("write-only")
        try Data("hello".utf8).write(to: url)
        XCTAssertEqual(chmod(url.path, 0o200), 0)
        defer { _ = chmod(url.path, 0o600) }
        let info = try await LocalItemInfo(entry: listedEntry(url), allowingRename: true)
        XCTAssertFalse(info.canChangeFlags)
        XCTAssertThrowsError(try info.changeFlags(hidden: true))
        XCTAssertFalse(try FileAttributesEditing.read(url).isHidden)
    }

    func testBranchSelectionCountsCoveredItemsOnceAndKeepsRootMetadata() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let parent = root.appendingPathComponent("parent", isDirectory: true)
        let nested = parent.appendingPathComponent("child", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = nested.appendingPathComponent("file")
        try Data("hello".utf8).write(to: file)
        XCTAssertEqual(chmod(parent.path, 0o750), 0)
        XCTAssertEqual(chmod(nested.path, 0o700), 0)
        XCTAssertEqual(chmod(file.path, 0o600), 0)
        var st = stat()
        XCTAssertEqual(lstat(file.path, &st), 0)
        let entries = try BranchListing.list(root: root, includeDirectories: true).entries.reversed().map {
            PaneEntry(id: .local($0.url.path), reference: .local($0.url), name: $0.name,
                      kind: $0.isDirectory ? .directory : .file, size: UInt64($0.size),
                      modifiedAt: $0.modifiedAt, localIdentity: $0.localIdentity)
        }
        XCTAssertEqual(entries.count, 3)
        let captured = try await LocalItemInfo(entry: XCTUnwrap(entries.first), allowingRename: true)
        XCTAssertNotNil(captured.renameSource)
        let totals = LocalSelectionInfo(entries)
        XCTAssertEqual(totals.bytes, 5)
        XCTAssertEqual(totals.allocated, UInt64(st.st_blocks * 512))
        XCTAssertEqual(totals.contents, 2)
        XCTAssertEqual(totals.modes, [0o750, 0o700, 0o600])
        XCTAssertFalse(totals.incomplete)
        let folders: Set<Data> = [Data("/Foo".utf8), Data("/é".utf8)]
        XCTAssertTrue(LocalSelectionInfo.isCovered("/Foo", by: [Data("/".utf8)]))
        XCTAssertTrue(LocalSelectionInfo.isCovered("/Foo/sub/file", by: folders))
        XCTAssertFalse(LocalSelectionInfo.isCovered("/Foo", by: folders))
        XCTAssertFalse(LocalSelectionInfo.isCovered("/foo/file", by: folders))
        XCTAssertFalse(LocalSelectionInfo.isCovered("/Foobar/file", by: folders))
        XCTAssertFalse(LocalSelectionInfo.isCovered("/e\u{301}/file", by: folders))
    }
}
