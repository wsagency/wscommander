import Darwin
import Foundation
import XCTest
import WscommanderCore

/// A move removes from the source only what was verifiably transferred, unchanged;
/// everything else stays and is reported.
final class TransferSafetyTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("transfer-safety-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root, let enumerator = FileManager.default.enumerator(atPath: root.path) {
            for case let relative as String in enumerator {
                _ = chmod(root.appendingPathComponent(relative).path, 0o700)
            }
        }
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Cross-volume moves remove only the copy manifest

    func testCrossVolumeMergeMoveKeepsFileAddedToCopiedSubfolderDuringCopy() async throws {
        try await assertMoveKeepsLateFileInCopiedSubfolder(merging: true)
    }

    func testCrossVolumeMoveKeepsFileAddedToCopiedSubfolderDuringCopy() async throws {
        try await assertMoveKeepsLateFileInCopiedSubfolder(merging: false)
    }

    func testCrossVolumeMergeMoveKeepsFileUpdatedAfterItWasCopied() async throws {
        try await assertMoveKeepsFileUpdatedAfterCopy(merging: true)
    }

    func testCrossVolumeMoveKeepsFileUpdatedAfterItWasCopied() async throws {
        try await assertMoveKeepsFileUpdatedAfterCopy(merging: false)
    }

    func testCrossVolumeMoveStillRemovesAnUnchangedTree() async throws {
        let source = try makeTree("volume-a/docs", ["a.txt": "a", "sub/b.txt": "b", "sub/deeper/c.txt": "c"])
        try FileManager.default.createSymbolicLink(atPath: source.appendingPathComponent("link").path, withDestinationPath: "a.txt")
        let destinationDirectory = try makeDirectory("volume-b")

        let report = await crossVolume().perform(.move(sources: [source], destinationDirectory: destinationDirectory),
                                                 resolveConflict: { _ in .cancelRemaining }, progress: { _ in })

        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertFalse(exists(source))
        XCTAssertEqual(try read(destinationDirectory, "docs/sub/deeper/c.txt"), "c")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: destinationDirectory.appendingPathComponent("docs/link").path), "a.txt")
    }

    private func assertMoveKeepsLateFileInCopiedSubfolder(merging: Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let source = try makeDirectory("volume-a/docs")
        let subfolder = try makeDirectory("volume-a/docs/sub")
        try Data(repeating: 7, count: 8 * 1024 * 1024).write(to: subfolder.appendingPathComponent("payload"))
        let destinationDirectory = try makeDirectory("volume-b")
        if merging { _ = try makeDirectory("volume-b/docs") }
        let late = subfolder.appendingPathComponent("late")
        let once = Once()

        let report = await crossVolume().perform(
            .move(sources: [source], destinationDirectory: destinationDirectory),
            resolveConflict: { _ in .cancelRemaining },
            progress: { event in
                // The subfolder was listed before its payload started copying.
                if event.bytesCopied > 0 { once.run { try? Data("new uncopied download".utf8).write(to: late) } }
            }
        )

        XCTAssertTrue(once.used, file: file, line: line)
        XCTAssertEqual(try String(contentsOf: late, encoding: .utf8), "new uncopied download",
                       "A file that appeared after the listing was never copied and must stay", file: file, line: line)
        XCTAssertFalse(exists(subfolder.appendingPathComponent("payload")), "The copied payload is removed", file: file, line: line)
        XCTAssertTrue(exists(destinationDirectory.appendingPathComponent("docs/sub/payload")), file: file, line: line)
        assertPartial(report, file: file, line: line)
    }

    private func assertMoveKeepsFileUpdatedAfterCopy(merging: Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let source = try makeTree("volume-a/docs", ["a.txt": "old"])
        // Root files are copied before subfolders, so a.txt is done while the payload copies.
        let subfolder = try makeDirectory("volume-a/docs/sub")
        try Data(repeating: 7, count: 8 * 1024 * 1024).write(to: subfolder.appendingPathComponent("payload"))
        let destinationDirectory = try makeDirectory("volume-b")
        if merging { _ = try makeDirectory("volume-b/docs") }
        let updated = source.appendingPathComponent("a.txt")
        let once = Once()

        let report = await crossVolume().perform(
            .move(sources: [source], destinationDirectory: destinationDirectory),
            resolveConflict: { _ in .cancelRemaining },
            progress: { event in
                guard event.bytesCopied > 0, FileManager.default.fileExists(atPath: destinationDirectory.appendingPathComponent("docs/a.txt").path) else { return }
                once.run {
                    // Same size, same inode: only the content version tells the change apart.
                    guard let handle = try? FileHandle(forWritingTo: updated) else { return }
                    try? handle.write(contentsOf: Data("new".utf8))
                    try? handle.close()
                }
            }
        )

        XCTAssertTrue(once.used, file: file, line: line)
        XCTAssertEqual(try String(contentsOf: updated, encoding: .utf8), "new",
                       "An in-place update after the copy was never transferred and must stay", file: file, line: line)
        XCTAssertEqual(try read(destinationDirectory, "docs/a.txt"), "old", file: file, line: line)
        XCTAssertFalse(exists(subfolder), "Unchanged copied entries are removed", file: file, line: line)
        assertPartial(report, file: file, line: line)
    }

    // MARK: - Hard links

    func testCrossVolumeMoveRemovesTwoHardLinkedNames() async throws {
        try await assertMoveRemovesHardLinkedNames(["a", "b"], merging: false)
    }

    func testCrossVolumeMergeMoveRemovesTwoHardLinkedNames() async throws {
        try await assertMoveRemovesHardLinkedNames(["a", "b"], merging: true)
    }

    func testCrossVolumeMoveRemovesThreeHardLinkedNames() async throws {
        try await assertMoveRemovesHardLinkedNames(["a", "b", "sub/c"], merging: false)
    }

    func testCrossVolumeMergeMoveRemovesThreeHardLinkedNames() async throws {
        try await assertMoveRemovesHardLinkedNames(["a", "b", "sub/c"], merging: true)
    }

    func testCrossVolumeMoveKeepsHardLinkedFileModifiedDuringTheMove() async throws {
        try await assertMoveKeepsChangedHardLinkedFile(merging: false) { outside in
            // Same size, same inode: only the content version tells the change apart.
            guard let handle = try? FileHandle(forWritingTo: outside) else { return }
            try? handle.write(contentsOf: Data("SHARED".utf8))
            try? handle.close()
        }
    }

    func testCrossVolumeMergeMoveKeepsHardLinkedFileModifiedDuringTheMove() async throws {
        try await assertMoveKeepsChangedHardLinkedFile(merging: true) { outside in
            guard let handle = try? FileHandle(forWritingTo: outside) else { return }
            try? handle.write(contentsOf: Data("SHARED".utf8))
            try? handle.close()
        }
    }

    func testCrossVolumeMoveKeepsHardLinkedFileWhoseAttributesChangedDuringTheMove() async throws {
        try await assertMoveKeepsChangedHardLinkedFile(merging: false) { outside in
            // Only the change time records an extended-attribute update.
            _ = outside.withUnsafeFileSystemRepresentation { path in
                setxattr(path!, "com.example.wscommander-test", "tag", 3, 0, 0)
            }
        }
    }

    private func assertMoveRemovesHardLinkedNames(_ names: [String], merging: Bool,
                                                  file: StaticString = #filePath, line: UInt = #line) async throws {
        let source = try makeTree("volume-a/docs", [names[0]: "shared", "other.txt": "o"])
        for name in names.dropFirst() {
            let link = source.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.linkItem(at: source.appendingPathComponent(names[0]), to: link)
        }
        let destinationDirectory = try makeDirectory("volume-b")
        if merging { _ = try makeDirectory("volume-b/docs") }

        let report = await crossVolume().perform(.move(sources: [source], destinationDirectory: destinationDirectory),
                                                 resolveConflict: { _ in .cancelRemaining }, progress: { _ in })

        XCTAssertEqual(report.items.map(\.outcome), [.completed], file: file, line: line)
        XCTAssertFalse(exists(source), "Every hard-linked name of an unchanged file is removed", file: file, line: line)
        for name in names {
            XCTAssertEqual(try read(destinationDirectory, "docs/\(name)"), "shared", file: file, line: line)
        }
    }

    private func assertMoveKeepsChangedHardLinkedFile(merging: Bool, file: StaticString = #filePath, line: UInt = #line,
                                                      change: @escaping @Sendable (URL) -> Void) async throws {
        _ = try makeDirectory("volume-a/docs")
        let subfolder = try makeDirectory("volume-a/docs/sub")
        let first = subfolder.appendingPathComponent("a")
        try Data("shared".utf8).write(to: first)
        try FileManager.default.linkItem(at: first, to: subfolder.appendingPathComponent("b"))
        // A third name outside the moved folder keeps the inode reachable for the change.
        let outside = root.appendingPathComponent("volume-a/outside")
        try FileManager.default.linkItem(at: first, to: outside)
        try Data(repeating: 7, count: 8 * 1024 * 1024).write(to: subfolder.appendingPathComponent("payload"))
        let source = root.appendingPathComponent("volume-a/docs")
        let destinationDirectory = try makeDirectory("volume-b")
        if merging { _ = try makeDirectory("volume-b/docs") }
        let copiedFirst = destinationDirectory.appendingPathComponent("docs/sub/a").path
        let copiedSecond = destinationDirectory.appendingPathComponent("docs/sub/b").path
        let once = Once()

        let report = await crossVolume().perform(
            .move(sources: [source], destinationDirectory: destinationDirectory),
            resolveConflict: { _ in .cancelRemaining },
            progress: { event in
                guard event.bytesCopied > 0, FileManager.default.fileExists(atPath: copiedFirst),
                      FileManager.default.fileExists(atPath: copiedSecond) else { return }
                once.run { change(outside) }
            }
        )

        XCTAssertTrue(once.used, file: file, line: line)
        XCTAssertTrue(exists(first), "A hard-linked file changed after it was copied stays", file: file, line: line)
        XCTAssertTrue(exists(subfolder.appendingPathComponent("b")), "Its other name stays too", file: file, line: line)
        XCTAssertFalse(exists(subfolder.appendingPathComponent("payload")), "Unchanged copied entries are removed", file: file, line: line)
        assertPartial(report, file: file, line: line)
    }

    // MARK: - Rename overwrite

    func testRenameOverwriteRefusesDirectorySubstitutedWhileSheetOpen() async throws {
        let source = try makeTree("source/a", "incoming")
        let target = try makeTree("destination/a", "old")

        let report = await LocalFileOperations().perform(.rename(source: source, destination: target), resolveConflict: { _ in
            try? FileManager.default.removeItem(at: target)
            try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            try? Data("unapproved data".utf8).write(to: target.appendingPathComponent("private"))
            return .replace
        }, progress: { _ in })

        XCTAssertEqual(try read(target, "private"), "unapproved data")
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "incoming", "The renamed source is restored")
        guard case .failed = report.items.first?.outcome else {
            return XCTFail("Expected a failed rename, got \(report.items.map(\.outcome))")
        }
    }

    func testRenameOverwriteNeverReplacesADirectory() async throws {
        let source = try makeTree("folder/a", "incoming")
        let target = try makeTree("folder/b/inner.txt", "kept").deletingLastPathComponent()

        let report = await LocalFileOperations().perform(.rename(source: source, destination: target),
                                                         resolveConflict: { _ in .replace }, progress: { _ in })

        guard case .failed = report.items.first?.outcome else {
            return XCTFail("Expected a refused rename, got \(report.items.map(\.outcome))")
        }
        XCTAssertEqual(try read(target, "inner.txt"), "kept")
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "incoming")
    }

    // MARK: - Pane adapter outcomes

    func testPaneMoveKeepsSourceWhenAFileCannotBeRead() async throws {
        let source = try makeTree("volume-a/source", ["normal.txt": "irreplaceable", "secret.txt": "lost contents"])
        let locked = source.appendingPathComponent("secret.txt")
        XCTAssertEqual(chmod(locked.path, 0), 0)
        let destinationDirectory = try makeDirectory("volume-b")

        let report = await paneOperations(crossVolume()).perform(
            PaneOperation.move([.local(source)], to: .local(destinationDirectory)).withSettings(OperationSettings(cloneEnabled: false))
        )

        XCTAssertNotEqual(report.items.map(\.outcome), [.completed], "A partial transfer must not be reported complete")
        XCTAssertFalse(report.succeeded)
        XCTAssertEqual(chmod(locked.path, 0o600), 0)
        XCTAssertEqual(try String(contentsOf: locked, encoding: .utf8), "lost contents")
        XCTAssertEqual(try read(source, "normal.txt"), "irreplaceable")
    }

    func testPaneCopyReportsAnUnreadableFileInsteadOfCompleting() async throws {
        let source = try makeTree("volume-a/source", ["normal.txt": "copied", "secret.txt": "unreadable"])
        XCTAssertEqual(chmod(source.appendingPathComponent("secret.txt").path, 0), 0)
        let destinationDirectory = try makeDirectory("volume-b")

        let report = await paneOperations(crossVolume()).perform(
            PaneOperation.copy([.local(source)], to: .local(destinationDirectory)).withSettings(OperationSettings(cloneEnabled: false))
        )

        guard case .failed = report.items.first?.outcome else {
            return XCTFail("Expected a failed copy, got \(report.items.map(\.outcome))")
        }
    }

    func testPaneMoveFromArchiveKeepsTheArchiveEntryWhenAMergeConflictWasSkipped() async throws {
        let archived = try makeTree("archive-source/docs", ["a.txt": "archived a", "b.txt": "archived b"])
        let archiveURL = root.appendingPathComponent("docs.zip")
        _ = try ZipArchiveWriter.create(from: [archived], at: archiveURL)
        let destinationDirectory = try makeDirectory("destination")
        _ = try makeTree("destination/docs/a.txt", "local a")

        let report = await paneOperations(LocalFileOperations()).perform(
            .move([.archive(archiveURL: archiveURL, path: "docs")], to: .local(destinationDirectory)),
            resolveConflict: { _ in .skip }
        )

        XCTAssertFalse(report.wasCancelled)
        XCTAssertEqual(try read(destinationDirectory, "docs/a.txt"), "local a")
        XCTAssertEqual(try read(destinationDirectory, "docs/b.txt"), "archived b")
        let listing = try await ArchivePaneLocationProvider().list(.archive(archiveURL: archiveURL, innerPath: "docs"))
        XCTAssertTrue(listing.entries.contains { $0.name == "a.txt" }, "The skipped entry was never transferred and must stay in the archive")
    }

    func testPaneKeepBothReservesNamesOfOtherSelectedItems() async throws {
        let first = try makeTree("source/a.txt", "first")
        let second = try makeTree("source/a (2).txt", "second")
        let destination = try makeDirectory("destination")
        _ = try makeTree("destination/a.txt", "original")

        let report = await paneOperations(LocalFileOperations()).perform(
            .copy([.local(first), .local(second)], to: .local(destination)), resolveConflict: { _ in .keepBothAll }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.completed, .completed])
        XCTAssertEqual(try read(destination, "a.txt"), "original")
        XCTAssertEqual(try read(destination, "a (2).txt"), "second")
        XCTAssertEqual(try read(destination, "a (3).txt"), "first")
    }

    // MARK: - Copy clones the held source

    func testMergeOverwriteClonesTheHeldSourceAfterTheRootWasReplaced() async throws {
        let source = try makeTree("source/docs", ["a": "selected original"])
        let destination = try makeTree("destination/docs", ["a": "old destination"])
        let saved = root.appendingPathComponent("saved")

        let report = await LocalFileOperations().perform(
            .copy(sources: [source], destinationDirectory: destination.deletingLastPathComponent()),
            resolveConflict: { _ in
                try? FileManager.default.moveItem(at: source, to: saved)
                try? FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
                try? Data("unrelated replacement".utf8).write(to: source.appendingPathComponent("a"))
                return .replace
            },
            progress: { _ in }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(try read(destination, "a"), "selected original")
    }

    func testTopLevelCopyOverwriteRefusesASourceFileReplacedWhileSheetOpen() async throws {
        let source = try makeTree("source/a", "selected original")
        let destination = try makeTree("destination/a", "old destination")

        let report = await LocalFileOperations().perform(
            .copy(sources: [source], destinationDirectory: destination.deletingLastPathComponent()),
            resolveConflict: { _ in
                try? FileManager.default.removeItem(at: source)
                try? Data("unrelated replacement".utf8).write(to: source)
                return .replace
            },
            progress: { _ in }
        )

        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "old destination")
        guard case .failed = report.items.first?.outcome else {
            return XCTFail("Expected a failed copy, got \(report.items.map(\.outcome))")
        }
    }

    func testTopLevelDirectoryCloneRefusesARootReplacedWhileSheetOpen() async throws {
        let source = try makeTree("source/docs", ["a": "selected original"])
        let destinationDirectory = try makeDirectory("destination")
        _ = try makeTree("destination/docs", "a file with the folder's name")
        let saved = root.appendingPathComponent("saved")

        let report = await LocalFileOperations().perform(
            .copy(sources: [source], destinationDirectory: destinationDirectory),
            resolveConflict: { _ in
                try? FileManager.default.moveItem(at: source, to: saved)
                _ = try? self.makeTree("source/docs", ["a": "unrelated replacement"])
                return .keepBoth
            },
            progress: { _ in }
        )

        XCTAssertFalse(exists(destinationDirectory.appendingPathComponent("docs (2)/a")),
                       "The replacement folder must not be cloned in place of the selected one")
        guard case .failed = report.items.first?.outcome else {
            return XCTFail("Expected a failed copy, got \(report.items.map(\.outcome))")
        }
    }

    // MARK: - Catalog

    func testFileOperationErrorKeysUseCompilerFormatSpecifiers() throws {
        let catalogURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Sources/WscommanderApp/Localizable.xcstrings").standardizedFileURL
        let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: catalogURL)) as! [String: Any]
        let keys = Set((catalog["strings"] as! [String: Any]).keys)
        // `String(localized: "… \(path)")` looks up the `%@` form, never `%1$@`.
        for key in [
            "The destination changed while the conflict decision was pending, so it was not replaced: %@",
            "The source changed during the transfer, so it was kept: %@",
            "Some items were left in the source because they changed during the move: %@"
        ] {
            XCTAssertTrue(keys.contains(key), "Missing catalog key: \(key)")
        }
    }

    // MARK: - Helpers

    private func crossVolume() -> LocalFileOperations {
        LocalFileOperations(capabilities: SourceVolume(prefix: root.appendingPathComponent("volume-a").path))
    }

    private func paneOperations(_ local: LocalFileOperations) -> PaneFileOperations {
        PaneFileOperations(local: local, remote: RemotePaneLocationProvider(profiles: []))
    }

    private func assertPartial(_ report: FileOperationReport, file: StaticString, line: UInt) {
        guard case .partialOutput = report.items.first?.outcome else {
            return XCTFail("Expected a partial move, got \(report.items.map(\.outcome))", file: file, line: line)
        }
    }

    private func makeDirectory(_ path: String) throws -> URL {
        let url = root.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    private func makeTree(_ path: String, _ files: [String: String]) throws -> URL {
        let directory = try makeDirectory(path)
        for (relative, contents) in files { _ = try makeTree("\(path)/\(relative)", contents) }
        return directory
    }

    private func makeTree(_ path: String, _ contents: String) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
        return url
    }

    private func read(_ directory: URL, _ relative: String) throws -> String {
        try String(contentsOf: directory.appendingPathComponent(relative), encoding: .utf8)
    }

    private func exists(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }
}

/// Paths under `prefix` are on one volume and everything else on another; no cloning.
private struct SourceVolume: FileSystemCapabilities {
    let prefix: String
    func volumeIdentifier(for url: URL) throws -> UInt64 { url.path.hasPrefix(prefix) ? 1 : 2 }
    func cloneFile(from source: URL, to destination: URL) throws -> Bool { false }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    var used: Bool { lock.lock(); defer { lock.unlock() }; return done }
    func run(_ body: () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard !done else { return }
        done = true
        body()
    }
}
