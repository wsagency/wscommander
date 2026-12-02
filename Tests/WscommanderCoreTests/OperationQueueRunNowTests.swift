import Foundation
import XCTest
@testable import WscommanderCore

final class OperationQueueRunNowTests: XCTestCase {
    func testFileOperationQueueRunNowStartsQueuedCreateFolderInParallelWithActiveJob() async {
        let operations = ParallelControlledOperations()
        let queue = FileOperationQueue(operations: operations)
        let active = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/active")))
        let queued = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/new-folder")))
        await waitUntil { await operations.activePaths() == [URL(fileURLWithPath: "/active")] }

        let result = await queue.runNow(queued)
        XCTAssertEqual(result, .started)
        await waitUntil {
            Set(await operations.activePaths()) == [
                URL(fileURLWithPath: "/active"),
                URL(fileURLWithPath: "/new-folder")
            ]
        }

        await operations.finish(path: URL(fileURLWithPath: "/new-folder"))
        await queue.waitUntilFinished(queued)
        let finishedSnapshot = await queue.snapshot()
        XCTAssertEqual(finishedSnapshot.operations.first { $0.id == queued }?.state, .completed)
        XCTAssertEqual(finishedSnapshot.operations.first { $0.id == active }?.state, .running)

        await operations.finish(path: URL(fileURLWithPath: "/active"))
        await queue.waitUntilFinished(active)
        let activeState = await queue.snapshot().operations.first { $0.id == active }?.state
        XCTAssertEqual(activeState, .completed)
    }

    func testPaneOperationQueueRunNowStartsQueuedCreateFolderInParallelWhileQueuePaused() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let sourceDir = root.appendingPathComponent("source", isDirectory: true)
        let destination = root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let source = sourceDir.appendingPathComponent("item.txt")
        try Data("new".utf8).write(to: source)
        try Data("old".utf8).write(to: destination.appendingPathComponent("item.txt"))

        let gate = RunNowConflictGate()
        let queue = PaneOperationQueue(
            executor: PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [])),
            resolveConflict: { _ in await gate.resolve() }
        )
        let activeCopy = await queue.enqueue(.copy([.local(source)], to: .local(destination)))
        await gate.waitUntilRequested()

        await queue.pause()
        let createFolder = await queue.enqueue(.createDirectory(named: "instant-folder", in: .local(destination)))
        let waitingState = await queue.snapshot().operations.first { $0.id == createFolder }?.state
        XCTAssertEqual(waitingState, .queued)

        let runNowResult = await queue.runNow(createFolder)
        XCTAssertEqual(runNowResult, .started)
        await queue.waitUntilFinished(createFolder)

        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("instant-folder").path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
        let folderState = await queue.snapshot().operations.first { $0.id == createFolder }?.state
        XCTAssertEqual(folderState, .completed)

        await gate.release(.replace)
        await queue.resume()
        await queue.waitUntilFinished(activeCopy)
        let copyState = await queue.snapshot().operations.first { $0.id == activeCopy }?.state
        XCTAssertEqual(copyState, .completed)
    }

    func testCrossQueueRunNowStartsDisjointFileAndPaneOperationsInParallel() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let sourceDir = root.appendingPathComponent("source", isDirectory: true)
        let destination = root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let source = sourceDir.appendingPathComponent("item.txt")
        try Data("new".utf8).write(to: source)
        try Data("old".utf8).write(to: destination.appendingPathComponent("item.txt"))

        let admission = OperationAdmissionOrder()
        let gate = RunNowConflictGate()
        let paneQueue = PaneOperationQueue(
            executor: PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [])),
            resolveConflict: { _ in await gate.resolve() },
            admission: admission
        )
        let fileQueue = FileOperationQueue(operations: LocalFileOperations(), admission: admission)

        let activeCopy = await paneQueue.enqueue(.copy([.local(source)], to: .local(destination)))
        await gate.waitUntilRequested()

        let folderURL = destination.appendingPathComponent("parallel-file-folder", isDirectory: true)
        let createFolder = await fileQueue.enqueue(.createDirectory(at: folderURL))
        let queuedState = await fileQueue.snapshot().operations.first { $0.id == createFolder }?.state
        XCTAssertEqual(queuedState, .queued)

        let result = await fileQueue.runNow(createFolder)
        XCTAssertEqual(result, .started)
        await fileQueue.waitUntilFinished(createFolder)

        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: folderURL.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)

        await gate.release(.replace)
        await paneQueue.waitUntilFinished(activeCopy)
    }

    func testRunNowRejectsOverlappingTargetPathAndKeepsQueuedOrder() async {
        let operations = ParallelControlledOperations()
        let queue = FileOperationQueue(operations: operations)
        let first = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/shared")))
        let overlapping = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/shared/nested")))
        let disjoint = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/other")))
        await waitUntil { await operations.activePaths() == [URL(fileURLWithPath: "/shared")] }

        let overlapResult = await queue.runNow(overlapping)
        XCTAssertEqual(overlapResult, .overlap)
        let overlappingState = await queue.snapshot().operations.first { $0.id == overlapping }?.state
        XCTAssertEqual(overlappingState, .queued)

        let disjointResult = await queue.runNow(disjoint)
        XCTAssertEqual(disjointResult, .started)
        await waitUntil {
            Set(await operations.activePaths()) == [
                URL(fileURLWithPath: "/shared"),
                URL(fileURLWithPath: "/other")
            ]
        }
        await operations.finish(path: URL(fileURLWithPath: "/other"))
        await queue.waitUntilFinished(disjoint)

        // Running the tail in parallel leaves the overlapping operation queued in FIFO order until /shared finishes.
        let stillQueued = await queue.snapshot().operations.first { $0.id == overlapping }?.state
        XCTAssertEqual(stillQueued, .queued)
        await operations.finish(path: URL(fileURLWithPath: "/shared"))
        await queue.waitUntilFinished(first)
        await waitUntil { await operations.activePaths() == [URL(fileURLWithPath: "/shared/nested")] }
        await operations.finish(path: URL(fileURLWithPath: "/shared/nested"))
        await queue.waitUntilFinished(overlapping)
        let finalState = await queue.snapshot().operations.first { $0.id == overlapping }?.state
        XCTAssertEqual(finalState, .completed)
    }

    func testParallelOperationSupportsIndividualPauseResumeCancelAndGlobalPause() async {
        let operations = ParallelControlledOperations()
        let queue = FileOperationQueue(operations: operations)
        let first = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/one")))
        let second = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/two")))
        let third = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/three")))
        await waitUntil { await operations.activePaths() == [URL(fileURLWithPath: "/one")] }

        let runSecond = await queue.runNow(second)
        let runThird = await queue.runNow(third)
        XCTAssertEqual(runSecond, .started)
        XCTAssertEqual(runThird, .started)
        await waitUntil {
            Set(await operations.activePaths()) == [
                URL(fileURLWithPath: "/one"),
                URL(fileURLWithPath: "/two"),
                URL(fileURLWithPath: "/three")
            ]
        }

        let didPauseTwo = await queue.pause(second)
        XCTAssertTrue(didPauseTwo)
        let pausedTwo = await queue.snapshot().operations.first { $0.id == second }?.state
        XCTAssertEqual(pausedTwo, .paused)

        let didResumeTwo = await queue.resume(second)
        XCTAssertTrue(didResumeTwo)
        let resumedTwo = await queue.snapshot().operations.first { $0.id == second }?.state
        XCTAssertEqual(resumedTwo, .running)

        await queue.pause()
        let snapshotPaused = await queue.snapshot()
        XCTAssertEqual(snapshotPaused.operations.map(\.state), [.paused, .paused, .paused])

        await queue.resume()
        let snapshotResumed = await queue.snapshot()
        XCTAssertEqual(snapshotResumed.operations.map(\.state), [.running, .running, .running])

        let didCancelTwo = await queue.cancel(second)
        XCTAssertTrue(didCancelTwo)
        await queue.waitUntilFinished(second)
        let cancelledTwoState = await queue.snapshot().operations.first { $0.id == second }?.state
        XCTAssertEqual(cancelledTwoState, .cancelled)

        await operations.finish(path: URL(fileURLWithPath: "/one"))
        await operations.finish(path: URL(fileURLWithPath: "/three"))
        await queue.waitUntilFinished(first)
        await queue.waitUntilFinished(third)
        let finalSnapshot = await queue.snapshot()
        XCTAssertEqual(finalSnapshot.operations.first { $0.id == first }?.state, .completed)
        XCTAssertEqual(finalSnapshot.operations.first { $0.id == third }?.state, .completed)
    }
}

private actor ParallelControlledOperations: FileOperations {
    private var active: [URL: CheckedContinuation<FileOperationReport, Never>] = [:]

    func perform(
        _ operation: FileOperation,
        resolveConflict: @escaping @Sendable (FileConflict) async -> ConflictResolution,
        progress: @escaping @Sendable (FileOperationProgress) -> Void
    ) async -> FileOperationReport {
        guard case .createDirectory(let url) = operation else {
            return FileOperationReport(items: [], wasCancelled: false)
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                active[url] = continuation
            }
        } onCancel: {
            Task { await self.cancel(path: url) }
        }
    }

    func activePaths() -> [URL] { Array(active.keys) }

    func finish(path: URL, outcome: FileOperationOutcome = .completed) {
        guard let continuation = active.removeValue(forKey: path) else { return }
        continuation.resume(returning: FileOperationReport(
            items: [FileOperationItemResult(source: nil, destination: path, outcome: outcome)],
            wasCancelled: outcome == .cancelled
        ))
    }

    private func cancel(path: URL) {
        guard let continuation = active.removeValue(forKey: path) else { return }
        continuation.resume(returning: FileOperationReport(items: [], wasCancelled: true))
    }
}

private actor RunNowConflictGate {
    private var continuation: CheckedContinuation<ConflictResolution, Never>?
    private var requested = false

    func resolve() async -> ConflictResolution {
        requested = true
        return await withCheckedContinuation { continuation = $0 }
    }

    func waitUntilRequested() async {
        while !requested { try? await Task.sleep(for: .milliseconds(2)) }
    }

    func release(_ resolution: ConflictResolution) {
        continuation?.resume(returning: resolution)
        continuation = nil
    }
}

private func waitUntil(
    timeout: Duration = .seconds(3),
    condition: @escaping @Sendable () async -> Bool,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while clock.now < deadline {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(2))
    }
    XCTFail("Timed out waiting for parallel condition", file: file, line: line)
}
