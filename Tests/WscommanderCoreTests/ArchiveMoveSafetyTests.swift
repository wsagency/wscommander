import Darwin
import Foundation
import XCTest
@testable import WscommanderCore

/// A move that copies and then deletes removes its source only when the source is still what
/// was copied: the archive file the entries were extracted from, the local entries as they were
/// before an archive or an upload read them, the remote file as it was listed before the download.
final class ArchiveMoveSafetyTests: XCTestCase {
    private var fixture: AutomationFixture!
    private var operations: PaneFileOperations { PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [])) }

    override func setUpWithError() throws {
        fixture = try AutomationFixture(self)
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    /// A ZIP at `name` holding the file `a` with `text`.
    private func makeArchive(_ name: String, holding text: String) throws -> URL {
        let staging = fixture.root.appendingPathComponent("stage-\(name)", isDirectory: true)
        try write(text, to: staging.appendingPathComponent("a"))
        let archive = fixture.root.appendingPathComponent(name)
        _ = try ZipArchiveWriter.create(from: [staging.appendingPathComponent("a")], at: archive)
        return archive
    }

    private func entryPaths(_ archive: URL) throws -> Set<String> {
        Set(try ZipArchive(url: archive).entries.map { $0.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) })
    }

    /// The text of the file `path` inside `archive`.
    private func entryText(_ archive: URL, _ path: String) async throws -> String? {
        let out = fixture.root.appendingPathComponent("read-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: false)
        let report = await operations.perform(.copy([.archive(archiveURL: archive, path: path)], to: .local(out)))
        guard report.succeeded else { return nil }
        return read(out.appendingPathComponent((path as NSString).lastPathComponent))
    }

    private func failure(_ report: PaneOperationReport, file: StaticString = #filePath, line: UInt = #line) -> String? {
        guard case .failed(let reason)? = report.items.first?.outcome else {
            XCTFail("the item did not fail: \(report)", file: file, line: line)
            return nil
        }
        return reason
    }

    // MARK: Archive → local

    /// The reviewed case: entry `a` is moved onto an occupied local name, the archive file is
    /// replaced while the conflict sheet is open, and the answer is Overwrite. The destination
    /// got the old bytes, the replacement archive's newer `a` was deleted, and the move succeeded.
    func testAMoveOutOfAnArchiveKeepsTheEntryOfAnArchiveReplacedDuringTheConflict() async throws {
        let archive = try makeArchive("source.zip", holding: "OLD COPIED VERSION")
        let replacement = try makeArchive("replacement.zip", holding: "NEW IRREPLACEABLE VERSION")
        let destination = fixture.right
        try write("OLD DEST", to: destination.appendingPathComponent("a"))

        let report = await operations.perform(.move([.archive(archiveURL: archive, path: "a")], to: .local(destination)),
                                              resolveConflict: { _ in
            precondition(Darwin.rename(replacement.path, archive.path) == 0)
            return .replace
        })

        let reason = failure(report)
        XCTAssertTrue(reason?.contains("source.zip") == true, reason ?? "")
        XCTAssertEqual(try entryPaths(archive), ["a"], "the replacement archive lost its entry")
        let kept = try await entryText(archive, "a")
        XCTAssertEqual(kept, "NEW IRREPLACEABLE VERSION")
    }

    /// The same archive file, rewritten in place while the conflict is open.
    func testAMoveOutOfAnArchiveKeepsTheEntryOfAnArchiveRewrittenDuringTheConflict() async throws {
        let archive = try makeArchive("source.zip", holding: "OLD COPIED VERSION")
        let newer = try makeArchive("newer.zip", holding: "NEWER VERSION, LONGER THAN THE OLD ONE")
        let destination = fixture.right
        try write("OLD DEST", to: destination.appendingPathComponent("a"))

        let report = await operations.perform(.move([.archive(archiveURL: archive, path: "a")], to: .local(destination)),
                                              resolveConflict: { _ in
            try! Data(contentsOf: newer).write(to: archive, options: [])
            return .replace
        })

        _ = failure(report)
        let kept = try await entryText(archive, "a")
        XCTAssertEqual(kept, "NEWER VERSION, LONGER THAN THE OLD ONE")
    }

    /// The reviewed case: the archive is rewritten in place, through its own inode, with another
    /// valid archive of the same size, and its modification time is put back. Only the change
    /// time tells the two apart.
    func testAMoveOutOfAnArchiveKeepsTheEntryOfAnArchiveRewrittenInPlaceWithItsSizeAndTimeRestored() async throws {
        let archive = try makeArchive("source.zip", holding: String(repeating: "A", count: 4096))
        let other = try makeArchive("other.zip", holding: String(repeating: "B", count: 4096))
        let replacement = try Data(contentsOf: other)
        var info = stat()
        XCTAssertEqual(stat(archive.path, &info), 0)
        try XCTSkipUnless(Int(info.st_size) == replacement.count, "the two archives differ in size")
        let times = [info.st_atimespec, info.st_mtimespec]
        let destination = fixture.right
        try write("OLD DEST", to: destination.appendingPathComponent("a"))

        let report = await operations.perform(.move([.archive(archiveURL: archive, path: "a")], to: .local(destination)),
                                              resolveConflict: { _ in
            let descriptor = open(archive.path, O_WRONLY)
            precondition(descriptor >= 0)
            replacement.withUnsafeBytes { precondition(Darwin.write(descriptor, $0.baseAddress, $0.count) == $0.count) }
            precondition(futimens(descriptor, times) == 0)
            close(descriptor)
            return .replace
        })

        var after = stat()
        XCTAssertEqual(stat(archive.path, &after), 0)
        XCTAssertEqual(after.st_ino, info.st_ino)
        XCTAssertEqual(after.st_size, info.st_size)
        XCTAssertEqual(after.st_mtimespec.tv_nsec, info.st_mtimespec.tv_nsec)
        _ = failure(report)
        XCTAssertEqual(try entryPaths(archive), ["a"], "the rewritten archive lost its entry")
        let kept = try await entryText(archive, "a")
        XCTAssertEqual(kept, String(repeating: "B", count: 4096))
    }

    func testAnUndisturbedMoveOutOfAnArchiveStillRemovesTheEntry() async throws {
        let staging = fixture.root.appendingPathComponent("stage", isDirectory: true)
        try write("a", to: staging.appendingPathComponent("a"))
        try write("b", to: staging.appendingPathComponent("b"))
        let archive = fixture.root.appendingPathComponent("two.zip")
        _ = try ZipArchiveWriter.create(from: [staging.appendingPathComponent("a"), staging.appendingPathComponent("b")], at: archive)
        try write("OLD DEST", to: fixture.right.appendingPathComponent("a"))

        // Two sources of one archive: the second is extracted from the archive the first removal wrote.
        let report = await operations.perform(.move([.archive(archiveURL: archive, path: "a"), .archive(archiveURL: archive, path: "b")],
                                                    to: .local(fixture.right)), resolveConflict: { _ in .replace })
        XCTAssertEqual(report.items.map(\.outcome), [.completed, .completed], "\(report.items)")
        XCTAssertEqual(read(fixture.right.appendingPathComponent("a")), "a")
        XCTAssertEqual(read(fixture.right.appendingPathComponent("b")), "b")
        XCTAssertEqual(try entryPaths(archive), [])
    }

    // MARK: Archive → remote

    func testAMoveFromAnArchiveToARemoteKeepsTheEntryOfAnArchiveReplacedDuringTheUpload() async throws {
        let archive = try makeArchive("source.zip", holding: "OLD COPIED VERSION")
        let replacement = try makeArchive("replacement.zip", holding: "NEW IRREPLACEABLE VERSION")
        let remote = HookedUploads { precondition(Darwin.rename(replacement.path, archive.path) == 0) }
        let profile = RemoteConnectionProfile(id: "srv", host: "example.invalid", username: "u", protocolKind: .sftp)
        let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in remote }))

        let report = await operations.perform(.move([.archive(archiveURL: archive, path: "a")],
                                                    to: .remote(profileID: "srv", path: "/")))

        _ = failure(report)
        let uploaded = await remote.uploads
        XCTAssertEqual(uploaded, ["/a": "OLD COPIED VERSION"])
        XCTAssertEqual(try entryPaths(archive), ["a"], "the replacement archive lost its entry")
    }

    // MARK: Local → archive

    private func emptyArchive(_ name: String = "target.zip") throws -> URL {
        let seed = fixture.root.appendingPathComponent("seed.txt")
        try write("seed", to: seed)
        let archive = fixture.root.appendingPathComponent(name)
        _ = try ZipArchiveWriter.create(from: [seed], at: archive)
        return archive
    }

    /// While the archive is being rewritten, a file of the moved folder is rewritten and another
    /// appears. Neither is in the archive in that state, so the move must leave both.
    func testAMoveIntoAnArchiveRemovesOnlyWhatTheArchiveReadUnchanged() async throws {
        let archive = try emptyArchive()
        let source = fixture.left.appendingPathComponent("docs", isDirectory: true)
        try write("stable", to: source.appendingPathComponent("stable.txt"))
        try write("first version", to: source.appendingPathComponent("edited.txt"))
        try write("deep", to: source.appendingPathComponent("sub/deep.txt"))
        let changes = SourceChanges {
            try! Data("SECOND VERSION, NOT ARCHIVED".utf8).write(to: source.appendingPathComponent("edited.txt"))
            try! Data("ARRIVED LATE".utf8).write(to: source.appendingPathComponent("sub/late.txt"))
        }

        let report = await operations.perform(.move([.local(source)], to: .archive(archiveURL: archive, innerPath: "")),
                                              progress: { _ in changes.runOnce() })

        XCTAssertTrue(changes.didRun, "the archive writer reported no progress")
        XCTAssertEqual(read(source.appendingPathComponent("edited.txt")), "SECOND VERSION, NOT ARCHIVED")
        XCTAssertEqual(read(source.appendingPathComponent("sub/late.txt")), "ARRIVED LATE")
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.appendingPathComponent("stable.txt").path),
                       "an unchanged, archived file is removed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.appendingPathComponent("sub/deep.txt").path))
        let reason = failure(report)
        XCTAssertTrue(reason?.contains(source.path) == true, reason ?? "")
        let archived = try await entryText(archive, "docs/stable.txt")
        XCTAssertEqual(archived, "stable")
    }

    /// A file of the moved folder that the user chose to Skip is not in the archive. Like a move
    /// out of an archive, the move then keeps its source.
    func testAMoveIntoAnArchiveKeepsTheSourceWhenAConflictInItWasSkipped() async throws {
        let seed = fixture.root.appendingPathComponent("seed/docs", isDirectory: true)
        try write("ARCHIVE'S OWN", to: seed.appendingPathComponent("clash.txt"))
        let archive = fixture.root.appendingPathComponent("target.zip")
        // Without an entry for the folder itself, so adding the folder merges into it.
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = seed.deletingLastPathComponent()
        zip.arguments = ["-q", "-D", "-r", archive.path, "docs"]
        try zip.run()
        zip.waitUntilExit()
        XCTAssertEqual(zip.terminationStatus, 0)
        XCTAssertEqual(try entryPaths(archive), ["docs/clash.txt"])
        let source = fixture.left.appendingPathComponent("docs", isDirectory: true)
        try write("SOURCE'S OWN", to: source.appendingPathComponent("clash.txt"))
        try write("other", to: source.appendingPathComponent("other.txt"))

        let report = await operations.perform(.move([.local(source)], to: .archive(archiveURL: archive, innerPath: "")),
                                              resolveConflict: { _ in .skip })

        XCTAssertEqual(report.items.map(\.outcome), [.completed], "\(report.items)")
        XCTAssertEqual(read(source.appendingPathComponent("clash.txt")), "SOURCE'S OWN", "the skipped file was deleted")
        XCTAssertEqual(read(source.appendingPathComponent("other.txt")), "other")
        let kept = try await entryText(archive, "docs/clash.txt")
        XCTAssertEqual(kept, "ARCHIVE'S OWN")
        let added = try await entryText(archive, "docs/other.txt")
        XCTAssertEqual(added, "other")
    }

    func testAnUndisturbedMoveIntoAnArchiveStillRemovesTheSource() async throws {
        let archive = try emptyArchive()
        let source = fixture.left.appendingPathComponent("docs", isDirectory: true)
        try write("one", to: source.appendingPathComponent("one.txt"))
        try write("deep", to: source.appendingPathComponent("sub/deep.txt"))
        try FileManager.default.createDirectory(at: source.appendingPathComponent("empty"), withIntermediateDirectories: false)

        let report = await operations.perform(.move([.local(source), .local(fixture.file)],
                                                    to: .archive(archiveURL: archive, innerPath: "")))

        XCTAssertEqual(report.items.map(\.outcome), [.completed, .completed], "\(report.items)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.file.path))
        XCTAssertTrue(try entryPaths(archive).isSuperset(of: ["docs/one.txt", "docs/sub/deep.txt", "docs/empty", "a.txt"]))
    }

    // MARK: Local ↔ remote

    func testAMoveToARemoteKeepsALocalFileThatChangedAfterItWasUploaded() async throws {
        let source = fixture.left.appendingPathComponent("report.txt")
        try write("first version", to: source)
        let remote = HookedUploads { try! Data("SECOND VERSION, NOT UPLOADED".utf8).write(to: source) }
        let profile = RemoteConnectionProfile(id: "srv", host: "example.invalid", username: "u", protocolKind: .sftp)
        let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in remote }))

        let report = await operations.perform(.move([.local(source)], to: .remote(profileID: "srv", path: "/")))

        let reason = failure(report)
        XCTAssertTrue(reason?.contains(source.path) == true, reason ?? "")
        XCTAssertEqual(read(source), "SECOND VERSION, NOT UPLOADED")
        let uploaded = await remote.uploads
        XCTAssertEqual(uploaded, ["/report.txt": "first version"])

        // Undisturbed, the same move removes the file.
        let quiet = HookedUploads {}
        let quietOperations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in quiet }))
        let moved = await quietOperations.perform(.move([.local(source)], to: .remote(profileID: "srv", path: "/")))
        XCTAssertEqual(moved.items.map(\.outcome), [.completed], "\(moved.items)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
    }

    func testAMoveFromARemoteKeepsARemoteFileTheListingShowsChangedAfterTheDownload() async throws {
        let profile = RemoteConnectionProfile(id: "srv", host: "example.invalid", username: "u", protocolKind: .sftp)
        for changes in [true, false] {
            let remote = ListedDownloads(changesAfterDownload: changes)
            let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in remote }))
            let destination = fixture.right.appendingPathComponent("from-remote-\(changes)", isDirectory: true)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)

            let report = await operations.perform(.move([.remote(profileID: "srv", path: "/data.bin")], to: .local(destination)))

            XCTAssertEqual(read(destination.appendingPathComponent("data.bin")), "first version", "\(changes)")
            let deleted = await remote.deleted
            if changes {
                let reason = failure(report)
                XCTAssertTrue(reason?.contains("/data.bin") == true, reason ?? "")
                XCTAssertEqual(deleted, [], "the remote file changed after it was downloaded and was deleted anyway")
            } else {
                XCTAssertEqual(report.items.map(\.outcome), [.completed], "\(report.items)")
                XCTAssertEqual(deleted, ["/data.bin"])
            }
        }
    }

    // MARK: Pack with "move to archive"

    func testPackThatMovesItsSourcesRemovesOnlyWhatItArchivedUnchanged() async throws {
        let source = fixture.left.appendingPathComponent("docs", isDirectory: true)
        try write("stable", to: source.appendingPathComponent("stable.txt"))
        try write("first version", to: source.appendingPathComponent("edited.txt"))
        let archive = fixture.right.appendingPathComponent("packed.zip")
        let changes = SourceChanges {
            try! Data("SECOND VERSION, NOT ARCHIVED".utf8).write(to: source.appendingPathComponent("edited.txt"))
            try! Data("ARRIVED LATE".utf8).write(to: source.appendingPathComponent("late.txt"))
        }

        let report = await operations.perform(.pack([.local(source)], named: "packed", into: .local(fixture.right),
                                                    options: ArchivePackOptions(moveSources: true)),
                                              progress: { _ in changes.runOnce() })

        XCTAssertTrue(changes.didRun, "the archive writer reported no progress")
        XCTAssertEqual(read(source.appendingPathComponent("edited.txt")), "SECOND VERSION, NOT ARCHIVED")
        XCTAssertEqual(read(source.appendingPathComponent("late.txt")), "ARRIVED LATE")
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.appendingPathComponent("stable.txt").path))
        XCTAssertTrue(report.items.contains { if case .failed = $0.outcome { true } else { false } }, "\(report.items)")
        let archived = try await entryText(archive, "docs/stable.txt")
        XCTAssertEqual(archived, "stable")
    }

    func testAnUndisturbedPackThatMovesItsSourcesStillRemovesThem() async throws {
        let source = fixture.left.appendingPathComponent("docs", isDirectory: true)
        for (separate, name) in [(false, "packed"), (true, "docs")] {
            try write("one", to: source.appendingPathComponent("one.txt"))
            try write("deep", to: source.appendingPathComponent("sub/deep.txt"))
            let report = await operations.perform(.pack([.local(source)], named: name, into: .local(fixture.right),
                                                        options: ArchivePackOptions(moveSources: true, separateArchives: separate)))
            XCTAssertTrue(report.succeeded, "\(name): \(report.items)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: source.path), name)
            let archive = fixture.right.appendingPathComponent(name + ".zip")
            XCTAssertTrue(try entryPaths(archive).isSuperset(of: ["docs/one.txt", "docs/sub/deep.txt"]), name)
        }
    }
}

/// Runs a change to a move's local source once, from the archive writer's first progress report:
/// after the move recorded what it is about to archive, and before it removes the source.
private final class SourceChanges: @unchecked Sendable {
    private let lock = NSLock()
    private var ran = false
    private let change: @Sendable () -> Void

    init(_ change: @escaping @Sendable () -> Void) { self.change = change }

    var didRun: Bool { lock.lock(); defer { lock.unlock() }; return ran }

    func runOnce() {
        lock.lock()
        let first = !ran
        ran = true
        lock.unlock()
        if first { change() }
    }
}

/// A remote that records uploaded text and runs a hook after each upload.
private actor HookedUploads: RemoteFileSystem {
    private let afterUpload: @Sendable () -> Void
    private(set) var uploads: [String: String] = [:]
    init(afterUpload: @escaping @Sendable () -> Void) { self.afterUpload = afterUpload }
    func list(path: String) async throws -> [RemoteEntry] { [] }
    func download(from remotePath: String, to localURL: URL, conflict: RemoteConflictPolicy,
                  progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome { .completed }
    func upload(from localURL: URL, to remotePath: String, conflict: RemoteConflictPolicy,
                progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
        uploads[remotePath] = try String(contentsOf: localURL, encoding: .utf8)
        afterUpload()
        return .completed
    }
    func makeDirectory(path: String) async throws {}
    func delete(path: String, isDirectory: Bool) async throws {}
    func rename(from sourcePath: String, to destinationPath: String) async throws {}
    func disconnect() async {}
}

/// A remote with one file whose listing shows another size once the file has been downloaded.
private actor ListedDownloads: RemoteFileSystem {
    private let changesAfterDownload: Bool
    private var size: UInt64 = 13
    private(set) var deleted: [String] = []
    init(changesAfterDownload: Bool) { self.changesAfterDownload = changesAfterDownload }
    func list(path: String) async throws -> [RemoteEntry] {
        [RemoteEntry(name: "data.bin", isDirectory: false, isSymlink: false, size: size,
                     modified: Date(timeIntervalSince1970: 1_700_000_000), permissions: nil)]
    }
    func download(from remotePath: String, to localURL: URL, conflict: RemoteConflictPolicy,
                  progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
        try Data("first version".utf8).write(to: localURL)
        if changesAfterDownload { size = 99 }
        return .completed
    }
    func upload(from localURL: URL, to remotePath: String, conflict: RemoteConflictPolicy,
                progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome { .completed }
    func makeDirectory(path: String) async throws {}
    func delete(path: String, isDirectory: Bool) async throws { deleted.append(path) }
    func rename(from sourcePath: String, to destinationPath: String) async throws {}
    func disconnect() async {}
}
