import Darwin
import Foundation
import XCTest
@testable import WscommanderCore

/// A recursive removal works on folders it holds open. While it runs, such a folder can be moved
/// onto a protected location with its old path created again: the removal must stop there, and
/// must not remove the folder that took the old path.
final class RemovalSafetyTests: XCTestCase {
    private var fixture: AutomationFixture!
    private var home: URL { fixture.root.appendingPathComponent("fake-home", isDirectory: true) }
    private var homeAside: URL { fixture.root.appendingPathComponent("home-before", isDirectory: true) }
    private var source: URL { fixture.root.appendingPathComponent("source", isDirectory: true) }
    private var protected: ProtectedLocations { ProtectedLocations(homeDirectory: home.path) }
    private let fileCount = 5000

    override func setUpWithError() throws {
        fixture = try AutomationFixture(self)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        try Data("KEEP".utf8).write(to: home.appendingPathComponent("marker"))
    }

    private func makeSource() throws {
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
        for index in 0..<fileCount { try Data("x".utf8).write(to: source.appendingPathComponent("f\(index)")) }
    }

    private func emptyArchive() throws -> URL {
        let seed = fixture.root.appendingPathComponent("seed.txt")
        try Data("seed".utf8).write(to: seed)
        let archive = fixture.root.appendingPathComponent("out.zip")
        _ = try ZipArchiveWriter.create(from: [seed], at: archive)
        return archive
    }

    /// Runs `operation` and, as soon as its removal has taken the first entry out of the source,
    /// moves Home aside, moves the source folder to Home's path, and creates an empty folder at
    /// the source's old path. Asserts that the removal stopped there.
    private func assertRemovalStopsWhenTheHeldFolderBecomesHome(
        _ operation: PaneOperation, with operations: PaneFileOperations? = nil,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let relocation = RelocationDuringRemoval(source: source, onto: home, movingAside: homeAside)
        try relocation.start()
        let operations = operations ?? PaneFileOperations(remote: RemotePaneLocationProvider(profiles: []))

        let report = await operations.perform(operation.protecting(protected))

        let left = try XCTUnwrap(relocation.wait(), "the source was not relocated while it was being removed", file: file, line: line)
        // The folder at Home's path is the held source. At most the one removal that was already
        // past its check when the folder moved may still have happened.
        let remaining = try FileManager.default.contentsOfDirectory(atPath: home.path).count
        XCTAssertGreaterThanOrEqual(remaining, left - 1, "the folder that became Home was emptied", file: file, line: line)
        XCTAssertGreaterThan(remaining, 0, file: file, line: line)
        var decoy = stat()
        XCTAssertEqual(lstat(source.path, &decoy), 0, "the folder created at the source's old path was removed", file: file, line: line)
        XCTAssertEqual(try String(contentsOf: homeAside.appendingPathComponent("marker"), encoding: .utf8), "KEEP", file: file, line: line)
        guard case .failed(let reason)? = report.items.last?.outcome else {
            return XCTFail("the operation did not fail: \(report.items)", file: file, line: line)
        }
        // Which check notices first depends on timing: the held folder is at Home's path, or
        // the source's path no longer names the held folder. Both stop the removal.
        XCTAssertTrue(reason.contains("home folder") || reason.contains("The source changed"), reason, file: file, line: line)
    }

    /// The reviewed case: the source cleanup that ends a move into a ZIP.
    func testAMoveIntoAnArchiveStopsRemovingASourceFolderThatBecameHome() async throws {
        try makeSource()
        let archive = try emptyArchive()
        try await assertRemovalStopsWhenTheHeldFolderBecomesHome(
            .move([.local(source)], to: .archive(archiveURL: archive, innerPath: "")))
    }

    func testPackThatMovesItsSourcesStopsRemovingASourceFolderThatBecameHome() async throws {
        try makeSource()
        try await assertRemovalStopsWhenTheHeldFolderBecomesHome(
            .pack([.local(source)], named: "packed", into: .local(fixture.right), options: ArchivePackOptions(moveSources: true)))
    }

    func testACrossVolumeMoveStopsRemovingASourceFolderThatBecameHome() async throws {
        try makeSource()
        let crossVolume = PaneFileOperations(local: LocalFileOperations(capabilities: OtherVolume(prefix: fixture.right.path)),
                                             remote: RemotePaneLocationProvider(profiles: []))
        try await assertRemovalStopsWhenTheHeldFolderBecomesHome(.move([.local(source)], to: .local(fixture.right)), with: crossVolume)
    }

    func testADeleteStopsRemovingAFolderThatBecameHome() async throws {
        try makeSource()
        try await assertRemovalStopsWhenTheHeldFolderBecomesHome(.delete([.local(source)]))
    }

    /// The same swap one level down: the folder that moves is a subfolder of the source.
    func testAMoveIntoAnArchiveStopsRemovingASubfolderThatBecameHome() async throws {
        let outer = fixture.root.appendingPathComponent("outer", isDirectory: true)
        try FileManager.default.createDirectory(at: outer, withIntermediateDirectories: false)
        try makeSource()
        try FileManager.default.moveItem(at: source, to: outer.appendingPathComponent("source"))
        let inner = outer.appendingPathComponent("source", isDirectory: true)
        let archive = try emptyArchive()
        let relocation = RelocationDuringRemoval(source: inner, onto: home, movingAside: homeAside)
        try relocation.start()

        let report = await PaneFileOperations(remote: RemotePaneLocationProvider(profiles: []))
            .perform(PaneOperation.move([.local(outer)], to: .archive(archiveURL: archive, innerPath: "")).protecting(protected))

        let left = try XCTUnwrap(relocation.wait(), "the subfolder was not relocated while it was being removed")
        XCTAssertGreaterThanOrEqual(try FileManager.default.contentsOfDirectory(atPath: home.path).count, left - 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: inner.path), "the folder created at the subfolder's old path was removed")
        guard case .failed = report.items.last?.outcome else { return XCTFail("the operation did not fail: \(report.items)") }
    }

    func testAnUndisturbedProtectedRemovalStillRemovesTheWholeTree() async throws {
        let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: []))
        for kind in ["archive", "delete"] {
            let tree = fixture.root.appendingPathComponent("tree-\(kind)", isDirectory: true)
            try FileManager.default.createDirectory(at: tree.appendingPathComponent("sub/deeper"), withIntermediateDirectories: true)
            try Data("a".utf8).write(to: tree.appendingPathComponent("a.txt"))
            try Data("b".utf8).write(to: tree.appendingPathComponent("sub/deeper/b.txt"))
            // An archive leaves symbolic links out, and a move then keeps its source.
            if kind == "delete" {
                try FileManager.default.createSymbolicLink(atPath: tree.appendingPathComponent("link").path, withDestinationPath: "a.txt")
            }
            let operation: PaneOperation = kind == "delete" ? .delete([.local(tree)])
                : .move([.local(tree)], to: .archive(archiveURL: try emptyArchive(), innerPath: ""))
            let report = await operations.perform(operation.protecting(protected))
            XCTAssertEqual(report.items.map(\.outcome), [.completed], "\(kind): \(report.items)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: tree.path), kind)
        }
        // A protected delete does not follow a symbolic link out of the tree.
        let outside = fixture.root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
        try Data("stays".utf8).write(to: outside.appendingPathComponent("kept.txt"))
        let tree = fixture.root.appendingPathComponent("with-link", isDirectory: true)
        try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(atPath: tree.appendingPathComponent("out").path, withDestinationPath: outside.path)
        let report = await operations.perform(PaneOperation.delete([.local(tree)]).protecting(protected))
        XCTAssertEqual(report.items.map(\.outcome), [.completed], "\(report.items)")
        XCTAssertEqual(try String(contentsOf: outside.appendingPathComponent("kept.txt"), encoding: .utf8), "stays")
    }

    /// Every entry is preceded by a check of where its folder is now. That check used to read
    /// the protected locations (the entries of `/`, the volumes, the folders above Home) again
    /// for each entry, which made a guarded removal six times slower than a plain one. They are
    /// read once per location the folder is found at.
    func testAGuardedRemovalReadsTheProtectedLocationsOncePerFolderAndNotPerEntry() throws {
        let tree = fixture.root.appendingPathComponent("many", isDirectory: true)
        try FileManager.default.createDirectory(at: tree.appendingPathComponent("sub"), withIntermediateDirectories: true)
        for index in 0..<400 {
            try Data().write(to: tree.appendingPathComponent("f\(index)"))
            try Data().write(to: tree.appendingPathComponent("sub/g\(index)"))
        }
        let protection = HeldFolderProtection(protected)

        try LocalFileOperations().removeItem(tree, protecting: protection)

        XCTAssertFalse(FileManager.default.fileExists(atPath: tree.path))
        XCTAssertEqual(protection.fullLookups, 2, "one lookup for each of the two folders, not one for each of the 801 entries")
    }

    // MARK: Hard links

    /// The reviewed case: two names of one file, selected separately and packed into one archive
    /// that removes its sources. Removing the first name changes the file's change time, and the
    /// second name, recorded before, was taken for a file that changed.
    func testPackThatMovesItsSourcesRemovesTwoSeparatelySelectedHardLinks() async throws {
        let folder = fixture.left.appendingPathComponent("links", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let first = folder.appendingPathComponent("x"), second = folder.appendingPathComponent("y")
        try Data("HARDLINK".utf8).write(to: first)
        XCTAssertEqual(link(first.path, second.path), 0)

        let report = await PaneFileOperations(remote: RemotePaneLocationProvider(profiles: []))
            .perform(.pack([.local(first), .local(second)], named: "links", into: .local(fixture.right),
                           options: ArchivePackOptions(moveSources: true)))

        XCTAssertTrue(report.succeeded, "\(report.items)")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
        let archived = Set(try ZipArchive(url: fixture.right.appendingPathComponent("links.zip")).entries.map(\.path))
        XCTAssertEqual(archived, ["x", "y"])
    }

    /// Sharing what the operation's own unlinks did must not hide a change made by someone else.
    func testPackThatMovesItsSourcesKeepsAHardLinkChangedAfterItWasArchived() async throws {
        let folder = fixture.left.appendingPathComponent("links", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let first = folder.appendingPathComponent("x"), second = folder.appendingPathComponent("y")
        try Data("HARDLINK".utf8).write(to: first)
        XCTAssertEqual(link(first.path, second.path), 0)
        let changed = Once()

        let report = await PaneFileOperations(remote: RemotePaneLocationProvider(profiles: []))
            .perform(.pack([.local(first), .local(second)], named: "links", into: .local(fixture.right),
                           options: ArchivePackOptions(moveSources: true)),
                     progress: { _ in
                         changed.run {
                             guard let handle = try? FileHandle(forWritingTo: second) else { return }
                             try? handle.write(contentsOf: Data("NEWER111".utf8))
                             try? handle.close()
                         }
                     })

        XCTAssertTrue(changed.used, "the archive writer reported no progress")
        XCTAssertFalse(report.succeeded, "\(report.items)")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["x", "y"],
                       "a file changed after it was recorded was removed")
        XCTAssertEqual(try String(contentsOf: second, encoding: .utf8), "NEWER111")
    }
}

/// Watches a folder and, once an entry has been taken out of it, moves `home` aside, moves the
/// folder to `home`'s path, and creates an empty folder at the folder's old path.
private final class RelocationDuringRemoval: @unchecked Sendable {
    private let source: URL, home: URL, aside: URL
    private let done = DispatchSemaphore(value: 0)
    private var entriesLeft: Int?

    init(source: URL, onto home: URL, movingAside aside: URL) {
        self.source = source
        self.home = home
        self.aside = aside
    }

    func start() throws {
        let watch = open(source.path, O_RDONLY | O_DIRECTORY)
        guard watch >= 0 else { throw CocoaError(.fileReadUnknown) }
        var original = stat()
        guard fstat(watch, &original) == 0 else { throw CocoaError(.fileReadUnknown) }
        let stamp = original.st_mtimespec
        let source = source.path, home = home.path, aside = aside.path
        Thread.detachNewThread { [self] in
            defer { close(watch); done.signal() }
            let deadline = Date().addingTimeInterval(60)
            while Date() < deadline {
                var current = stat()
                guard fstat(watch, &current) == 0 else { return }
                if current.st_mtimespec.tv_sec != stamp.tv_sec || current.st_mtimespec.tv_nsec != stamp.tv_nsec {
                    guard rename(home, aside) == 0, rename(source, home) == 0, mkdir(source, 0o700) == 0 else { return }
                    entriesLeft = (try? FileManager.default.contentsOfDirectory(atPath: home))?.count
                    return
                }
                usleep(20)
            }
        }
    }

    /// How many entries the folder held right after it was moved; nil when it was never moved.
    func wait() -> Int? {
        done.wait()
        return entriesLeft
    }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var ran = false
    var used: Bool { lock.lock(); defer { lock.unlock() }; return ran }
    func run(_ body: () -> Void) {
        lock.lock()
        let first = !ran
        ran = true
        lock.unlock()
        if first { body() }
    }
}

/// Reports everything under `prefix` as another volume, so a move there copies and removes.
private struct OtherVolume: FileSystemCapabilities {
    let prefix: String
    func volumeIdentifier(for url: URL) throws -> UInt64 { url.path.hasPrefix(prefix) ? 2 : 1 }
    func cloneFile(from source: URL, to destination: URL) throws -> Bool { false }
}
