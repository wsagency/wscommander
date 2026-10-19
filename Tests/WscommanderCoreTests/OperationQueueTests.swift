import Foundation
import XCTest
import WscommanderCore

final class OperationQueueTests: XCTestCase {
    func testFIFOAndAggregateProgressIncludesQueuedTotals() async {
        let operations = ControlledOperations()
        let queue = FileOperationQueue(operations: operations)
        let first = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/one")))
        let second = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/two")))
        await waitForCount(1, operations: operations)

        var snapshot = await queue.snapshot()
        XCTAssertEqual(snapshot.progress.totalItems, 2)
        XCTAssertEqual(snapshot.operations.map(\.id), [first, second])
        let startedBeforeRelease = await operations.paths()
        XCTAssertEqual(startedBeforeRelease, [URL(fileURLWithPath: "/one")])

        await operations.emitProgress()
        await eventually { await queue.snapshot().progress.completedItems == 1 }
        snapshot = await queue.snapshot()
        XCTAssertEqual(snapshot.progress.bytesCopied, 10)
        await operations.releaseNext()
        await waitForCount(2, operations: operations)
        let startedAfterFirst = await operations.paths()
        XCTAssertEqual(startedAfterFirst, [URL(fileURLWithPath: "/one"), URL(fileURLWithPath: "/two")])
        await operations.emitProgress()
        await operations.releaseNext()
        await eventually { await queue.snapshot().operations.allSatisfy { $0.state == .completed } }

        snapshot = await queue.snapshot()
        XCTAssertEqual(snapshot.operations.map(\.state), [.completed, .completed])
        XCTAssertEqual(snapshot.progress.completedItems, 2)
        XCTAssertEqual(snapshot.progress.totalItems, 2)
        XCTAssertEqual(snapshot.progress.bytesCopied, 20)
    }

    func testDiscardingCompletedHistoryAlsoRemovesOperationsThatFinishLater() async {
        let operations = ControlledOperations()
        let queue = FileOperationQueue(operations: operations)
        _ = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/one")))
        await waitForCount(1, operations: operations)
        await queue.discardCompletedEntries()
        await operations.releaseNext()
        await eventually { await queue.snapshot().operations.isEmpty }
        let snapshot = await queue.snapshot()
        XCTAssertEqual(snapshot.progress.totalItems, 0)
    }

    func testGlobalPauseBeforeEnqueuePreventsStartAndResumeStartsFIFO() async {
        let operations = ControlledOperations()
        let queue = FileOperationQueue(operations: operations)
        await queue.pause()
        let first = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/one")))
        let second = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/two")))
        let pausedSnapshot = await queue.snapshot()
        XCTAssertEqual(pausedSnapshot.operations.map(\.state), [.queued, .queued])
        let initialPaths = await operations.paths()
        XCTAssertTrue(initialPaths.isEmpty)

        await queue.resume()
        await waitForCount(1, operations: operations)
        let startedFirst = await operations.paths()
        XCTAssertEqual(startedFirst, [URL(fileURLWithPath: "/one")])
        await operations.releaseNext()
        await waitForCount(2, operations: operations)
        await operations.releaseNext()
        await eventually { await queue.snapshot().operations.allSatisfy { $0.state == .completed } }
        let finished = await queue.snapshot()
        XCTAssertEqual(finished.operations.map(\.id), [first, second])
    }

    func testPauseDuringActiveWorkBlocksProgressUntilResume() async {
        let operations = ControlledOperations()
        let queue = FileOperationQueue(operations: operations)
        _ = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/one")))
        await waitForCount(1, operations: operations)
        await queue.pause()
        await operations.emitProgress()

        let paused = await queue.snapshot()
        XCTAssertEqual(paused.operations.first?.state, .paused)
        XCTAssertEqual(paused.progress.completedItems, 0)
        await queue.resume()
        await eventually { await queue.snapshot().progress.completedItems == 1 }
        await operations.releaseNext()
        await eventually { await queue.snapshot().operations.first?.state == .completed }
    }

    func testResumeUnpausesQueuedGateForNextActiveOperation() async {
        let operations = ControlledOperations()
        let queue = FileOperationQueue(operations: operations)
        let first = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/one")))
        await waitForCount(1, operations: operations)
        await queue.pause()
        let second = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/two")))

        await queue.resume()
        await operations.releaseNext()
        await waitForCount(2, operations: operations)
        let startedPaths = await operations.paths()
        XCTAssertEqual(startedPaths, [URL(fileURLWithPath: "/one"), URL(fileURLWithPath: "/two")])
        await operations.emitProgress()
        await eventually { await queue.snapshot().operations.first(where: { $0.id == second })?.progress?.completedItems == 1 }
        await operations.releaseNext()
        await eventually { await queue.snapshot().operations.allSatisfy { $0.state == .completed } }

        let snapshot = await queue.snapshot()
        XCTAssertEqual(snapshot.operations.map(\.id), [first, second])
        XCTAssertEqual(snapshot.operations.map(\.state), [.completed, .completed])
    }

    func testQueuedCancelAndActiveCancelWhilePausedUnblocksQueue() async {
        let operations = ControlledOperations()
        let queue = FileOperationQueue(operations: operations)
        let active = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/one")))
        let queued = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/two")))
        await waitForCount(1, operations: operations)
        let queuedCancelled = await queue.cancel(queued)
        XCTAssertTrue(queuedCancelled)
        await queue.pause()
        let activeCancelled = await queue.cancel(active)
        XCTAssertTrue(activeCancelled)
        await eventually { await queue.snapshot().operations.first(where: { $0.id == active })?.state == .cancelled }

        let snapshot = await queue.snapshot()
        XCTAssertEqual(snapshot.operations.first(where: { $0.id == active })?.report?.wasCancelled, true)
        XCTAssertEqual(snapshot.operations.first(where: { $0.id == queued })?.state, .cancelled)
        let started = await operations.paths()
        XCTAssertEqual(started.count, 1)
    }
    func testWaitUntilFinishedWaitsForAnActivelyCancelledOperation() async {
        let operations = ControlledOperations(ignoreCancellation: true)
        let queue = FileOperationQueue(operations: operations)
        let active = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/one")))
        await waitForCount(1, operations: operations)
        await queue.pause()
        let cancelled = await queue.cancel(active)
        XCTAssertTrue(cancelled)

        let pending = await queue.snapshot()
        XCTAssertEqual(pending.operations.first?.state, .paused)
        let waiter = Task { await queue.waitUntilFinished(active) }
        await operations.releaseNext(outcome: .cancelled)
        await waiter.value

        let finished = await queue.snapshot()
        XCTAssertEqual(finished.operations.first?.state, .cancelled)
    }

    func testFailedAndPartialOutputMapToFailure() async {
        let operations = ControlledOperations()
        let queue = FileOperationQueue(operations: operations)
        let failed = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/failed")))
        let partial = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/partial")))
        await waitForCount(1, operations: operations)
        await operations.releaseNext(outcome: .failed("failed"))
        await waitForCount(2, operations: operations)
        await operations.releaseNext(outcome: .partialOutput(nil, "partial"))
        await eventually { await queue.snapshot().operations.allSatisfy { if case .failed = $0.state { return true }; return false } }
        let snapshot = await queue.snapshot()
        XCTAssertEqual(snapshot.operations.first(where: { $0.id == failed })?.state, .failed("Operation failed"))
        XCTAssertEqual(snapshot.operations.first(where: { $0.id == partial })?.state, .failed("Operation failed"))
    }

    func testLocalFileOperationsCopiesTemporaryFixture() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let sourceDirectory = root.appendingPathComponent("source", isDirectory: true)
        let destinationDirectory = root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = sourceDirectory.appendingPathComponent("fixture.txt")
        let bytes = Data("queue fixture".utf8)
        try bytes.write(to: source)
        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)

        let queue = FileOperationQueue(operations: LocalFileOperations())
        let id = await queue.enqueue(.copy(sources: [source], destinationDirectory: destinationDirectory))
        await eventually { await queue.snapshot().operations.first?.state == .completed }

        let copied = try Data(contentsOf: destinationDirectory.appendingPathComponent(source.lastPathComponent))
        XCTAssertEqual(copied, bytes)
        let snapshot = await queue.snapshot()
        XCTAssertEqual(snapshot.operations.first?.id, id)
    }
}

private func waitForCount(
    _ target: Int,
    operations: ControlledOperations,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    let didReachTarget = await operations.waitForCount(target)
    XCTAssertTrue(didReachTarget, "Timed out waiting for controlled operation count \(target)", file: file, line: line)
}

private func eventually(
    timeout: Duration = .seconds(2),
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
    XCTFail("Timed out waiting for asynchronous condition", file: file, line: line)
}

private actor ControlledOperations: FileOperations {
    private var count = 0
    private var history: [URL] = []
    private var continuation: CheckedContinuation<FileOperationReport, Never>?
    private var progressCallback: (@Sendable (FileOperationProgress) -> Void)?

    private let ignoresCancellation: Bool

    init(ignoreCancellation: Bool = false) {
        ignoresCancellation = ignoreCancellation
    }
    func perform(
        _ operation: FileOperation,
        resolveConflict: @escaping @Sendable (FileConflict) async -> ConflictResolution,
        progress: @escaping @Sendable (FileOperationProgress) -> Void
    ) async -> FileOperationReport {
        count += 1
        if case .createDirectory(let url) = operation { history.append(url) }
        progressCallback = progress
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation = $0 }
        } onCancel: {
            Task { await self.cancelPendingIfAllowed() }
        }
    }

    func paths() -> [URL] { history }

    func waitForCount(_ target: Int) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while count < target && clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(2))
        }
        return count >= target
    }

    func emitProgress() {
        let callback = progressCallback
        Task.detached {
            callback?(FileOperationProgress(completedItems: 1, totalItems: 1, currentPath: "/item", bytesCopied: 10))
        }
    }

    func releaseNext(outcome: FileOperationOutcome = .completed) {
        let pending = continuation
        continuation = nil
        pending?.resume(returning: FileOperationReport(
            items: [FileOperationItemResult(source: nil, destination: nil, outcome: outcome)],
            wasCancelled: outcome == .cancelled
        ))
    }

    private func cancelPendingIfAllowed() {
        guard !ignoresCancellation else { return }
        cancelPending()
    }
    private func cancelPending() {
        guard let pending = continuation else { return }
        continuation = nil
        pending.resume(returning: FileOperationReport(items: [], wasCancelled: true))
    }
}
