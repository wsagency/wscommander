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
