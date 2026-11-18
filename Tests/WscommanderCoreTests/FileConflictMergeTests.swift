import Darwin
import Foundation
import XCTest
import WscommanderCore

final class FileConflictMergeTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("conflict-merge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Merge

    func testCopyDirectoryOntoExistingDirectoryMergesAndPreservesDestinationOnlyFiles() async throws {
        let source = try makeTree("source/album", ["a.txt": "new a", "nested/b.txt": "new b"])
        let destination = try makeTree("destination/album", ["only.txt": "keep me", "nested/only.txt": "keep nested"])
        let recorder = ConflictRecorder()

        let report = await LocalFileOperations(capabilities: SameVolumeNoClone()).perform(
            .copy(sources: [source], destinationDirectory: destination.deletingLastPathComponent()),
            resolveConflict: { recorder.answer($0, .cancelRemaining) },
            progress: { _ in }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertTrue(recorder.conflicts.isEmpty, "Directories and absent files must not ask")
        XCTAssertEqual(try read(destination, "only.txt"), "keep me")
        XCTAssertEqual(try read(destination, "nested/only.txt"), "keep nested")
        XCTAssertEqual(try read(destination, "a.txt"), "new a")
        XCTAssertEqual(try read(destination, "nested/b.txt"), "new b")
        XCTAssertEqual(try read(source, "a.txt"), "new a")
    }

    func testMergeAsksPerFileWithSizeAndDateAndOverwriteReplacesOnlyThatFile() async throws {
        let source = try makeTree("source/docs", ["clash.txt": "new longer content", "nested/deep.txt": "new deep"])
        let destination = try makeTree("destination/docs", ["clash.txt": "old", "nested/deep.txt": "old deep", "keep.txt": "keep"])
        let sourceDate = Date(timeIntervalSince1970: 1_800_000_000)
        try setDate(sourceDate, source, "clash.txt")
        let recorder = ConflictRecorder()

        let report = await LocalFileOperations(capabilities: SameVolumeNoClone()).perform(
            .copy(sources: [source], destinationDirectory: destination.deletingLastPathComponent()),
            resolveConflict: { conflict in
                recorder.answer(conflict, conflict.destination.lastPathComponent == "clash.txt" ? .replace : .skip)
            },
            progress: { _ in }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(recorder.names, ["clash.txt", "deep.txt"])
        let clash = try XCTUnwrap(recorder.conflicts.first)
        XCTAssertEqual(clash.sourceInfo?.size, Int64("new longer content".utf8.count))
        XCTAssertEqual(clash.destinationInfo?.size, 3)
        XCTAssertEqual(clash.sourceInfo?.modificationDate, sourceDate)
        XCTAssertEqual(clash.sourceInfo?.isDirectory, false)
        XCTAssertFalse(clash.isTypeMismatch)
        XCTAssertEqual(try read(destination, "clash.txt"), "new longer content")
        XCTAssertEqual(try read(destination, "nested/deep.txt"), "old deep")
        XCTAssertEqual(try read(destination, "keep.txt"), "keep")
        XCTAssertEqual(try stagingLeftovers(in: destination), [])
    }

    func testSkipKeepsDestinationAndReportsSkippedWhenNothingTransferred() async throws {
        let source = try makeTree("source/docs", ["a.txt": "new"])
        let destination = try makeTree("destination/docs", ["a.txt": "old"])

        let report = await LocalFileOperations(capabilities: SameVolumeNoClone()).perform(
            .copy(sources: [source], destinationDirectory: destination.deletingLastPathComponent()),
            resolveConflict: { _ in .skip },
            progress: { _ in }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.skipped])
        XCTAssertEqual(try read(destination, "a.txt"), "old")
    }

    func testOverwriteAllAppliesToRemainingConflictsInTheOperationOnly() async throws {
        let first = try makeTree("source/one", ["a.txt": "new a", "b.txt": "new b"])
        let second = try makeTree("source/two.txt", contents: "new two")
        let destinationDirectory = root.appendingPathComponent("destination", isDirectory: true)
        _ = try makeTree("destination/one", ["a.txt": "old a", "b.txt": "old b"])
        _ = try makeTree("destination/two.txt", contents: "old two")
        let recorder = ConflictRecorder()

        let report = await LocalFileOperations(capabilities: SameVolumeNoClone()).perform(
            .copy(sources: [first, second], destinationDirectory: destinationDirectory),
            resolveConflict: { recorder.answer($0, .replaceAll) },
            progress: { _ in }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.completed, .completed])
        XCTAssertEqual(recorder.names, ["a.txt"])
        XCTAssertEqual(try read(destinationDirectory, "one/a.txt"), "new a")
        XCTAssertEqual(try read(destinationDirectory, "one/b.txt"), "new b")
        XCTAssertEqual(try read(destinationDirectory, "two.txt"), "new two")

        // A later operation asks again.
        try Data("newer two".utf8).write(to: second)
        let followUp = ConflictRecorder()
        _ = await LocalFileOperations(capabilities: SameVolumeNoClone()).perform(
            .copy(sources: [second], destinationDirectory: destinationDirectory),
            resolveConflict: { followUp.answer($0, .skip) },
            progress: { _ in }
        )
        XCTAssertEqual(followUp.names, ["two.txt"])
        XCTAssertEqual(try read(destinationDirectory, "two.txt"), "new two")
    }

    func testSkipAllAppliesToRemainingConflicts() async throws {
        let source = try makeTree("source/docs", ["a.txt": "new a", "b.txt": "new b", "c.txt": "new c", "fresh.txt": "fresh"])
        let destination = try makeTree("destination/docs", ["a.txt": "old a", "b.txt": "old b", "c.txt": "old c"])
        let recorder = ConflictRecorder()

        let report = await LocalFileOperations(capabilities: SameVolumeNoClone()).perform(
            .copy(sources: [source], destinationDirectory: destination.deletingLastPathComponent()),
            resolveConflict: { recorder.answer($0, .skipAll) },
            progress: { _ in }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(recorder.names, ["a.txt"])
        XCTAssertEqual(try read(destination, "a.txt"), "old a")
        XCTAssertEqual(try read(destination, "b.txt"), "old b")
        XCTAssertEqual(try read(destination, "c.txt"), "old c")
        XCTAssertEqual(try read(destination, "fresh.txt"), "fresh")
    }

    func testOverwriteAllOlderReplacesOnlyDestinationsOlderThanTheSource() async throws {
        let source = try makeTree("source/docs", ["older-dest.txt": "src 1", "newer-dest.txt": "src 2", "same.txt": "src 3"])
        let destination = try makeTree("destination/docs", ["older-dest.txt": "dst 1", "newer-dest.txt": "dst 2", "same.txt": "dst 3"])
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        try setDate(base, source, "older-dest.txt")
        try setDate(base.addingTimeInterval(-60), destination, "older-dest.txt")
        try setDate(base, source, "newer-dest.txt")
        try setDate(base.addingTimeInterval(60), destination, "newer-dest.txt")
        try setDate(base, source, "same.txt")
        try setDate(base, destination, "same.txt")
        let recorder = ConflictRecorder()

        let report = await LocalFileOperations(capabilities: SameVolumeNoClone()).perform(
            .copy(sources: [source], destinationDirectory: destination.deletingLastPathComponent()),
            resolveConflict: { recorder.answer($0, .replaceAllOlder) },
            progress: { _ in }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(recorder.conflicts.count, 1)
        XCTAssertEqual(try read(destination, "older-dest.txt"), "src 1")
        XCTAssertEqual(try read(destination, "newer-dest.txt"), "dst 2")
        XCTAssertEqual(try read(destination, "same.txt"), "dst 3")
    }

    func testKeepBothUsesTheNextFreeNameForFilesInsideMergesAndAtTopLevel() async throws {
        let source = try makeTree("source/docs", ["report.txt": "incoming"])
        let destination = try makeTree("destination/docs", ["report.txt": "original", "report (2).txt": "taken"])
        let topLevel = try makeTree("source/notes.md", contents: "incoming notes")
        _ = try makeTree("destination/notes.md", contents: "original notes")

        let report = await LocalFileOperations(capabilities: SameVolumeNoClone()).perform(
            .copy(sources: [source, topLevel], destinationDirectory: destination.deletingLastPathComponent()),
            resolveConflict: { _ in .keepBoth },
            progress: { _ in }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.completed, .completed])
        XCTAssertEqual(try read(destination, "report.txt"), "original")
        XCTAssertEqual(try read(destination, "report (2).txt"), "taken")
        XCTAssertEqual(try read(destination, "report (3).txt"), "incoming")
        let destinationDirectory = destination.deletingLastPathComponent()
        XCTAssertEqual(try read(destinationDirectory, "notes.md"), "original notes")
        XCTAssertEqual(try read(destinationDirectory, "notes (2).md"), "incoming notes")
        XCTAssertEqual(report.items[1].destination?.lastPathComponent, "notes (2).md")
    }

    func testKeepBothNaming() {
        XCTAssertEqual(ConflictNaming.keepBothName(for: "report.txt", isDirectory: false) { _ in false }, "report (2).txt")
        XCTAssertEqual(ConflictNaming.keepBothName(for: "archive.tar.gz", isDirectory: false) { _ in false }, "archive.tar (2).gz")
        XCTAssertEqual(ConflictNaming.keepBothName(for: "Makefile", isDirectory: false) { _ in false }, "Makefile (2)")
        XCTAssertEqual(ConflictNaming.keepBothName(for: ".zshrc", isDirectory: false) { _ in false }, ".zshrc (2)")
        XCTAssertEqual(ConflictNaming.keepBothName(for: "photos.2024", isDirectory: true) { _ in false }, "photos.2024 (2)")
        XCTAssertEqual(ConflictNaming.keepBothName(for: "a.txt", isDirectory: false) { $0 == "a (2).txt" }, "a (3).txt")
    }

    func testTypeClashIsReportedAndNeverReplacesTheOtherKind() async throws {
        let source = try makeTree("source/project", ["build": "a file named build"])
        let destination = try makeTree("destination/project", ["build/output.bin": "keep this directory"])
        let recorder = ConflictRecorder()

        let report = await LocalFileOperations(capabilities: SameVolumeNoClone()).perform(
            .copy(sources: [source], destinationDirectory: destination.deletingLastPathComponent()),
            resolveConflict: { recorder.answer($0, .replace) },
            progress: { _ in }
        )

        let conflict = try XCTUnwrap(recorder.conflicts.first)
        XCTAssertTrue(conflict.isTypeMismatch)
        XCTAssertEqual(conflict.sourceInfo?.isDirectory, false)
        XCTAssertEqual(conflict.destinationInfo?.isDirectory, true)
        guard case .failed = report.items.first?.outcome else {
            return XCTFail("Overwriting a directory with a file must be refused, got \(String(describing: report.items.first?.outcome))")
        }
        XCTAssertEqual(try read(destination, "build/output.bin"), "keep this directory")

        let keepBoth = await LocalFileOperations(capabilities: SameVolumeNoClone()).perform(
            .copy(sources: [source], destinationDirectory: destination.deletingLastPathComponent()),
            resolveConflict: { _ in .keepBoth },
            progress: { _ in }
        )
        XCTAssertEqual(keepBoth.items.map(\.outcome), [.completed])
        XCTAssertEqual(try read(destination, "build (2)"), "a file named build")
        XCTAssertEqual(try read(destination, "build/output.bin"), "keep this directory")
    }

    func testTopLevelDirectoryOntoFileIsATypeClashThatOverwriteAllDoesNotCover() async throws {
        let source = try makeTree("source/item", ["inside.txt": "dir content"])
        let other = try makeTree("source/other.txt", contents: "new other")
        _ = try makeTree("destination/item", contents: "existing file")
        _ = try makeTree("destination/other.txt", contents: "old other")
        let destinationDirectory = root.appendingPathComponent("destination", isDirectory: true)
        let recorder = ConflictRecorder()

        let report = await LocalFileOperations(capabilities: SameVolumeNoClone()).perform(
            .copy(sources: [other, source], destinationDirectory: destinationDirectory),
            resolveConflict: { conflict in recorder.answer(conflict, conflict.isTypeMismatch ? .skip : .replaceAll) },
            progress: { _ in }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.completed, .skipped])
        XCTAssertEqual(recorder.names, ["other.txt", "item"])
        XCTAssertEqual(try read(destinationDirectory, "item"), "existing file")
        XCTAssertEqual(try read(destinationDirectory, "other.txt"), "new other")
    }

    func testCancelAtAMergeConflictStopsTheOperationAndLeavesTheDestinationFile() async throws {
        let first = try makeTree("source/one", ["a.txt": "new a"])
        let second = try makeTree("source/two", ["b.txt": "new b"])
        let destinationDirectory = root.appendingPathComponent("destination", isDirectory: true)
        _ = try makeTree("destination/one", ["a.txt": "old a"])

        let report = await LocalFileOperations(capabilities: SameVolumeNoClone()).perform(
            .copy(sources: [first, second], destinationDirectory: destinationDirectory),
            resolveConflict: { _ in .cancelRemaining },
            progress: { _ in }
        )

        XCTAssertTrue(report.wasCancelled)
        XCTAssertEqual(report.items.map(\.outcome), [.cancelled, .cancelled])
        XCTAssertEqual(try read(destinationDirectory, "one/a.txt"), "old a")
        XCTAssertFalse(FileManager.default.fileExists(atPath: destinationDirectory.appendingPathComponent("two").path))
    }

    func testCancelledOverwriteInsideMergeKeepsTheExistingDestinationFile() async throws {
        let source = root.appendingPathComponent("source/big", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data(repeating: 0x45, count: 24 * 1024 * 1024).write(to: source.appendingPathComponent("payload.bin"))
        let destination = try makeTree("destination/big", ["payload.bin": "original destination"])
        let progressStream = AsyncStream<FileOperationProgress>.makeStream(bufferingPolicy: .unbounded)
        let task = Task {
            await LocalFileOperations(capabilities: SameVolumeNoClone()).perform(
                .copy(sources: [source], destinationDirectory: destination.deletingLastPathComponent()),
                resolveConflict: { _ in .replace },
                progress: { progressStream.continuation.yield($0) }
            )
        }
        for await progress in progressStream.stream where progress.bytesCopied >= 1024 * 1024 {
            task.cancel()
            break
        }
        let report = await task.value

        XCTAssertTrue(report.wasCancelled)
        XCTAssertEqual(try read(destination, "payload.bin"), "original destination")
        XCTAssertEqual(try stagingLeftovers(in: destination), [])
    }

    // MARK: - Move

    func testSameVolumeMoveMergeRemovesOnlyTransferredSources() async throws {
        let source = try makeTree("source/docs", ["fresh.txt": "fresh", "clash.txt": "new clash", "nested/inner.txt": "inner"])
        let destination = try makeTree("destination/docs", ["clash.txt": "old clash", "nested/existing.txt": "existing"])

        let report = await LocalFileOperations(capabilities: SameVolumeNoClone()).perform(
            .move(sources: [source], destinationDirectory: destination.deletingLastPathComponent()),
            resolveConflict: { _ in .skip },
            progress: { _ in }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(try read(destination, "fresh.txt"), "fresh")
        XCTAssertEqual(try read(destination, "clash.txt"), "old clash")
        XCTAssertEqual(try read(destination, "nested/inner.txt"), "inner")
        XCTAssertEqual(try read(destination, "nested/existing.txt"), "existing")
        XCTAssertEqual(try read(source, "clash.txt"), "new clash", "A skipped source must remain")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: source.path), ["clash.txt"])
    }

    func testCrossVolumeMoveMergeOverwritesAndRemovesTheFullyTransferredSource() async throws {
        let sourceVolume = root.appendingPathComponent("volume-a", isDirectory: true)
        let source = try makeTree("volume-a/docs", ["clash.txt": "new clash", "fresh.txt": "fresh", "nested/inner.txt": "inner"])
        let destination = try makeTree("volume-b/docs", ["clash.txt": "old clash", "keep.txt": "keep"])

        let report = await LocalFileOperations(capabilities: TwoVolumes(sourcePrefix: sourceVolume.path)).perform(
            .move(sources: [source], destinationDirectory: destination.deletingLastPathComponent()),
            resolveConflict: { _ in .replace },
            progress: { _ in }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(try read(destination, "clash.txt"), "new clash")
        XCTAssertEqual(try read(destination, "fresh.txt"), "fresh")
        XCTAssertEqual(try read(destination, "nested/inner.txt"), "inner")
        XCTAssertEqual(try read(destination, "keep.txt"), "keep")
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try stagingLeftovers(in: destination), [])
    }

    func testCrossVolumeMoveMergeKeepsSkippedSources() async throws {
        let sourceVolume = root.appendingPathComponent("volume-a", isDirectory: true)
        let source = try makeTree("volume-a/docs", ["clash.txt": "new clash", "fresh.txt": "fresh"])
        let destination = try makeTree("volume-b/docs", ["clash.txt": "old clash"])

        let report = await LocalFileOperations(capabilities: TwoVolumes(sourcePrefix: sourceVolume.path)).perform(
            .move(sources: [source], destinationDirectory: destination.deletingLastPathComponent()),
            resolveConflict: { _ in .skip },
            progress: { _ in }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: source.path), ["clash.txt"])
        XCTAssertEqual(try read(destination, "clash.txt"), "old clash")
        XCTAssertEqual(try read(destination, "fresh.txt"), "fresh")
    }

    func testPaneMoveMergesLocalDirectoriesAndRemembersOverwriteAllAcrossSources() async throws {
        let first = try makeTree("source/one", ["a.txt": "new a", "only-source.txt": "moved"])
        let second = try makeTree("source/two.txt", contents: "new two")
        let destinationDirectory = root.appendingPathComponent("destination", isDirectory: true)
        _ = try makeTree("destination/one", ["a.txt": "old a", "only-destination.txt": "survives"])
        _ = try makeTree("destination/two.txt", contents: "old two")
        let recorder = PaneConflictRecorder()

        let report = await PaneFileOperations(local: LocalFileOperations(capabilities: SameVolumeNoClone()),
                                              remote: RemotePaneLocationProvider(profiles: [])).perform(
            .move([.local(first), .local(second)], to: .local(destinationDirectory)),
            resolveConflict: { recorder.answer($0, .replaceAll) }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.completed, .completed])
        XCTAssertEqual(recorder.conflicts.count, 1)
        XCTAssertEqual(recorder.conflicts.first?.allowsKeepBoth, true)
        XCTAssertEqual(recorder.conflicts.first?.destinationInfo?.size, 5)
        XCTAssertEqual(try read(destinationDirectory, "one/a.txt"), "new a")
        XCTAssertEqual(try read(destinationDirectory, "one/only-source.txt"), "moved")
        XCTAssertEqual(try read(destinationDirectory, "one/only-destination.txt"), "survives")
        XCTAssertEqual(try read(destinationDirectory, "two.txt"), "new two")
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))
    }

    func testPaneMoveWithSkippedMergeConflictKeepsTheSkippedSource() async throws {
        let source = try makeTree("source/one", ["a.txt": "new a", "b.txt": "moved"])
        let destinationDirectory = root.appendingPathComponent("destination", isDirectory: true)
        _ = try makeTree("destination/one", ["a.txt": "old a"])

        let report = await PaneFileOperations(local: LocalFileOperations(capabilities: SameVolumeNoClone()),
                                              remote: RemotePaneLocationProvider(profiles: [])).perform(
            .move([.local(source)], to: .local(destinationDirectory)),
            resolveConflict: { _ in .skip }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: source.path), ["a.txt"])
        XCTAssertEqual(try read(destinationDirectory, "one/a.txt"), "old a")
        XCTAssertEqual(try read(destinationDirectory, "one/b.txt"), "moved")
    }

    // MARK: - Entries that change while a decision is pending

    func testMoveDoesNotDeleteReplacementSourceDirectoryAfterConflictWait() async throws {
        let sourceVolume = root.appendingPathComponent("volume-a", isDirectory: true)
        let source = try makeTree("volume-a/docs", ["a.txt": "selected source"])
        let destination = try makeTree("volume-b/docs", ["a.txt": "old destination"])
        let renamedOriginal = sourceVolume.appendingPathComponent("renamed-original", isDirectory: true)

        let report = await LocalFileOperations(capabilities: TwoVolumes(sourcePrefix: sourceVolume.path)).perform(
            .move(sources: [source], destinationDirectory: destination.deletingLastPathComponent()),
            resolveConflict: { _ in
                try? FileManager.default.moveItem(at: source, to: renamedOriginal)
                try? FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
                try? Data("unrelated new user data".utf8).write(to: source.appendingPathComponent("a.txt"))
                return .replace
            },
            progress: { _ in }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(try read(destination, "a.txt"), "selected source")
        XCTAssertEqual(try read(source, "a.txt"), "unrelated new user data",
                       "Data created at the original path was never transferred and must not be removed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: renamedOriginal.appendingPathComponent("a.txt").path),
                       "Only the entry that was actually copied is removed")
        XCTAssertEqual(try stagingLeftovers(in: destination), [])
    }

    func testOverwriteRefusesDestinationChangedToDirectoryWhileSheetOpen() async throws {
        let source = try makeTree("source/docs", ["a": "incoming file"])
        let destination = try makeTree("destination/docs", ["a": "old file"])

        let report = await LocalFileOperations(capabilities: SameVolumeNoClone()).perform(
            .copy(sources: [source], destinationDirectory: destination.deletingLastPathComponent()),
            resolveConflict: { _ in
                Self.replaceFileWithPopulatedDirectory(destination.appendingPathComponent("a"))
                return .replace
            },
            progress: { _ in }
        )

        guard case .failed = report.items.first?.outcome else { return XCTFail("Expected failure: \(report.items)") }
        XCTAssertEqual(try read(destination, "a/private"), "new destination-only user data")
        XCTAssertEqual(try stagingLeftovers(in: destination), [])
    }

    func testSameVolumeMoveOverwriteRefusesChangedDestinationAndRestoresTheSource() async throws {
        let source = try makeTree("source/docs", ["a": "incoming file"])
        let destination = try makeTree("destination/docs", ["a": "old file"])

        let report = await LocalFileOperations(capabilities: SameVolumeNoClone()).perform(
            .move(sources: [source], destinationDirectory: destination.deletingLastPathComponent()),
            resolveConflict: { _ in
                Self.replaceFileWithPopulatedDirectory(destination.appendingPathComponent("a"))
                return .replace
            },
            progress: { _ in }
        )

        guard case .failed = report.items.first?.outcome else { return XCTFail("Expected failure: \(report.items)") }
        XCTAssertEqual(try read(destination, "a/private"), "new destination-only user data")
        XCTAssertEqual(try read(source, "a"), "incoming file", "The staged move source returns to its original place")
        XCTAssertEqual(try stagingLeftovers(in: destination), [])
    }

    func testTopLevelOverwriteRefusesDestinationChangedToDirectoryWhileSheetOpen() async throws {
        let source = try makeTree("source/a", contents: "incoming file")
        let destinationDirectory = try makeTree("destination", [:])
        _ = try makeTree("destination/a", contents: "old file")

        let report = await LocalFileOperations(capabilities: SameVolumeNoClone()).perform(
            .copy(sources: [source], destinationDirectory: destinationDirectory),
            resolveConflict: { _ in
                Self.replaceFileWithPopulatedDirectory(destinationDirectory.appendingPathComponent("a"))
                return .replace
            },
            progress: { _ in }
        )

        guard case .failed = report.items.first?.outcome else { return XCTFail("Expected failure: \(report.items)") }
        XCTAssertEqual(try read(destinationDirectory, "a/private"), "new destination-only user data")
        XCTAssertEqual(try stagingLeftovers(in: destinationDirectory), [])
    }

    // MARK: - A destination that changed after the answer

    /// The reviewed case: while the sheet is open, only the destination's permissions or an
    /// extended attribute (a Finder tag) change. Size, content, and modification time are the
    /// same, but the change time is not, and it is what tells a file rewritten in place with its
    /// modification time put back. The item used to fail. It is asked again, about the
    /// destination as it is now, and Replace then replaces it.
    func testOverwriteAsksAgainAfterAMetadataOnlyChangeAndThenReplaces() async throws {
        for (change, operation) in [("chmod", "copy"), ("xattr", "copy"), ("chmod", "move"), ("xattr", "rename")] {
            let folder = try makeTree("\(change)-\(operation)", [:])
            let source = try makeTree("\(change)-\(operation)/in/a", contents: "incoming file")
            let target = try makeTree("\(change)-\(operation)/out/a", contents: "old file")
            let recorder = ConflictRecorder()
            let request: FileOperation = switch operation {
            case "copy": .copy(sources: [source], destinationDirectory: target.deletingLastPathComponent())
            case "move": .move(sources: [source], destinationDirectory: target.deletingLastPathComponent())
            default: .rename(source: source, destination: target)
            }

            let report = await LocalFileOperations(capabilities: SameVolumeNoClone()).perform(request, resolveConflict: { conflict in
                if !conflict.isAskedAgain {
                    if change == "chmod" { precondition(chmod(target.path, 0o600) == 0) }
                    else { precondition(setxattr(target.path, "com.apple.metadata:wsc-test", "tag", 3, 0, 0) == 0) }
                }
                return recorder.answer(conflict, .replace)
            }, progress: { _ in })

            let label = "\(change) during \(operation)"
            XCTAssertEqual(recorder.conflicts.map(\.isAskedAgain), [false, true], label)
            XCTAssertEqual(report.items.map(\.outcome), [.completed], "\(label): \(report.items)")
            XCTAssertEqual(try read(folder, "out/a"), "incoming file", label)
            XCTAssertEqual(FileManager.default.fileExists(atPath: source.path), operation == "copy", label)
            XCTAssertEqual(try stagingLeftovers(in: target.deletingLastPathComponent()), [], label)
        }
    }

    /// The protection the change time gives is kept: content written to the destination after
    /// the answer is asked about with its new size, and stays when the answer is then Skip.
    func testOverwriteAsksAgainAboutContentWrittenAfterTheAnswerAndSkipKeepsIt() async throws {
        let source = try makeTree("in/a", contents: "incoming file")
        let target = try makeTree("out/a", contents: "old file")
        let recorder = ConflictRecorder()

        let report = await LocalFileOperations(capabilities: SameVolumeNoClone()).perform(
            .copy(sources: [source], destinationDirectory: target.deletingLastPathComponent()),
            resolveConflict: { conflict in
                guard !conflict.isAskedAgain else { return recorder.answer(conflict, .skip) }
                try! Data("newer work, written while the sheet was open".utf8).write(to: target)
                return recorder.answer(conflict, .replace)
            }, progress: { _ in })

        XCTAssertEqual(recorder.conflicts.map(\.isAskedAgain), [false, true])
        XCTAssertEqual(recorder.conflicts.map(\.destinationInfo?.size), [8, 44], "the second question does not show the destination as it is now")
        XCTAssertEqual(report.items.map(\.outcome), [.skipped], "\(report.items)")
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "newer work, written while the sheet was open")
        XCTAssertEqual(try stagingLeftovers(in: target.deletingLastPathComponent()), [])
    }

    /// "Apply to all" answers conflicts nobody looked at. It does not answer for a destination
    /// that changed after such an answer: that one is shown.
    func testOverwriteAllDoesNotAnswerForADestinationThatChangedAfterIt() async throws {
        let first = try makeTree("in/a", contents: "incoming a"), second = try makeTree("in/b", contents: "incoming b")
        let out = try makeTree("out", ["a": "old a", "b": "old b"])
        let recorder = ConflictRecorder()
        let changed = ConflictRecorder()

        let report = await LocalFileOperations(capabilities: SameVolumeNoClone()).perform(
            .copy(sources: [first, second], destinationDirectory: out),
            resolveConflict: { conflict in recorder.answer(conflict, conflict.isAskedAgain ? .skip : .replaceAll) },
            progress: { progress in
                // Once b's bytes are staged: the remembered answer for b has been given by then.
                guard progress.currentPath == second.path, progress.bytesCopied > 0, changed.conflicts.isEmpty else { return }
                _ = changed.answer(FileConflict(source: nil, destination: out), .skip)
                try! Data("b, edited after Overwrite All".utf8).write(to: out.appendingPathComponent("b"))
            })

        XCTAssertEqual(recorder.conflicts.map { "\($0.destination.lastPathComponent) \($0.isAskedAgain)" }, ["a false", "b true"],
                       "the destination that changed was replaced on the strength of an earlier Overwrite All")
        XCTAssertEqual(report.items.map(\.outcome), [.completed, .skipped], "\(report.items)")
        XCTAssertEqual(try read(out, "a"), "incoming a")
        XCTAssertEqual(try read(out, "b"), "b, edited after Overwrite All")
        XCTAssertEqual(try stagingLeftovers(in: out), [])
    }

    /// The same inside a merged folder, for a copy and for both kinds of move.
    func testAMergeAsksAgainAboutAFileThatChangedAfterTheAnswer() async throws {
        for (kind, capabilities) in [("copy", SameVolumeNoClone() as any FileSystemCapabilities), ("move", SameVolumeNoClone()),
                                     ("cross-volume move", TwoVolumes(sourcePrefix: root.appendingPathComponent("\("cross-volume move")/source").path))] {
            let source = try makeTree("\(kind)/source/docs", ["a": "incoming file"])
            let destination = try makeTree("\(kind)/destination/docs", ["a": "old file"])
            let recorder = ConflictRecorder()
            let request: FileOperation = kind == "copy"
                ? .copy(sources: [source], destinationDirectory: destination.deletingLastPathComponent())
                : .move(sources: [source], destinationDirectory: destination.deletingLastPathComponent())

            let report = await LocalFileOperations(capabilities: capabilities).perform(request, resolveConflict: { conflict in
                if !conflict.isAskedAgain { precondition(chmod(destination.appendingPathComponent("a").path, 0o600) == 0) }
                return recorder.answer(conflict, .replace)
            }, progress: { _ in })

            XCTAssertEqual(recorder.conflicts.map(\.isAskedAgain), [false, true], kind)
            XCTAssertEqual(report.items.map(\.outcome), [.completed], "\(kind): \(report.items)")
            XCTAssertEqual(try read(destination, "a"), "incoming file", kind)
            XCTAssertEqual(FileManager.default.fileExists(atPath: source.appendingPathComponent("a").path), kind == "copy", kind)
            XCTAssertEqual(try stagingLeftovers(in: destination), [], kind)
        }
    }

    /// A destination that changes after every answer ends the item; it is not asked about for ever.
    func testADestinationThatChangesAfterEveryAnswerFailsTheItemAndIsKept() async throws {
        let source = try makeTree("in/a", contents: "incoming file")
        let target = try makeTree("out/a", contents: "old file")
        let recorder = ConflictRecorder()

        let report = await LocalFileOperations(capabilities: SameVolumeNoClone()).perform(
            .copy(sources: [source], destinationDirectory: target.deletingLastPathComponent()),
            resolveConflict: { conflict in
                try! Data("written after question \(recorder.conflicts.count + 1)".utf8).write(to: target)
                return recorder.answer(conflict, .replace)
            }, progress: { _ in })

        XCTAssertEqual(recorder.conflicts.count, 4, "one question and three repetitions")
        guard case .failed(let reason) = report.items.first?.outcome else { return XCTFail("\(report.items)") }
        XCTAssertTrue(reason.contains("changed again after each answer"), reason)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "written after question 4")
        XCTAssertEqual(try stagingLeftovers(in: target.deletingLastPathComponent()), [])
    }

    func testKeepBothDoesNotCollideWithAnotherIncomingName() async throws {
        let source = try makeTree("source/docs", ["a.txt": "first", "a (2).txt": "second"])
        let destination = try makeTree("destination/docs", ["a.txt": "original"])
        let recorder = ConflictRecorder()

        let report = await LocalFileOperations(capabilities: SameVolumeNoClone()).perform(
            .copy(sources: [source], destinationDirectory: destination.deletingLastPathComponent()),
            resolveConflict: { recorder.answer($0, .keepBoth) },
            progress: { _ in }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(recorder.names, ["a.txt"])
        XCTAssertEqual(try read(destination, "a.txt"), "original")
        XCTAssertEqual(try read(destination, "a (2).txt"), "second")
        XCTAssertEqual(try read(destination, "a (3).txt"), "first")
    }

    func testTopLevelKeepBothDoesNotCollideWithAnotherIncomingName() async throws {
        let first = try makeTree("one/a.txt", contents: "first")
        let second = try makeTree("two/a (2).txt", contents: "second")
        let destinationDirectory = try makeTree("destination", [:])
        _ = try makeTree("destination/a.txt", contents: "original")
        let recorder = ConflictRecorder()

        let report = await LocalFileOperations(capabilities: SameVolumeNoClone()).perform(
            .copy(sources: [first, second], destinationDirectory: destinationDirectory),
            resolveConflict: { recorder.answer($0, .keepBoth) },
            progress: { _ in }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.completed, .completed])
        XCTAssertEqual(recorder.names, ["a.txt"])
        XCTAssertEqual(try read(destinationDirectory, "a (3).txt"), "first")
        XCTAssertEqual(try read(destinationDirectory, "a (2).txt"), "second")
    }

    private static func replaceFileWithPopulatedDirectory(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? Data("new destination-only user data".utf8).write(to: url.appendingPathComponent("private"))
    }

    // MARK: - Decision memory

    func testDecisionMemoryDoesNotApplyOverwriteToTypeClashesOrUnsupportedKeepBoth() async {
        let memory = ConflictDecisionMemory()
        let file = ConflictItemInfo(isDirectory: false, size: 1, modificationDate: Date(timeIntervalSince1970: 10))
        let directory = ConflictItemInfo(isDirectory: true, size: nil, modificationDate: Date(timeIntervalSince1970: 5))
        var asked = 0
        let first = await memory.resolve(isTypeMismatch: false, allowsKeepBoth: true, sourceInfo: file, destinationInfo: file) {
            asked += 1
            return .replaceAll
        }
        XCTAssertEqual(first, .replace)
        let clash = await memory.resolve(isTypeMismatch: true, allowsKeepBoth: true, sourceInfo: file, destinationInfo: directory) {
            asked += 1
            return .skip
        }
        XCTAssertEqual(clash, .skip)
        XCTAssertEqual(asked, 2)

        let keepBothMemory = ConflictDecisionMemory()
        _ = await keepBothMemory.resolve(isTypeMismatch: false, allowsKeepBoth: true, sourceInfo: nil, destinationInfo: nil) { .keepBothAll }
        let remote = await keepBothMemory.resolve(isTypeMismatch: false, allowsKeepBoth: false, sourceInfo: nil, destinationInfo: nil) {
            asked += 1
            return .skip
        }
        XCTAssertEqual(remote, .skip)
        XCTAssertEqual(asked, 3)

        let olderMemory = ConflictDecisionMemory()
        let unknownDates = await olderMemory.resolve(isTypeMismatch: false, allowsKeepBoth: true, sourceInfo: nil, destinationInfo: nil) {
            .replaceAllOlder
        }
        XCTAssertEqual(unknownDates, .skip, "Overwrite-older never overwrites when dates are unknown")
    }

    // MARK: - Helpers

    @discardableResult
    private func makeTree(_ path: String, _ files: [String: String]) throws -> URL {
        let directory = root.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (relative, contents) in files {
            let url = directory.appendingPathComponent(relative)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: url)
        }
        return directory
    }

    private func makeTree(_ path: String, contents: String) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
        return url
    }

    private func read(_ directory: URL, _ relative: String) throws -> String {
        try String(contentsOf: directory.appendingPathComponent(relative), encoding: .utf8)
    }

    private func setDate(_ date: Date, _ directory: URL, _ relative: String) throws {
        try FileManager.default.setAttributes([.modificationDate: date],
                                              ofItemAtPath: directory.appendingPathComponent(relative).path)
    }

    private func stagingLeftovers(in directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix(".wscommander-") }
    }
}

private struct SameVolumeNoClone: FileSystemCapabilities {
    func volumeIdentifier(for url: URL) throws -> UInt64 { 1 }
    func cloneFile(from source: URL, to destination: URL) throws -> Bool { false }
}

private struct TwoVolumes: FileSystemCapabilities {
    let sourcePrefix: String
    func volumeIdentifier(for url: URL) throws -> UInt64 { url.path.hasPrefix(sourcePrefix) ? 1 : 2 }
    func cloneFile(from source: URL, to destination: URL) throws -> Bool { false }
}

private final class ConflictRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [FileConflict] = []
    var conflicts: [FileConflict] { lock.lock(); defer { lock.unlock() }; return recorded }
    var names: [String] { conflicts.map(\.destination.lastPathComponent) }

    func answer(_ conflict: FileConflict, _ resolution: ConflictResolution) -> ConflictResolution {
        lock.lock()
        recorded.append(conflict)
        lock.unlock()
        return resolution
    }
}

private final class PaneConflictRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [PaneFileConflict] = []
    var conflicts: [PaneFileConflict] { lock.lock(); defer { lock.unlock() }; return recorded }

    func answer(_ conflict: PaneFileConflict, _ resolution: ConflictResolution) -> ConflictResolution {
        lock.lock()
        recorded.append(conflict)
        lock.unlock()
        return resolution
    }
}
