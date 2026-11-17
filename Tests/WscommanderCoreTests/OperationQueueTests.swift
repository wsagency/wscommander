import Foundation
import XCTest
import WscommanderCore

final class OperationQueueControlTests: XCTestCase {
    func testPerOperationPauseComposesWithGlobalPause() async {
        let operations = ControlledOperations()
        let queue = FileOperationQueue(operations: operations)
        let first = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/one")))
        await waitForCount(1, operations: operations)
        let didPause = await queue.pause(first)
        XCTAssertTrue(didPause)
        await queue.pause()
        await queue.resume()
        let stillPaused = await queue.snapshot().operations.first?.state
        XCTAssertEqual(stillPaused, .paused)
        let didResume = await queue.resume(first)
        XCTAssertTrue(didResume)
        await eventually { await queue.snapshot().operations.first?.state == .running }
        await operations.releaseNext()
        await eventually { await queue.snapshot().operations.first?.state == .completed }
    }

    func testRemoveQueuedRejectsActiveAndFinishedButRemovesQueuedWithoutRunningIt() async {
        let operations = ControlledOperations()
        let queue = FileOperationQueue(operations: operations)
        let active = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/active")))
        let queued = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/queued")))
        await waitForCount(1, operations: operations)
        let rejectedActiveRemoval = await queue.removeQueued(active)
        XCTAssertFalse(rejectedActiveRemoval)
        let removedQueued = await queue.removeQueued(queued)
        XCTAssertTrue(removedQueued)
        await operations.releaseNext()
        await eventually { await queue.snapshot().operations.first?.state == .completed }
        let rejectedFinishedRemoval = await queue.removeQueued(active)
        XCTAssertFalse(rejectedFinishedRemoval)
        let startedPaths = await operations.paths()
        XCTAssertEqual(startedPaths, [URL(fileURLWithPath: "/active")])
    }

    func testCancelSpecificQueuedOperationLeavesActiveOperationRunning() async {
        let operations = ControlledOperations()
        let queue = FileOperationQueue(operations: operations)
        let active = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/active")))
        let queued = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/queued")))
        await waitForCount(1, operations: operations)
        let didCancel = await queue.cancel(queued)
        XCTAssertTrue(didCancel)
        let activeState = await queue.snapshot().operations.first(where: { $0.id == active })?.state
        let queuedState = await queue.snapshot().operations.first(where: { $0.id == queued })?.state
        XCTAssertEqual(activeState, .running)
        XCTAssertEqual(queuedState, .cancelled)
        await operations.releaseNext()
        await eventually { await queue.snapshot().operations.first(where: { $0.id == active })?.state == .completed }
        let startedPaths = await operations.paths()
        XCTAssertEqual(startedPaths, [URL(fileURLWithPath: "/active")])
    }

    func testAnOperationRefusedAtItsStartEndsCancelledWithoutBeingPerformed() async {
        let operations = ControlledOperations()
        let withdrawn = WithdrawnOperations()
        let queue = FileOperationQueue(operations: operations, onOperationWithdrawn: { withdrawn.add($0) })
        let permitted = PermissionFlag()
        let active = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/active")))
        let refused = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/refused")), id: UUID(), mayStart: { permitted.value })
        let next = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/next")), id: UUID(), mayStart: { true })
        await waitForCount(1, operations: operations)

        // Turned off while the operation waits; the queue asks when it would start it.
        permitted.value = false
        await operations.releaseNext()
        await waitForCount(2, operations: operations)

        let refusedRow = await queue.snapshot().operations.first { $0.id == refused }
        XCTAssertEqual(refusedRow?.state, .cancelled)
        XCTAssertEqual(refusedRow?.report?.wasCancelled, true)
        XCTAssertEqual(withdrawn.ids, [refused])
        let nextState = await queue.snapshot().operations.first { $0.id == next }?.state
        XCTAssertEqual(nextState, .running)
        await operations.releaseNext()
        await queue.waitUntilFinished(next)
        await queue.waitUntilFinished(active)
        let startedPaths = await operations.paths()
        XCTAssertEqual(startedPaths, [URL(fileURLWithPath: "/active"), URL(fileURLWithPath: "/next")])
    }

    func testWithdrawingEndsAQueuedOperationAndLeavesARunningOneAlone() async {
        let operations = ControlledOperations()
        let withdrawn = WithdrawnOperations()
        let queue = FileOperationQueue(operations: operations, onOperationWithdrawn: { withdrawn.add($0) })
        let active = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/active")))
        let queued = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/queued")))
        await waitForCount(1, operations: operations)

        let withdrewActive = await queue.withdrawQueued(active)
        XCTAssertFalse(withdrewActive, "a running operation is not withdrawn")
        let withdrewQueued = await queue.withdrawQueued(queued)
        XCTAssertTrue(withdrewQueued)
        let again = await queue.withdrawQueued(queued)
        XCTAssertFalse(again)

        let activeState = await queue.snapshot().operations.first { $0.id == active }?.state
        let queuedState = await queue.snapshot().operations.first { $0.id == queued }?.state
        XCTAssertEqual(activeState, .running)
        XCTAssertEqual(queuedState, .cancelled)
        XCTAssertEqual(withdrawn.ids, [queued])
        await operations.releaseNext()
        await eventually { await queue.snapshot().operations.first(where: { $0.id == active })?.state == .completed }
        let startedPaths = await operations.paths()
        XCTAssertEqual(startedPaths, [URL(fileURLWithPath: "/active")])
    }

    func testRemovingIndividuallyPausedQueuedHeadRestartsFIFO() async {
        let operations = ControlledOperations()
        let queue = FileOperationQueue(operations: operations)
        let active = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/active")))
        let pausedHead = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/paused-head")))
        let next = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/next")))
        await waitForCount(1, operations: operations)
        let didPause = await queue.pause(pausedHead)
        XCTAssertTrue(didPause)

        await operations.releaseNext()
        await eventually { await queue.snapshot().operations.first(where: { $0.id == active })?.state == .completed }
        let didRemove = await queue.removeQueued(pausedHead)
        XCTAssertTrue(didRemove)

        await waitForCount(2, operations: operations)
        await operations.releaseNext()
        await eventually { await queue.snapshot().operations.first(where: { $0.id == next })?.state == .completed }
        let startedPaths = await operations.paths()
        XCTAssertEqual(startedPaths, [
            URL(fileURLWithPath: "/active"),
            URL(fileURLWithPath: "/next")
        ])
    }
}

final class PaneOperationQueueControlTests: XCTestCase {
    func testRemovingIndividuallyPausedQueuedHeadRestartsFIFO() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let sourceDirectory = root.appendingPathComponent("source", isDirectory: true)
        let destination = root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = sourceDirectory.appendingPathComponent("item")
        try Data("new".utf8).write(to: source)
        try Data("old".utf8).write(to: destination.appendingPathComponent("item"))

        let gate = PaneQueueConflictGate()
        let started = PaneQueueStartedOperations()
        let queue = PaneOperationQueue(
            executor: PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [])),
            resolveConflict: { _ in await gate.resolve() },
            onOperationStarted: { id in Task { await started.record(id) } }
        )
        let active = await queue.enqueue(.copy([.local(source)], to: .local(destination)))
        await gate.waitUntilRequested()
        let pausedHead = await queue.enqueue(.createDirectory(named: "paused-head", in: .local(destination)))
        let next = await queue.enqueue(.createDirectory(named: "next", in: .local(destination)))
        let didPause = await queue.pause(pausedHead)
        XCTAssertTrue(didPause)
        await gate.release(.replace)
        await queue.waitUntilFinished(active)
        let didRemove = await queue.removeQueued(pausedHead)
        XCTAssertTrue(didRemove)

        let didStartNext = await started.waitFor(next)
        XCTAssertTrue(didStartNext, "The next FIFO operation did not start after queued removal")
        guard didStartNext else { return }
        await queue.waitUntilFinished(next)
        let finished = await queue.snapshot().operations.first { $0.id == next }?.state
        XCTAssertEqual(finished, .completed)
        let startedIDs = await started.ids()
        XCTAssertEqual(startedIDs, [active, next])
    }
}

private final class PermissionFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = true
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return flag }
        set { lock.lock(); flag = newValue; lock.unlock() }
    }
}

private final class WithdrawnOperations: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [UUID] = []
    var ids: [UUID] { lock.lock(); defer { lock.unlock() }; return stored }
    func add(_ id: UUID) { lock.lock(); stored.append(id); lock.unlock() }
}

private actor PaneQueueConflictGate {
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

private actor PaneQueueStartedOperations {
    private var started: [UUID] = []
    func record(_ id: UUID) { started.append(id) }
    func ids() -> [UUID] { started }
    func waitFor(_ id: UUID) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while !started.contains(id), clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(2))
        }
        return started.contains(id)
    }
}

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
private final class MutableTransferClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval

    init(_ value: TimeInterval = 0) { self.value = value }
    func now() -> TimeInterval { lock.lock(); defer { lock.unlock() }; return value }
    func advance(to value: TimeInterval) { lock.lock(); self.value = value; lock.unlock() }
}

final class TransferSpeedEstimatorTests: XCTestCase {
    func testCalculatesRateFromByteDeltas() {
        let clock = MutableTransferClock()
        var speed = TransferSpeedEstimator(clock: { clock.now() })
        XCTAssertNil(speed.update(bytesCopied: 0))
        clock.advance(to: 1)
        XCTAssertNil(speed.update(bytesCopied: 1_000))
        clock.advance(to: 2)
        XCTAssertEqual(speed.update(bytesCopied: 3_000), 2_000)
    }

    func testUsesSlidingWindowAndEMA() {
        let clock = MutableTransferClock()
        var speed = TransferSpeedEstimator(window: 2, clock: { clock.now() })
        clock.advance(to: 1)
        _ = speed.update(bytesCopied: 1_000)
        clock.advance(to: 2)
        XCTAssertEqual(speed.update(bytesCopied: 3_000), 2_000)
        clock.advance(to: 3)
        XCTAssertEqual(speed.update(bytesCopied: 5_000), 2_000)
        clock.advance(to: 4.5)
        XCTAssertEqual(speed.update(bytesCopied: 7_000) ?? 0, 1_766.666_666_666_7, accuracy: 0.001)
    }
}

final class OperationAdmissionOrderTests: XCTestCase {
    func testTrashEnqueuedAfterPaneCopyOfItsSourceWaitsForTheCopy() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let sourceDirectory = root.appendingPathComponent("source", isDirectory: true)
        let destination = root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = sourceDirectory.appendingPathComponent("item.txt")
        try Data("copy me first".utf8).write(to: source)

        let admission = OperationAdmissionOrder()
        let paneQueue = PaneOperationQueue(executor: PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [])),
                                           admission: admission)
        let trashQueue = FileOperationQueue(operations: LocalFileOperations(), admission: admission)
        await paneQueue.pause()
        await trashQueue.pause()
        let copy = await paneQueue.enqueue(.copy([.local(source)], to: .local(destination)))
        let trash = await trashQueue.enqueue(.trash(sources: [source]))
        // The later queue resumes first; without a shared order its Trash would run now.
        await trashQueue.resume()
        try await Task.sleep(for: .milliseconds(200))
        let trashStateBeforeCopy = await trashQueue.snapshot().operations.first { $0.id == trash }?.state
        XCTAssertEqual(trashStateBeforeCopy, .queued)
        await paneQueue.resume()

        await paneQueue.waitUntilFinished(copy)
        await trashQueue.waitUntilFinished(trash)
        let copyState = await paneQueue.snapshot().operations.first { $0.id == copy }?.state
        let trashReport = await trashQueue.snapshot().operations.first { $0.id == trash }?.report
        if let trashed = trashReport?.items.first?.destination {
            try? FileManager.default.moveItem(at: trashed, to: root.appendingPathComponent("restored.txt"))
        }
        XCTAssertEqual(copyState, .completed)
        XCTAssertEqual(trashReport?.items.map(\.outcome), [.completed])
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("item.txt"), encoding: .utf8), "copy me first")
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
    }

    func testOperationWaitsForEarlierOperationInOtherQueueAndRemovalUnblocksIt() async {
        let admission = OperationAdmissionOrder()
        let firstOperations = ControlledOperations()
        let secondOperations = ControlledOperations()
        let first = FileOperationQueue(operations: firstOperations, admission: admission)
        let second = FileOperationQueue(operations: secondOperations, admission: admission)
        let running = await first.enqueue(.createDirectory(at: URL(fileURLWithPath: "/running")))
        await waitForCount(1, operations: firstOperations)
        let removable = await first.enqueue(.createDirectory(at: URL(fileURLWithPath: "/removable")))
        let later = await second.enqueue(.createDirectory(at: URL(fileURLWithPath: "/later")))
        let didPause = await first.pause(removable)
        XCTAssertTrue(didPause)
        let laterBlocked = await second.snapshot().operations.first { $0.id == later }?.state
        XCTAssertEqual(laterBlocked, .queued)

        await firstOperations.releaseNext()
        await first.waitUntilFinished(running)
        let didRemove = await first.removeQueued(removable)
        XCTAssertTrue(didRemove)
        await waitForCount(1, operations: secondOperations)
        await secondOperations.releaseNext()
        await second.waitUntilFinished(later)
        let laterState = await second.snapshot().operations.first { $0.id == later }?.state
        XCTAssertEqual(laterState, .completed)
        let firstPaths = await firstOperations.paths()
        XCTAssertEqual(firstPaths, [URL(fileURLWithPath: "/running")])
    }
}

@MainActor
final class SerialPromptQueueTests: XCTestCase {
    func testConcurrentRequestsArePresentedOneAtATimeInRequestOrder() async {
        var presented: [String] = []
        var dismissed: [String] = []
        let prompts = SerialPromptQueue<String, Int>(
            cancellationAnswer: -1,
            present: { presented.append($0.prompt) },
            dismiss: { dismissed.append($0.prompt) }
        )
        let first = Task { await prompts.request("first") }
        let second = Task { await prompts.request("second") }
        await mainActorEventually { prompts.pendingCount == 2 }
        XCTAssertEqual(presented, ["first"])
        XCTAssertEqual(prompts.presented?.prompt, "first")

        prompts.answer(prompts.presented!.id, with: 1)
        XCTAssertEqual(presented, ["first", "second"])
        prompts.answer(prompts.presented!.id, with: 2)
        let firstAnswer = await first.value
        let secondAnswer = await second.value
        XCTAssertEqual(firstAnswer, 1)
        XCTAssertEqual(secondAnswer, 2)
        XCTAssertNil(prompts.presented)
        XCTAssertEqual(prompts.pendingCount, 0)
        XCTAssertEqual(dismissed, [])
    }

    func testCancelAllResumesEveryRequestOnceAndDismissesThePresentedOne() async {
        var dismissed: [String] = []
        let prompts = SerialPromptQueue<String, Int>(
            cancellationAnswer: -1,
            present: { _ in },
            dismiss: { dismissed.append($0.prompt) }
        )
        let first = Task { await prompts.request("first") }
        let second = Task { await prompts.request("second") }
        await mainActorEventually { prompts.pendingCount == 2 }
        let presentedID = prompts.presented!.id

        prompts.cancelAll()
        prompts.answer(presentedID, with: 1)
        prompts.cancelAll()
        let firstAnswer = await first.value
        let secondAnswer = await second.value
        XCTAssertEqual(firstAnswer, -1)
        XCTAssertEqual(secondAnswer, -1)
        XCTAssertEqual(dismissed, ["first"])
        XCTAssertNil(prompts.presented)
    }

    func testCancellingAWaitingTaskLeavesThePresentedRequestAlone() async {
        var presented: [String] = []
        let prompts = SerialPromptQueue<String, Int>(
            cancellationAnswer: -1,
            present: { presented.append($0.prompt) },
            dismiss: { _ in XCTFail("Only a presented request is dismissed") }
        )
        let first = Task { await prompts.request("first") }
        await mainActorEventually { prompts.pendingCount == 1 }
        let waiting = Task { await prompts.request("waiting") }
        await mainActorEventually { prompts.pendingCount == 2 }

        waiting.cancel()
        let waitingAnswer = await waiting.value
        XCTAssertEqual(waitingAnswer, -1)
        await mainActorEventually { prompts.pendingCount == 1 }
        XCTAssertEqual(prompts.presented?.prompt, "first")
        prompts.answer(prompts.presented!.id, with: 7)
        let firstAnswer = await first.value
        XCTAssertEqual(firstAnswer, 7)
        XCTAssertEqual(presented, ["first"])
    }
}

/// Row controls reach a queue only after their operation's enqueue, in the order they were sent.
@MainActor
final class OperationEnqueueSequencerTests: XCTestCase {
    func testDropBeforeEnqueueBeginsKeepsTheOperationOutOfItsQueue() async {
        let operations = RecordingOperations()
        let queue = FileOperationQueue(operations: operations)
        await queue.pause()
        let sequencer = OperationEnqueueSequencer()
        let earlierEnqueue = EnqueueHold()
        sequencer.submit(UUID()) { await earlierEnqueue.hold() }
        let dropped = UUID(), later = UUID()
        sequencer.submit(dropped) { _ = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/dropped")), id: dropped) }
        sequencer.submit(later) { _ = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/later")), id: later) }
        await earlierEnqueue.waitUntilHolding()

        XCTAssertTrue(sequencer.dropUnenqueued(dropped))
        earlierEnqueue.release()
        await sequencer.waitUntilAllEnqueued()
        let queued = await queue.snapshot().operations.map(\.id)
        XCTAssertEqual(queued, [later])
        await queue.resume()
        await queue.waitUntilFinished(later)
        let started = await operations.started
        XCTAssertEqual(started, ["later"])
    }

    func testRemoveDuringAnEnqueueInFlightWaitsForItAndRemovesFromTheQueue() async {
        let operations = RecordingOperations()
        let queue = FileOperationQueue(operations: operations)
        await queue.pause()
        let sequencer = OperationEnqueueSequencer()
        let inFlight = EnqueueHold()
        var events: [String] = []
        let id = UUID()
        sequencer.submit(id) {
            await inFlight.hold()
            _ = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/removable")), id: id)
            events.append("enqueued")
        }
        await inFlight.waitUntilHolding()

        XCTAssertFalse(sequencer.dropUnenqueued(id), "An enqueue that has begun cannot be dropped")
        let removal = sequencer.control(id) {
            events.append("remove")
            return await queue.removeQueued(id)
        }
        await settleMainActor()
        XCTAssertEqual(events, [], "Remove must wait for the enqueue in flight")
        inFlight.release()
        let removed = await removal.value
        XCTAssertTrue(removed)
        XCTAssertEqual(events, ["enqueued", "remove"])
        let queued = await queue.snapshot().operations.map(\.id)
        XCTAssertEqual(queued, [])
        await queue.resume()
        let started = await operations.started
        XCTAssertEqual(started, [])
    }

    func testCancelSentBeforeEnqueueBeginsReachesTheQueuedOperation() async {
        let operations = RecordingOperations()
        let queue = FileOperationQueue(operations: operations)
        await queue.pause()
        let sequencer = OperationEnqueueSequencer()
        let earlierEnqueue = EnqueueHold()
        sequencer.submit(UUID()) { await earlierEnqueue.hold() }
        var events: [String] = []
        let id = UUID()
        sequencer.submit(id) {
            _ = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/cancelled")), id: id)
            events.append("enqueued")
        }
        await earlierEnqueue.waitUntilHolding()

        let cancel = sequencer.control(id) {
            events.append("cancel")
            return await queue.cancel(id)
        }
        await settleMainActor()
        XCTAssertEqual(events, [], "Cancel must wait for the enqueue")
        earlierEnqueue.release()
        let didCancel = await cancel.value
        XCTAssertTrue(didCancel)
        XCTAssertEqual(events, ["enqueued", "cancel"])
        let state = await queue.snapshot().operations.first { $0.id == id }?.state
        XCTAssertEqual(state, .cancelled)
        await queue.resume()
        let started = await operations.started
        XCTAssertEqual(started, [])
    }

    func testPauseThenResumeBeforeEnqueueLeavesTheOperationRunnable() async {
        for timing in ControlTiming.allCases { await assertControls([.pause, .resume], sent: timing, end: .runs) }
    }

    func testResumeThenPauseBeforeEnqueueLeavesTheOperationPaused() async {
        for timing in ControlTiming.allCases { await assertControls([.resume, .pause], sent: timing, end: .staysPaused) }
    }

    func testPauseThenCancelBeforeEnqueueCancelsTheOperation() async {
        for timing in ControlTiming.allCases { await assertControls([.pause, .cancel], sent: timing, end: .cancelled) }
    }

    func testPauseThenRemoveBeforeEnqueueRemovesTheOperation() async {
        for timing in ControlTiming.allCases { await assertControls([.pause, .remove], sent: timing, end: .removed) }
    }

    private enum RowControl: String { case pause, resume, cancel, remove }
    private enum ControlTiming: CaseIterable { case beforeEnqueueBegins, whileEnqueueInFlight }
    private enum ExpectedEnd { case runs, staysPaused, cancelled, removed }

    /// Sends `controls` for operation T while its enqueue is held, then releases it. T's queue and a
    /// second queue share admission order and are paused globally; a later operation L in the second
    /// queue checks that T's final state does not stall other operations.
    private func assertControls(_ controls: [RowControl], sent timing: ControlTiming, end: ExpectedEnd,
                                file: StaticString = #filePath, line: UInt = #line) async {
        let context = "\(controls.map(\.rawValue)) \(timing)"
        let admission = OperationAdmissionOrder()
        let operations = RecordingOperations()
        let queue = FileOperationQueue(operations: operations, admission: admission)
        let otherQueue = FileOperationQueue(operations: operations, admission: admission)
        await queue.pause()
        await otherQueue.pause()
        let sequencer = OperationEnqueueSequencer()
        let hold = EnqueueHold()
        let target = UUID(), later = UUID()
        if timing == .beforeEnqueueBegins { sequencer.submit(UUID()) { await hold.hold() } }
        sequencer.submit(target) {
            if timing == .whileEnqueueInFlight { await hold.hold() }
            _ = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/target")), id: target)
        }
        sequencer.submit(later) { _ = await otherQueue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/later")), id: later) }
        await hold.waitUntilHolding()

        var sent: [String] = []
        var tasks: [Task<Bool, Never>] = []
        for control in controls {
            // As the presenter does: Remove drops an operation whose enqueue has not begun.
            if control == .remove, sequencer.dropUnenqueued(target) { continue }
            tasks.append(sequencer.control(target) {
                sent.append(control.rawValue)
                switch control {
                case .pause: return await queue.pause(target)
                case .resume: return await queue.resume(target)
                case .cancel: return await queue.cancel(target)
                case .remove: return await queue.removeQueued(target)
                }
            })
        }
        await settleMainActor()
        XCTAssertEqual(sent, [], "Controls ran before the enqueue: \(context)", file: file, line: line)
        hold.release()
        await sequencer.waitUntilAllEnqueued()
        for task in tasks { _ = await task.value }
        XCTAssertEqual(sent, tasks.indices.map { controls[$0].rawValue }, "Controls reached the queue out of order: \(context)",
                       file: file, line: line)

        await queue.resume()
        await otherQueue.resume()
        let state = await queue.snapshot().operations.first { $0.id == target }?.state
        switch end {
        case .runs:
            XCTAssertNotEqual(state, .queued, "T stayed paused after Resume: \(context)", file: file, line: line)
        case .staysPaused:
            XCTAssertEqual(state, .queued, "T started after Pause: \(context)", file: file, line: line)
            // Pause holds T's admission slot by design; cancelling T lets L continue.
            _ = await queue.cancel(target)
        case .cancelled:
            XCTAssertEqual(state, .cancelled, context, file: file, line: line)
        case .removed:
            XCTAssertNil(state, context, file: file, line: line)
        }
        guard state != .queued || end == .staysPaused else { return }
        await queue.waitUntilFinished(target)
        await otherQueue.waitUntilFinished(later)
        let started = await operations.started
        XCTAssertEqual(started, end == .runs ? ["target", "later"] : ["later"], context, file: file, line: line)
    }
}

/// Holds an enqueue open until the test releases it.
@MainActor
private final class EnqueueHold {
    private var continuation: CheckedContinuation<Void, Never>?
    private var holdingWaiter: CheckedContinuation<Void, Never>?
    private var isHolding = false

    func hold() async {
        isHolding = true
        holdingWaiter?.resume()
        holdingWaiter = nil
        await withCheckedContinuation { continuation = $0 }
    }

    /// Returns once `hold()` has been entered.
    func waitUntilHolding() async {
        guard !isHolding else { return }
        await withCheckedContinuation { holdingWaiter = $0 }
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}

/// Completes every operation at once and records which ones started.
private actor RecordingOperations: FileOperations {
    private(set) var started: [String] = []

    func perform(
        _ operation: FileOperation,
        resolveConflict: @escaping @Sendable (FileConflict) async -> ConflictResolution,
        progress: @escaping @Sendable (FileOperationProgress) -> Void
    ) async -> FileOperationReport {
        if case .createDirectory(let url) = operation { started.append(url.lastPathComponent) }
        return FileOperationReport(items: [], wasCancelled: false)
    }
}

/// Lets every main-actor task created so far run until it first suspends.
@MainActor
private func settleMainActor() async { await Task { @MainActor in }.value }

@MainActor
private func mainActorEventually(
    _ condition: () -> Bool,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(2)
    while !condition(), clock.now < deadline {
        try? await Task.sleep(for: .milliseconds(2))
    }
    XCTAssertTrue(condition(), "Timed out waiting for main-actor condition", file: file, line: line)
}
