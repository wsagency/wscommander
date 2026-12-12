import Darwin
import Foundation
import XCTest
@testable import WscommanderCore

final class OperationUndoJournalTests: XCTestCase {
    private var root: URL!
    private var journal: OperationUndoJournal!
    private var fileURL: URL { root.appendingPathComponent("undo.json") }
    private let files = FileManager.default
    private let payload = Data("before".utf8)
    private let pane = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: []))

    override func setUpWithError() throws {
        root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        journal = try OperationUndoJournal(fileURL: fileURL, capacity: 2)
    }

    override func tearDownWithError() throws { try files.removeItem(at: root) }

    private func file(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try payload.write(to: url)
        return url
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try files.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private func run(_ operation: FileOperation, conflict: ConflictResolution = .cancelRemaining) async -> FileOperationReport {
        await LocalFileOperations().perform(operation, resolveConflict: { _ in conflict }, progress: { _ in })
    }

    @discardableResult
    private func undo(_ kind: OperationUndoJournal.Kind, succeeds: Bool = true) async throws -> FileOperationReport {
        let transaction = try XCTUnwrap(journal.latest)
        XCTAssertEqual(transaction.kind, kind)
        let report = await run(.undo(transaction))
        try journal.finish(transaction, report: report)
        XCTAssertEqual(report.items.filter { $0.outcome == .completed }.count, succeeds ? transaction.count : 0, "\(report)")
        if !succeeds { XCTAssertEqual(journal.latest, transaction) }
        return report
    }

    func testPaneCopyKeepBothRenameAndRepeatedUndoAfterReopen() async throws {
        let source = try file("source")
        let existing = try file("existing")
        let copied = await pane.perform(.copy([.local(source)], to: .local(root), named: "existing").withConflictPolicy(.keepBoth))
        try journal.record(copied)
        let copy = root.appendingPathComponent("existing (2)")
        let renamed = root.appendingPathComponent("renamed")
        try journal.record(await pane.perform(.rename(.local(copy), to: "renamed")))
        journal = try OperationUndoJournal(fileURL: fileURL)
        try await undo(.rename)
        XCTAssertFalse(files.fileExists(atPath: renamed.path))
        XCTAssertEqual(try Data(contentsOf: copy), payload)
        let removed = try await undo(.copy)
        // Return this test's own trashed copy to the fixture for teardown.
        if let location = removed.items.first?.destination { try files.moveItem(at: location, to: root.appendingPathComponent("recovered")) }
        XCTAssertFalse(files.fileExists(atPath: copy.path))
        XCTAssertEqual(try Data(contentsOf: existing), payload)
        XCTAssertEqual(try Data(contentsOf: source), payload)
        XCTAssertNil(try OperationUndoJournal(fileURL: fileURL).latest)
    }

    func testMovePreflightsWholeGroupAndRejectsDanglingLinkCollision() async throws {
        let a = try file("a"), b = try file("b"), dest = try folder("to")
        try journal.record(await pane.perform(.move([.local(a), .local(b)], to: .local(dest))))
        XCTAssertEqual(journal.latest?.count, 2)
        try files.createSymbolicLink(at: b, withDestinationURL: root.appendingPathComponent("missing"))
        try await undo(.move, succeeds: false)
        XCTAssertFalse(files.fileExists(atPath: a.path))
        XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent("b")), payload)
        try files.removeItem(at: b)
        try await undo(.move)
        XCTAssertEqual(try Data(contentsOf: a), payload)
        XCTAssertEqual(try Data(contentsOf: b), payload)
    }

    func testTrashUsesReturnedLocationAndRefusesOccupiedOriginal() async throws {
        let source = try file(UUID().uuidString)
        let report = await run(.trash(sources: [source]))
        let trashed = try XCTUnwrap(report.items.first?.destination)
        defer { try? files.moveItem(at: trashed, to: root.appendingPathComponent("recovered")) }
        try journal.record(report)
        try Data("new".utf8).write(to: source)
        try await undo(.trash, succeeds: false)
        XCTAssertEqual(try Data(contentsOf: source), Data("new".utf8))
        try files.removeItem(at: source)
        try await undo(.trash)
        XCTAssertEqual(try Data(contentsOf: source), payload)
    }

    func testChangedCopiedFolderAndReplacedCopyAreKept() async throws {
        let tree = try folder("tree"), dest = try folder("dest")
        try payload.write(to: tree.appendingPathComponent("leaf"))
        try journal.record(await run(.copy(sources: [tree], destinationDirectory: dest)))
        let child = dest.appendingPathComponent("tree/leaf")
        try Data("edited".utf8).write(to: child)
        try await undo(.copy, succeeds: false)
        XCTAssertEqual(try Data(contentsOf: child), Data("edited".utf8))
        let file = try file("f"), target = dest.appendingPathComponent("f")
        try journal.record(await run(.copyItem(source: file, destination: target)))
        try files.moveItem(at: target, to: dest.appendingPathComponent("moved-away"))
        try payload.write(to: target)
        try await undo(.copy, succeeds: false)
        XCTAssertEqual(try Data(contentsOf: target), payload)
    }

    func testEditAfterPreflightStopsUndoAndKeepsRemainingWork() async throws {
        let first = try file("first"), last = try file("last"), dest = try folder("to")
        try journal.record(await run(.move(sources: [first, last], destinationDirectory: dest)))
        let transaction = try XCTUnwrap(journal.latest)
        let changed = dest.appendingPathComponent("last")
        let report = await LocalFileOperations().perform(.undo(transaction), resolveConflict: { _ in .replace }) { update in
            if update.completedItems == 1 { try? Data("edited".utf8).write(to: changed) }
        }
        try journal.finish(transaction, report: report)
        XCTAssertEqual(try Data(contentsOf: first), payload)
        XCTAssertFalse(files.fileExists(atPath: last.path))
        XCTAssertEqual(try Data(contentsOf: changed), Data("edited".utf8))
        XCTAssertEqual(try OperationUndoJournal(fileURL: fileURL).latest?.count, 1)
        try await undo(.move, succeeds: false)
    }

    func testCopyNeverAdoptsAnEditMadeByAProgressObserver() async throws {
        let source = try file("source"), target = root.appendingPathComponent("target")
        let edited = Data("edited".utf8)
        let report = await LocalFileOperations().perform(.copyItem(source: source, destination: target),
                                                          resolveConflict: { _ in .cancelRemaining }) { progress in
            if progress.completedBytes > 0 && progress.completedItems == 0 { try? edited.write(to: target) }
        }
        try journal.record(report)
        guard try Data(contentsOf: target) == edited else { return XCTFail("No edit was made during the copy.") }
        if journal.latest != nil {
            let result = try await undo(.copy, succeeds: false)
            if let trash = result.items.first?.destination { try files.moveItem(at: trash, to: root.appendingPathComponent("recovered")) }
        }
        XCTAssertEqual(try Data(contentsOf: target), edited)
    }

    func testStreamingCopiesRecordTheFinalMetadata() async throws {
        let folder = try folder("to")
        let source = try file("small"), large = try file("large")
        try Data(repeating: 1, count: 100_000).write(to: large)
        let streamed = LocalFileOperations().withSettings(.init(cloneEnabled: false))
        let report = await streamed.perform(.copy(sources: [source, large], destinationDirectory: folder),
                                            resolveConflict: { _ in .cancelRemaining }, progress: { _ in })
        try journal.record(report)
        XCTAssertEqual(journal.latest?.count, 2)
        let removed = try await undo(.copy)
        for item in removed.items {
            if let trash = item.destination { try files.moveItem(at: trash, to: root.appendingPathComponent(UUID().uuidString)) }
        }
        XCTAssertEqual(try files.contentsOfDirectory(atPath: folder.path), [])
    }

    func testCopyRefusesInPlaceRewriteEvenWithRestoredModificationTime() async throws {
        let source = try file("source"), target = root.appendingPathComponent("target")
        try journal.record(await run(.copyItem(source: source, destination: target)))
        var info = stat()
        XCTAssertEqual(lstat(target.path, &info), 0)
        let edited = Data("edited".utf8)
        try edited.write(to: target)
        var times = [info.st_atimespec, info.st_mtimespec]
        XCTAssertEqual(utimensat(AT_FDCWD, target.path, &times, 0), 0)
        try await undo(.copy, succeeds: false)
        XCTAssertEqual(try Data(contentsOf: target), edited)
    }

    func testRenameRefusesMetadataChangesAndRedirectedOriginalFolder() async throws {
        let source = try file("old"), target = root.appendingPathComponent("new")
        try journal.record(await run(.rename(source: source, destination: target)))
        try files.setAttributes([.posixPermissions: 0o400], ofItemAtPath: target.path)
        try await undo(.rename, succeeds: false)
        let original = try folder("original"), other = try folder("other"), output = root.appendingPathComponent("moved")
        let from = original.appendingPathComponent("source")
        try payload.write(to: from)
        try journal.record(await run(.moveItem(source: from, destination: output)))
        try files.moveItem(at: original, to: root.appendingPathComponent("former"))
        try files.createSymbolicLink(at: original, withDestinationURL: other)
        try await undo(.move, succeeds: false)
        XCTAssertEqual(try Data(contentsOf: output), payload)
        XCTAssertFalse(files.fileExists(atPath: from.path))
    }

    func testBatchSwapIsOneTransactionAndRefusesChangedParticipant() async throws {
        let a = try file("a"), b = try file("b")
        try Data("second".utf8).write(to: b)
        let plan = BatchRenamePlan(pairs: [.init(source: a, newName: "b"), .init(source: b, newName: "a")])
        try journal.record(BatchRenameExecutor().execute(plan))
        XCTAssertEqual(journal.latest?.count, 2)
        try await undo(.batchRename)
        XCTAssertEqual(try Data(contentsOf: a), payload)
        try journal.record(BatchRenameExecutor().execute(plan))
        try Data("edit".utf8).write(to: b)
        try await undo(.batchRename, succeeds: false)
        XCTAssertEqual(try Data(contentsOf: a), Data("second".utf8))
        XCTAssertEqual(try Data(contentsOf: b), Data("edit".utf8))
    }

    func testOverwriteMergeSkipAndNoOpDoNotOfferUndo() async throws {
        let a = try file("a"), b = try file("b")
        try journal.record(await run(.copyItem(source: a, destination: b), conflict: .skip))
        try journal.record(await run(.copyItem(source: a, destination: b), conflict: .replace))
        try journal.record(await run(.rename(source: a, destination: a)))
        try journal.record(await run(.moveItem(source: a, destination: b), conflict: .replace))
        let from = try folder("from"), to = try folder("to")
        try payload.write(to: from.appendingPathComponent("leaf"))
        try journal.record(await run(.copyItem(source: from, destination: to)))
        XCTAssertNil(journal.latest)
    }

    func testBoundedAtomicReplacementAndFailedWriteDoNotLoseHistory() async throws {
        for i in 0..<3 {
            let from = try file("old-\(i)")
            try journal.record(await run(.rename(source: from, destination: root.appendingPathComponent("new-\(i)"))))
        }
        let newest = try XCTUnwrap(journal.latest)
        let oldHandle = try FileHandle(forReadingFrom: fileURL)
        defer { try? oldHandle.close() }
        let previousData = try Data(contentsOf: fileURL)
        try journal.forget(newest)
        XCTAssertEqual(try oldHandle.readToEnd(), previousData)
        journal = try OperationUndoJournal(fileURL: fileURL)
        let remaining = try XCTUnwrap(journal.latest)
        XCTAssertEqual(remaining.name, "old-1")
        try files.moveItem(at: fileURL, to: root.appendingPathComponent("saved"))
        try files.createDirectory(at: fileURL, withIntermediateDirectories: false)
        XCTAssertThrowsError(try journal.forget(remaining))
        XCTAssertEqual(journal.latest, remaining)
        try files.removeItem(at: fileURL)
        try journal.forget(remaining)
        XCTAssertNil(journal.latest)
        try Data("bad".utf8).write(to: fileURL)
        XCTAssertThrowsError(try OperationUndoJournal(fileURL: fileURL))
        XCTAssertEqual(try Data(contentsOf: fileURL), Data("bad".utf8))
    }

    func testStreamedCopyDoesNotAdoptBytesWrittenDuringProgress() async throws {
        let source = try file("large"), target = root.appendingPathComponent("streamed")
        let bytes = Data(repeating: 1, count: 8 * 1024 * 1024)
        try bytes.write(to: source)
        let edited = Data("EDIT".utf8)
        let report = await LocalFileOperations().withSettings(.init(cloneEnabled: false)).perform(
            .copyItem(source: source, destination: target), resolveConflict: { _ in .cancelRemaining }
        ) { update in
            guard update.completedItems == 0, update.completedBytes > 0,
                  let file = try? FileHandle(forWritingTo: target) else { return }
            defer { try? file.close() }
            try? file.write(contentsOf: edited)
        }
        XCTAssertEqual(report.items.first?.outcome, .completed)
        XCTAssertEqual(try Data(contentsOf: target).prefix(4), edited)
        try journal.record(report)
        XCTAssertNil(journal.latest)
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    func testParentReplacementAfterValidationCannotRedirectMoveOrTrashRestore() async throws {
        for trash in [false, true] {
            let origin = try folder(UUID().uuidString), previous = root.appendingPathComponent(UUID().uuidString)
            let source = origin.appendingPathComponent(UUID().uuidString)
            try payload.write(to: source)
            let report = await run(trash ? .trash(sources: [source]) : .move(sources: [source], destinationDirectory: root))
            let output = try XCTUnwrap(report.items.first?.destination)
            defer { if trash { try? files.moveItem(at: output, to: root.appendingPathComponent(UUID().uuidString)) } }
            try journal.record(report)
            let transaction = try XCTUnwrap(journal.latest)
            let result = await UndoReceipt.$afterValidation.withValue({ _, _ in
                try? FileManager.default.moveItem(at: origin, to: previous)
                try? FileManager.default.createDirectory(at: origin, withIntermediateDirectories: false)
            }) { await run(.undo(transaction)) }
            XCTAssertTrue(files.fileExists(atPath: previous.path))
            XCTAssertEqual(result.items.filter { $0.outcome == .completed }.count, 0)
            XCTAssertFalse(files.fileExists(atPath: source.path))
            XCTAssertEqual(try Data(contentsOf: output), payload)
        }
    }

    func testParentReplacementCannotTrashOrBatchRenameAnUnrelatedEntry() async throws {
        for batch in [false, true] {
            let parent = try folder(UUID().uuidString), previous = root.appendingPathComponent(UUID().uuidString)
            let target = parent.appendingPathComponent("output")
            if batch {
                let source = parent.appendingPathComponent("input")
                try payload.write(to: source)
                try journal.record(BatchRenameExecutor().execute(.init(pairs: [.init(source: source, destination: target)])))
            } else {
                try journal.record(await run(.copyItem(source: try file("source"), destination: target)))
            }
            let transaction = try XCTUnwrap(journal.latest)
            let unrelated = Data("UNRELATED".utf8)
            let result = await UndoReceipt.$afterValidation.withValue({ _, _ in
                try? FileManager.default.moveItem(at: parent, to: previous)
                try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
                try? unrelated.write(to: target)
            }) { await run(.undo(transaction)) }
            XCTAssertEqual(result.items.filter { $0.outcome == .completed }.count, 0)
            XCTAssertEqual(try Data(contentsOf: target), unrelated)
            XCTAssertEqual(try Data(contentsOf: previous.appendingPathComponent("output")), payload)
        }
    }

    func testHardLinkMovesAdvanceOnlyTheVerifiedSharedVersion() async throws {
        let a = try file("a"), b = root.appendingPathComponent("b"), dest = try folder("to")
        try files.linkItem(at: a, to: b)
        try journal.record(await run(.move(sources: [a, b], destinationDirectory: dest)))
        XCTAssertEqual(journal.latest?.count, 2)
        journal = try OperationUndoJournal(fileURL: fileURL)
        try await undo(.move)
        XCTAssertEqual(try Data(contentsOf: a), payload)
        XCTAssertEqual(try Data(contentsOf: b), payload)
        XCTAssertEqual(StagedEntry.identity(at: a), StagedEntry.identity(at: b))

        let first = dest.appendingPathComponent("a")
        let edited = Data("edited".utf8)
        let report = await LocalFileOperations().perform(.move(sources: [a, b], destinationDirectory: dest),
                                                          resolveConflict: { _ in .cancelRemaining }) { progress in
            if progress.completedItems == 1 { try? edited.write(to: first) }
        }
        try journal.record(report)
        try await undo(.move, succeeds: false)
        XCTAssertEqual(try Data(contentsOf: first), edited)
        XCTAssertFalse(files.fileExists(atPath: a.path))
        XCTAssertFalse(files.fileExists(atPath: b.path))
    }

    func testChildRenameReconcilesOnlyProvenAncestorVersions() async throws {
        for scenario in ["direct", "nested", "stale", "sibling"] {
            let tree = try folder(scenario), dest = try folder(UUID().uuidString)
            let relative = scenario == "nested" ? "sub" : ""
            let source = tree.appendingPathComponent(relative, isDirectory: true)
            try files.createDirectory(at: source, withIntermediateDirectories: true)
            try payload.write(to: source.appendingPathComponent("leaf"))
            try payload.write(to: tree.appendingPathComponent("other"))
            let copied = await run(.copy(sources: [tree], destinationDirectory: dest))
            try journal.record(copied)
            let receipt = try XCTUnwrap(copied.items.first?.undoReceipt)
            let copy = try XCTUnwrap(journal.latest)
            let output = dest.appendingPathComponent(scenario, isDirectory: true)
            let leaf = output.appendingPathComponent(relative, isDirectory: true).appendingPathComponent("leaf")
            let other = output.appendingPathComponent("other")
            let edited = Data("edited".utf8)
            if scenario == "stale" { try edited.write(to: leaf) }
            let renamed = await run(.rename(source: leaf, destination: leaf.deletingLastPathComponent().appendingPathComponent("renamed")))
            try journal.record(renamed)
            if scenario == "sibling" { try edited.write(to: other) }
            let forward = try XCTUnwrap(renamed.items.first?.undoReceipt)
            let inverse = try await undo(.rename)
            if scenario == "direct" {
                XCTAssertEqual(forward.folderChange?.before, receipt.stamp.shallow)
                XCTAssertEqual(inverse.items.first?.ancestorChanges.count, 1)
            }
            let candidate = try XCTUnwrap(journal.latest)
            XCTAssertEqual(try OperationUndoJournal(fileURL: fileURL).latest, candidate)
            let result = await run(.undo(copy))
            let success = scenario == "direct" || scenario == "nested"
            XCTAssertEqual(result.items.first?.outcome == .completed, success, scenario)
            if let trash = result.items.first?.destination {
                try files.moveItem(at: trash, to: root.appendingPathComponent(UUID().uuidString))
            }
            if !success { XCTAssertEqual(try Data(contentsOf: scenario == "stale" ? leaf : other), edited) }
            try journal.finish(copy, report: result)
        }
    }

    private struct ChangedClone: FileSystemCapabilities {
        let added: Bool
        func volumeIdentifier(for url: URL) throws -> UInt64 { try DarwinFileSystemCapabilities().volumeIdentifier(for: url) }

        func cloneFile(from source: URL, to destination: URL) throws -> Bool {
            let files = FileManager.default
            if try !DarwinFileSystemCapabilities().cloneFile(from: source, to: destination) {
                try files.copyItem(at: source, to: destination)
            }
            // Simulate a writer getting to the visible clone before the engine
            // can enumerate it. Preserve length and mtime of an edited child.
            let leaf = destination.appendingPathComponent(added ? "unrelated" : "a")
            var info = stat()
            guard added || lstat(leaf.path, &info) == 0 else { throw CocoaError(.fileReadUnknown) }
            try Data("edited".utf8).write(to: leaf)
            if !added {
                var times = [info.st_atimespec, info.st_mtimespec]
                guard utimensat(AT_FDCWD, leaf.path, &times, 0) == 0 else { throw CocoaError(.fileWriteUnknown) }
            }
            return true
        }
    }

    func testNativeCloneNeverAdoptsPostPublicationForkFolderOrAttribute() async throws {
        for kind in ["fork", "folder", "xattr"] {
            let source = try folder("source-" + kind), dest = try folder("dest-" + kind)
            let output = dest.appendingPathComponent("out", isDirectory: true)
            let leaf = source.appendingPathComponent("leaf")
            try payload.write(to: leaf)
            try files.createDirectory(at: source.appendingPathComponent("sub"), withIntermediateDirectories: false)
            let other = root.appendingPathComponent("other-" + kind)
            let attribute = kind == "fork" ? "com.apple.ResourceFork" : "org.wscommander.test"
            let target = output.appendingPathComponent(kind == "folder" ? "sub" : "leaf")
            if kind != "xattr" {
                try files.copyItem(at: kind == "folder" ? source.appendingPathComponent("sub") : leaf, to: other)
                XCTAssertEqual(setxattr(other.path, attribute, "outside", 7, 0, 0), 0)
                if kind == "fork" {
                    var info = stat()
                    XCTAssertEqual(lstat(leaf.path, &info), 0)
                    var times = [info.st_atimespec, info.st_mtimespec]
                    XCTAssertEqual(utimensat(AT_FDCWD, other.path, &times, 0), 0)
                }
            }
            let external = StagedEntry.identity(at: other)
            let report = await LocalFileOperations.$beforeClonePublication.withValue({ staged, final in
                var info = stat()
                XCTAssertEqual(lstat(staged.deletingLastPathComponent().path, &info), 0)
                XCTAssertEqual(info.st_mode & 0o7777, 0o700)
                XCTAssertEqual(info.st_uid, geteuid())
                XCTAssertFalse(FileManager.default.fileExists(atPath: final.path))
            }) {
                await LocalFileOperations.$afterClonePublication.withValue({ _ in
                    if kind == "xattr" {
                        XCTAssertEqual(setxattr(target.path, attribute, "outside", 7, 0, 0), 0)
                    } else {
                        XCTAssertEqual(renamex_np(other.path, target.path, UInt32(RENAME_SWAP)), 0)
                    }
                }) { await run(.copyItem(source: source, destination: output)) }
            }
            XCTAssertEqual(report.items.first?.outcome, .completed)
            XCTAssertNil(report.items.first?.undoReceipt)
            try journal.record(report)
            XCTAssertNil(journal.latest)
            XCTAssertEqual(getxattr(target.path, attribute, nil, 0, 0, 0), 7)
            if let external { XCTAssertEqual(StagedEntry.identity(at: target), external) }
            XCTAssertEqual(try files.contentsOfDirectory(atPath: dest.path), ["out"])
        }
    }

    func testNativeCloneRecordsAResourceForkAndRefusesItsLaterEdit() async throws {
        let source = try folder("tree"), dest = try folder("dest")
        let leaf = source.appendingPathComponent("leaf"), output = dest.appendingPathComponent("tree/leaf")
        try payload.write(to: leaf)
        let attr = "com.apple.ResourceFork"
        XCTAssertEqual(setxattr(leaf.path, attr, "original", 8, 0, 0), 0)
        try journal.record(await run(.copy(sources: [source], destinationDirectory: dest)))
        XCTAssertEqual(journal.latest?.kind, .copy)
        XCTAssertEqual(getxattr(output.path, attr, nil, 0, 0, 0), 8)
        XCTAssertEqual(setxattr(output.path, attr, "external", 8, 0, 0), 0)
        try await undo(.copy, succeeds: false)
        XCTAssertEqual(try Data(contentsOf: output), payload)
        XCTAssertEqual(getxattr(output.path, attr, nil, 0, 0, 0), 8)
    }

    func testPrivateClonePublicationRequiresFreeNameAndLiveAuthority() async throws {
        let source = try folder("tree")
        try payload.write(to: source.appendingPathComponent("leaf"))
        for revoke in [true, false] {
            let dest = try folder(UUID().uuidString)
            let output = dest.appendingPathComponent("new")
            let marker = root.appendingPathComponent(UUID().uuidString)
            let unrelated = Data("outside".utf8)
            let authority = OperationAuthority(holds: { !FileManager.default.fileExists(atPath: marker.path) })
            let report = await OperationAuthority.$current.withValue(authority) {
                await LocalFileOperations.$beforeClonePublication.withValue({ _, _ in
                    try? unrelated.write(to: revoke ? marker : output, options: .withoutOverwriting)
                }) { await run(.copyItem(source: source, destination: output)) }
            }
            XCTAssertNotEqual(report.items.first?.outcome, .completed)
            XCTAssertNil(report.items.first?.undoReceipt)
            XCTAssertEqual(try Data(contentsOf: revoke ? marker : output), unrelated)
            XCTAssertEqual(try files.contentsOfDirectory(atPath: dest.path), revoke ? [] : ["new"])
        }
    }

    func testCancelledCloneReportsUnverifiableWorkshopInsteadOfHidingIt() async throws {
        for oversized in [false, true] {
            let source = try folder(UUID().uuidString), dest = try folder(UUID().uuidString)
            let output = dest.appendingPathComponent("out")
            let count = oversized ? 4097 : 1
            for index in 0..<count { try payload.write(to: source.appendingPathComponent("f\(index)")) }
            let attr = "com.example.undo-test"
            let report = await Task {
                await LocalFileOperations.$beforeClonePublication.withValue({ staged, _ in
                    if !oversized {
                        XCTAssertEqual(setxattr(staged.appendingPathComponent("f0").path, attr, "outside", 7, 0, 0), 0)
                    }
                    withUnsafeCurrentTask { $0?.cancel() }
                }) { await self.run(.copyItem(source: source, destination: output)) }
            }.value
            XCTAssertTrue(report.wasCancelled)
            XCTAssertFalse(files.fileExists(atPath: output.path))
            XCTAssertNil(report.items.first?.undoReceipt)
            let workshop = try XCTUnwrap(try files.contentsOfDirectory(at: dest, includingPropertiesForKeys: nil)
                .first { $0.lastPathComponent.hasPrefix(StagedEntry.Workshop.namePrefix) })
            let staged = workshop.appendingPathComponent("payload")
            XCTAssertEqual(try files.contentsOfDirectory(atPath: staged.path).count, count)
            if !oversized { XCTAssertEqual(getxattr(staged.appendingPathComponent("f0").path, attr, nil, 0, 0, 0), 7) }
            guard case .failed(let reason) = report.items.first?.outcome else {
                XCTFail("Cancellation hid the retained clone (oversized=\(oversized))")
                continue
            }
            XCTAssertTrue(reason.contains(dest.appendingPathComponent(workshop.lastPathComponent).appendingPathComponent("payload").path))
        }
    }

    func testPaneCancellationPropagatesRetainedClonePath() async throws {
        let source = try folder("src"), dest = try folder("dest")
        let tail = try file("second"), last = try file("last")
        try payload.write(to: source.appendingPathComponent("leaf"))
        let report = await Task {
            await LocalFileOperations.$beforeClonePublication.withValue({ staged, _ in
                XCTAssertEqual(setxattr(staged.appendingPathComponent("leaf").path, "com.example.undo-test", "edited", 6, 0, 0), 0)
                withUnsafeCurrentTask { $0?.cancel() }
            }) { await self.pane.perform(.copy([.local(source), .local(tail), .local(last)], to: .local(dest))) }
        }.value
        XCTAssertTrue(report.wasCancelled)
        XCTAssertEqual(report.items.map(\.source), [.local(source), .local(tail), .local(last)])
        XCTAssertEqual(report.items.dropFirst().map(\.outcome), [.cancelled, .cancelled])
        XCTAssertTrue(report.items.allSatisfy { $0.undoReceipt == nil })
        let workshop = try XCTUnwrap(try files.contentsOfDirectory(at: dest, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasPrefix(StagedEntry.Workshop.namePrefix) })
        guard case .failed(let reason) = report.items.first?.outcome else {
            return XCTFail("Pane cancellation hid the retained clone")
        }
        XCTAssertTrue(reason.contains(dest.appendingPathComponent(workshop.lastPathComponent).appendingPathComponent("payload").path))
        XCTAssertFalse(files.fileExists(atPath: dest.appendingPathComponent("src").path))
    }

    func testCancelledCloneRechecksEachVersionDuringCleanup() async throws {
        let source = try folder("source"), first = try file("first"), last = try file("last")
        let nested = try folder("source/nested")
        for name in ["leaf", "other"] { try payload.write(to: nested.appendingPathComponent(name)) }
        let sources: [PaneEntryReference] = [.local(first), .local(source), .local(last)]
        for change in ["attribute", "fork", "data", "directory", "none"] {
            let dest = try folder(UUID().uuidString)
            let key = change == "fork" ? "com.apple.ResourceFork" : "org.wscommander.cleanup"
            let target = change == "directory" ? "nested" : "leaf"
            let report = await Task {
                await LocalFileOperations.$beforeClonePublication.withValue({ _, _ in
                    withUnsafeCurrentTask { $0?.cancel() }
                }) {
                    await UndoReceipt.CloneProof.$beforeRemoval.withValue({ parent, name in
                        guard change != "none", name == target else { return }
                        let fd = openat(parent, name, O_NOFOLLOW | (change == "data" ? O_WRONLY : O_RDONLY))
                        guard fd >= 0 else { return XCTFail("Missing staged entry") }
                        defer { close(fd) }
                        if change == "data" {
                            var info = stat()
                            XCTAssertEqual(fstat(fd, &info), 0)
                            XCTAssertEqual(pwrite(fd, "edited", 6, 0), 6)
                            var times = [info.st_atimespec, info.st_mtimespec]
                            XCTAssertEqual(futimens(fd, &times), 0)
                        } else {
                            XCTAssertEqual(fsetxattr(fd, key, "edited", 6, 0, 0), 0)
                        }
                    }) { await self.pane.perform(.copy(sources, to: .local(dest))) }
                }
            }.value
            XCTAssertTrue(report.wasCancelled)
            XCTAssertEqual(report.items.map(\.source), sources)
            XCTAssertEqual(report.items.first?.outcome, .completed)
            XCTAssertEqual(report.items.last?.outcome, .cancelled)
            XCTAssertTrue(report.items.dropFirst().allSatisfy { $0.undoReceipt == nil })
            try journal.record(report)
            XCTAssertEqual(journal.latest?.count, 1)
            XCTAssertEqual(journal.latest?.name, "first")
            let entries = try files.contentsOfDirectory(at: dest, includingPropertiesForKeys: nil)
            if change == "none" {
                XCTAssertEqual(report.items[1].outcome, .cancelled)
                XCTAssertEqual(entries.map(\.lastPathComponent), ["first"])
                continue
            }
            let work = try XCTUnwrap(entries.first { $0.lastPathComponent.hasPrefix(StagedEntry.Workshop.namePrefix) })
            let folder = dest.appendingPathComponent(work.lastPathComponent).appendingPathComponent("payload/nested")
            let retained = change == "directory" ? folder : folder.appendingPathComponent("leaf")
            guard case .failed(let reason) = report.items[1].outcome else { return XCTFail("Missing cleanup failure") }
            XCTAssertTrue(reason.contains(retained.path))
            XCTAssertEqual(try files.contentsOfDirectory(atPath: folder.path), change == "directory" ? [] : ["leaf"])
            if change == "data" {
                XCTAssertEqual(try Data(contentsOf: retained), Data("edited".utf8))
            } else {
                var bytes = [UInt8](repeating: 0, count: 6)
                XCTAssertEqual(getxattr(retained.path, key, &bytes, 6, 0, 0), 6)
                XCTAssertEqual(bytes, Array("edited".utf8))
            }
            XCTAssertEqual(try Data(contentsOf: nested.appendingPathComponent("leaf")), payload)
        }
    }

    func testCancelledCloneReportsAllChangedLeavesIncludingEmptyDirectory() async throws {
        let source = try folder("source"), dest = try folder("dest")
        let leaves = ["one", "two", "three", "four"]
        for name in leaves { try payload.write(to: source.appendingPathComponent(name)) }
        _ = try folder("source/empty")
        let key = "org.wscommander.cleanup"
        let report = await Task {
            await LocalFileOperations.$beforeClonePublication.withValue({ _, _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }) {
                await UndoReceipt.CloneProof.$beforeRemoval.withValue({ parent, name in
                    if name == "empty" {
                        var times = [timespec(tv_sec: 1, tv_nsec: 0), timespec(tv_sec: 2, tv_nsec: 0)]
                        XCTAssertEqual(utimensat(parent, name, &times, AT_SYMLINK_NOFOLLOW), 0)
                    } else if leaves.contains(name) {
                        let fd = openat(parent, name, O_NOFOLLOW | O_RDONLY)
                        defer { close(fd) }
                        XCTAssertEqual(fsetxattr(fd, key, "edited", 6, 0, 0), 0)
                    }
                }) { await self.run(.copy(sources: [source], destinationDirectory: dest)) }
            }
        }.value
        XCTAssertTrue(report.wasCancelled)
        XCTAssertNil(report.items.first?.undoReceipt)
        guard case .failed(let reason) = report.items.first?.outcome else { return XCTFail("Missing recovery paths") }
        let work = try XCTUnwrap(try files.contentsOfDirectory(atPath: dest.path).first)
        let tree = dest.appendingPathComponent(work).appendingPathComponent("payload")
        XCTAssertEqual(try files.contentsOfDirectory(atPath: tree.path).sorted(), (leaves + ["empty"]).sorted())
        for name in leaves + ["empty"] {
            let retained = tree.appendingPathComponent(name)
            XCTAssertTrue(reason.contains(retained.path))
            if name != "empty" { XCTAssertEqual(getxattr(retained.path, key, nil, 0, 0, 0), 6) }
        }
    }

    func testEarlyStagedChangesCannotAuthorizeCleanupOrUndo() async throws {
        let source = try folder("source"), tail = try file("tail")
        let original = source.appendingPathComponent("leaf")
        try payload.write(to: original)
        let fork = "com.apple.ResourceFork", attr = "org.wscommander.early"
        for key in [fork, attr] { XCTAssertEqual(setxattr(original.path, key, "before", 6, 0, 0), 0) }
        for change in [fork, attr, "data"] {
            for cancel in [true, false] {
                let dest = try folder(UUID().uuidString)
                let report = await Task {
                    await LocalFileOperations.$beforeCloneSnapshot.withValue({ staged in
                        let leaf = staged.appendingPathComponent("leaf")
                        if change == "data" {
                            var info = stat()
                            XCTAssertEqual(lstat(leaf.path, &info), 0)
                            let fd = open(leaf.path, O_WRONLY | O_NOFOLLOW)
                            XCTAssertGreaterThanOrEqual(fd, 0)
                            XCTAssertEqual(pwrite(fd, "edited", 6, 0), 6)
                            var times = [info.st_atimespec, info.st_mtimespec]
                            XCTAssertEqual(futimens(fd, &times), 0)
                            close(fd)
                        } else {
                            XCTAssertEqual(setxattr(leaf.path, change, "edited", 6, 0, 0), 0)
                        }
                        if cancel { withUnsafeCurrentTask { $0?.cancel() } }
                    }) {
                        await self.pane.perform(.copy(cancel ? [.local(source), .local(tail)] : [.local(source)], to: .local(dest)))
                    }
                }.value
                XCTAssertEqual(report.wasCancelled, cancel)
                XCTAssertTrue(report.items.allSatisfy { $0.undoReceipt == nil })
                let tree: URL
                if cancel {
                    XCTAssertEqual(report.items.map(\.source), [.local(source), .local(tail)])
                    XCTAssertEqual(report.items.last?.outcome, .cancelled)
                    let entries = try files.contentsOfDirectory(at: dest, includingPropertiesForKeys: nil)
                    let work = try XCTUnwrap(entries.first { $0.lastPathComponent.hasPrefix(StagedEntry.Workshop.namePrefix) })
                    tree = dest.appendingPathComponent(work.lastPathComponent).appendingPathComponent("payload")
                    guard case .failed(let reason) = report.items.first?.outcome else { return XCTFail("Missing recovery path") }
                    XCTAssertTrue(reason.contains(tree.path))
                } else {
                    XCTAssertTrue(report.succeeded)
                    tree = dest.appendingPathComponent("source")
                }
                let leaf = tree.appendingPathComponent("leaf")
                if change == "data" {
                    XCTAssertEqual(try Data(contentsOf: leaf), Data("edited".utf8))
                } else {
                    var value = [UInt8](repeating: 0, count: 6)
                    XCTAssertEqual(getxattr(leaf.path, change, &value, 6, 0, 0), 6)
                    XCTAssertEqual(value, Array("edited".utf8))
                }
                XCTAssertEqual(try Data(contentsOf: original), payload)
            }
        }
    }

    func testPaneCancellationCleansProvenCloneAndReportsOversizedClone() async throws {
        let source = try folder("src"), tail = try file("second")
        for count in [1, 4097] {
            let dest = try folder(UUID().uuidString)
            for i in 0..<count { try payload.write(to: source.appendingPathComponent("f\(i)")) }
            let report = await Task {
                await LocalFileOperations.$beforeClonePublication.withValue({ _, _ in
                    withUnsafeCurrentTask { $0?.cancel() }
                }) { await self.pane.perform(.copy([.local(source), .local(tail)], to: .local(dest))) }
            }.value
            XCTAssertTrue(report.wasCancelled)
            XCTAssertEqual(report.items.map(\.source), [.local(source), .local(tail)])
            XCTAssertEqual(report.items.last?.outcome, .cancelled)
            XCTAssertTrue(report.items.allSatisfy { $0.undoReceipt == nil })
            let entries = try files.contentsOfDirectory(at: dest, includingPropertiesForKeys: nil)
            if count == 1 {
                XCTAssertEqual(report.items.first?.outcome, .cancelled)
                XCTAssertTrue(entries.isEmpty)
            } else {
                guard case .failed(let reason) = report.items.first?.outcome else { return XCTFail("Missing recovery path") }
                let work = try XCTUnwrap(entries.first { $0.lastPathComponent.hasPrefix(StagedEntry.Workshop.namePrefix) })
                let tree = dest.appendingPathComponent(work.lastPathComponent).appendingPathComponent("payload")
                XCTAssertTrue(reason.contains(tree.path))
                XCTAssertEqual(try files.contentsOfDirectory(atPath: tree.path).count, count)
            }
        }
    }

    func testFailedPublicationPreservesAnEditedStagedResourceFork() async throws {
        let source = try folder("tree"), dest = try folder("dest")
        try payload.write(to: source.appendingPathComponent("leaf"))
        let output = dest.appendingPathComponent("out")
        let collision = Data("occupied".utf8)
        let attr = "com.apple.ResourceFork"
        let report = await LocalFileOperations.$beforeClonePublication.withValue({ staged, final in
            XCTAssertEqual(setxattr(staged.appendingPathComponent("leaf").path, attr, "outside", 7, 0, 0), 0)
            try? collision.write(to: final, options: .withoutOverwriting)
        }) { await run(.copyItem(source: source, destination: output)) }
        XCTAssertNotEqual(report.items.first?.outcome, .completed)
        XCTAssertNil(report.items.first?.undoReceipt)
        XCTAssertEqual(try Data(contentsOf: output), collision)
        let entries = try files.contentsOfDirectory(at: dest, includingPropertiesForKeys: nil)
        let workshop = try XCTUnwrap(entries.first { $0.lastPathComponent.hasPrefix(StagedEntry.Workshop.namePrefix) })
        let leaf = workshop.appendingPathComponent("payload/leaf")
        XCTAssertEqual(try Data(contentsOf: leaf), payload)
        XCTAssertEqual(getxattr(leaf.path, attr, nil, 0, 0, 0), 7)
    }

    func testLegacyDirectoryCopyWithoutOwnershipProofIsExcludedAfterReopen() async throws {
        let source = try folder("tree"), dest = try folder("dest")
        try payload.write(to: source.appendingPathComponent("leaf"))
        try journal.record(await run(.rename(source: try file("a"), destination: root.appendingPathComponent("b"))))
        let previous = try XCTUnwrap(journal.latest)
        try journal.record(await run(.copy(sources: [source], destinationDirectory: dest)))
        XCTAssertEqual(journal.latest?.kind, .copy)
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any])
        var records = try XCTUnwrap(document["records"] as? [[String: Any]])
        var items = try XCTUnwrap(records.last?["items"] as? [[String: Any]])
        XCTAssertNotNil(items[0].removeValue(forKey: "ownedTree"))
        records[records.count - 1]["items"] = items
        document["records"] = records
        try JSONSerialization.data(withJSONObject: document).write(to: fileURL, options: .atomic)
        journal = try OperationUndoJournal(fileURL: fileURL)
        XCTAssertEqual(journal.latest, previous)
        XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent("tree/leaf")), payload)
    }

    func testVersionOnePrivateCloneReceiptIsNotReplayed() async throws {
        let source = try folder("source"), dest = try folder("dest")
        try payload.write(to: source.appendingPathComponent("leaf"))
        try journal.record(await run(.copy(sources: [source], destinationDirectory: dest)))
        XCTAssertEqual(journal.latest?.kind, .copy)
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any])
        document["version"] = 1
        try JSONSerialization.data(withJSONObject: document).write(to: fileURL, options: .atomic)
        XCTAssertNil(try OperationUndoJournal(fileURL: fileURL).latest)
        XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent("source/leaf")), payload)
    }

    func testVerifiedNativeCloneSupportsRepeatedChildRenamesAndPrivateRecovery() async throws {
        struct Document: Decodable {
            struct Record: Decodable { let items: [UndoReceipt] }
            let records: [Record]
        }
        let source = try folder("source"), dest = try folder("dest"), recovery = try folder("recovery")
        let original = source.appendingPathComponent("a")
        try payload.write(to: original)
        try Data().write(to: source.appendingPathComponent("empty"))
        try files.createSymbolicLink(atPath: source.appendingPathComponent("link").path, withDestinationPath: "a")
        for key in ["com.apple.ResourceFork", "org.wscommander.test"] {
            XCTAssertEqual(setxattr(original.path, key, "before", 6, 0, 0), 0)
        }
        journal = try OperationUndoJournal(fileURL: fileURL)
        try journal.record(await run(.copy(sources: [source], destinationDirectory: dest)))
        XCTAssertEqual(journal.latest?.kind, .copy)
        let tree = dest.appendingPathComponent("source")
        for (old, new) in [("a", "b"), ("b", "z")] {
            try journal.record(await run(.rename(source: tree.appendingPathComponent(old), destination: tree.appendingPathComponent(new))))
        }
        try await undo(.rename)
        try await undo(.rename)
        let saved = try JSONDecoder().decode(Document.self, from: Data(contentsOf: fileURL))
        let receipt = try XCTUnwrap(saved.records.last?.items.first)
        XCTAssertTrue(receipt.unchanged())
        let target = recovery.appendingPathComponent("copy")
        _ = try UndoReceipt.rename(tree, parent: receipt.parent, expected: receipt.stamp, to: target,
                                   targetParent: XCTUnwrap(UndoReceipt.Identity.parent(of: target)), trash: true)
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("a")), payload)
        XCTAssertEqual(getxattr(target.appendingPathComponent("a").path, "com.apple.ResourceFork", nil, 0, 0, 0), 6)
    }

    func testDirectoryCloneDoesNotAdoptAddedOrEditedChildren() async throws {
        let tree = try folder("source")
        try payload.write(to: tree.appendingPathComponent("a"))
        for added in [true, false] {
            let destination = try folder(UUID().uuidString)
            let service = LocalFileOperations(capabilities: ChangedClone(added: added)).withSettings(.init(cloneEnabled: true))
            let report = await service.perform(.copy(sources: [tree], destinationDirectory: destination),
                                               resolveConflict: { _ in .cancelRemaining }, progress: { _ in })
            XCTAssertEqual(report.items.first?.outcome, .completed)
            let copied = destination.appendingPathComponent("source")
            XCTAssertEqual(try Data(contentsOf: copied.appendingPathComponent(added ? "unrelated" : "a")), Data("edited".utf8))
            try journal.record(report)
            XCTAssertNil(journal.latest)
        }
    }

    func testChecksumRejectionDoesNotDiscardUnprovenCloneChildren() async throws {
        let tree = try folder("source"), destination = try folder("dest")
        try payload.write(to: tree.appendingPathComponent("a"))
        let service = LocalFileOperations(capabilities: ChangedClone(added: true))
            .withSettings(.init(verifyCopiesWithChecksum: true, cloneEnabled: true))
        let report = await service.perform(.copy(sources: [tree], destinationDirectory: destination),
                                           resolveConflict: { _ in .cancelRemaining }, progress: { _ in })
        guard case .failed = report.items.first?.outcome else { return XCTFail("Expected checksum rejection.") }
        try journal.record(report)
        XCTAssertNil(journal.latest)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("source/unrelated")), Data("edited".utf8))
    }

    func testLateDescendantEditRollsBackCopyUndoAndKeepsReceipt() async throws {
        let tree = try folder("tree"), dest = try folder("to")
        try payload.write(to: tree.appendingPathComponent("a"))
        try payload.write(to: tree.appendingPathComponent("z"))
        try journal.record(await run(.copy(sources: [tree], destinationDirectory: dest)))
        let copy = try XCTUnwrap(journal.latest)
        let leaf = dest.appendingPathComponent("tree/a")
        let edited = Data("edited".utf8)
        let report = await UndoReceipt.$afterValidation.withValue({ _, _ in
            try? edited.write(to: leaf)
        }) { await run(.undo(copy)) }
        try journal.finish(copy, report: report)
        XCTAssertNotEqual(report.items.first?.outcome, .completed)
        XCTAssertEqual(try OperationUndoJournal(fileURL: fileURL).latest, copy)
        XCTAssertEqual(try Data(contentsOf: leaf), edited)
        XCTAssertEqual(try Data(contentsOf: tree.appendingPathComponent("a")), payload)
    }

    func testRollbackNeverOverwritesANameReusedAfterRelocation() async throws {
        let tree = try folder("tree"), dest = try folder("to")
        try payload.write(to: tree.appendingPathComponent("a"))
        try journal.record(await run(.move(sources: [tree], destinationDirectory: dest)))
        let transaction = try XCTUnwrap(journal.latest)
        let edited = Data("edited".utf8), other = Data("unrelated".utf8)
        let report = await UndoReceipt.$afterRelocation.withValue({ source, target in
            try? edited.write(to: target.appendingPathComponent("a"))
            try? other.write(to: URL(fileURLWithPath: source.path, isDirectory: false))
        }) { await run(.undo(transaction)) }
        try journal.finish(transaction, report: report)
        guard case .partialOutput(let location, _) = report.items.first?.outcome else {
            return XCTFail("Unrestored output must be reported.")
        }
        XCTAssertEqual(location?.path, tree.path)
        XCTAssertEqual(try Data(contentsOf: tree.appendingPathComponent("a")), edited)
        XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent("tree")), other)
        XCTAssertEqual(try OperationUndoJournal(fileURL: fileURL).latest, transaction)
    }

    func testCopiedTreeSurvivesUndoOfChainsSiblingsAndCaseOnlyRenames() async throws {
        journal = try OperationUndoJournal(fileURL: fileURL, capacity: 8)
        for scenario in ["chain", "siblings", "case", "changed"] {
            let tree = try folder(scenario), dest = try folder(UUID().uuidString)
            for name in ["a", "sibling", "other"] { try payload.write(to: tree.appendingPathComponent(name)) }
            try journal.record(await run(.copy(sources: [tree], destinationDirectory: dest)))
            let output = dest.appendingPathComponent(scenario)
            let pairs = scenario == "case" ? [("a", "A")] :
                [("a", "b"), (scenario == "chain" ? "b" : "sibling", "z")]
            for (from, to) in pairs {
                try journal.record(await run(.rename(source: output.appendingPathComponent(from),
                                                      destination: output.appendingPathComponent(to))))
            }
            for index in pairs.indices {
                try await undo(.rename)
                journal = try OperationUndoJournal(fileURL: fileURL)
                if scenario == "changed", index == 0 {
                    try Data("edited".utf8).write(to: output.appendingPathComponent("sibling"))
                }
            }
            let result = try await undo(.copy, succeeds: scenario != "changed")
            if let trash = result.items.first?.destination {
                try files.moveItem(at: trash, to: root.appendingPathComponent(UUID().uuidString))
            }
            if scenario == "changed" {
                XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent("sibling")), Data("edited".utf8))
            } else {
                XCTAssertFalse(files.fileExists(atPath: output.path), scenario)
            }
        }
    }

    func testCombinedSearchBatchAcrossFoldersDoesNotOfferPartialUndo() async throws {
        let prior = try file("prior")
        try journal.record(await run(.rename(source: prior, destination: root.appendingPathComponent("renamed"))))
        let previous = try XCTUnwrap(journal.latest)
        var items: [FileOperationItemResult] = []
        for name in ["left", "right"] {
            let folder = try folder(name)
            let source = folder.appendingPathComponent("old")
            try payload.write(to: source)
            let report = BatchRenameExecutor().execute(.init(pairs: [.init(source: source, newName: "new")]))
            XCTAssertNotNil(report.items.first?.undoReceipt)
            items += report.items
        }
        try journal.record(BatchRenameReport(items: items, validationIssues: [], wasCancelled: false))
        XCTAssertEqual(journal.latest, previous)
        XCTAssertEqual(try OperationUndoJournal(fileURL: fileURL).latest, previous)
        try await undo(.rename)
        for name in ["left", "right"] {
            XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(name + "/new")), payload)
        }
    }

    func testRolledBackBatchUndoCanRetryAfterRemovingCollisionAndReopening() async throws {
        let a = try file("a"), b = try file("b")
        let second = Data("second".utf8), unrelated = Data("unrelated".utf8)
        try second.write(to: b)
        let plan = BatchRenamePlan(pairs: [.init(source: a, newName: "x"), .init(source: b, newName: "y")])
        try journal.record(BatchRenameExecutor().execute(plan))
        let batch = try XCTUnwrap(journal.latest)
        let report = await UndoReceipt.$afterValidation.withValue({ _, target in
            if target.path == b.path { try? unrelated.write(to: b, options: .withoutOverwriting) }
        }) { await run(.undo(batch)) }
        try journal.finish(batch, report: report)
        XCTAssertEqual(report.items.filter { $0.outcome == .completed }.count, 0)
        XCTAssertEqual(try Data(contentsOf: b), unrelated)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("x")), payload)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("y")), second)
        try files.removeItem(at: b)
        journal = try OperationUndoJournal(fileURL: fileURL)
        XCTAssertEqual(journal.latest?.count, 2)
        try await undo(.batchRename)
        XCTAssertEqual(try Data(contentsOf: a), payload)
        XCTAssertEqual(try Data(contentsOf: b), second)
        XCTAssertNil(journal.latest)
    }

    func testUndoIsUserOnlyAndUnambiguousInBothPresets() throws {
        let registry = try CommandRegistry(definitions: BuiltInCommands.definitions)
        let id = CommandID("edit.undo")
        XCTAssertEqual(AutomationCommandPolicy.policy(for: id), .denied)
        for preset in KeyBindingPreset.allCases {
            let bindings = Dictionary(uniqueKeysWithValues: registry.commands.map { ($0.id, $0.bindings(for: preset)) })
            XCTAssertEqual(bindings[id], [KeyBinding(key: .character("z"), modifiers: .command, scope: .pane)])
            XCTAssertFalse(KeyBindingAnalyzer.conflicts(in: bindings).contains { $0.firstCommand == id || $0.secondCommand == id })
        }
    }
}
