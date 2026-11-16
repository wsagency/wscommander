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

/// Row controls reach a queue only after their operation's enqueue, so they cannot be lost before it.
@MainActor
final class OperationEnqueueSequencerTests: XCTestCase {
    func testRemoveBeforeEnqueueDropsTheOperationSoItNeverRuns() async {
        let operations = ControlledOperations()
        let queue = FileOperationQueue(operations: operations)
        await queue.pause()
        let sequencer = OperationEnqueueSequencer()
        let earlierEnqueue = EnqueueHold()
        sequencer.submit(UUID()) { await earlierEnqueue.hold() }
        let removable = UUID(), later = UUID()
        sequencer.submit(removable) { _ = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/removable")), id: removable) }
        sequencer.submit(later) { _ = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/later")), id: later) }
        await mainActorEventually { earlierEnqueue.isHolding }

        let removed = await sequencer.removeQueued(removable) { await queue.removeQueued($0) }
        earlierEnqueue.release()
        await sequencer.waitUntilAllEnqueued()
        XCTAssertTrue(removed)
        let queued = await queue.snapshot().operations.map(\.id)
        XCTAssertEqual(queued, [later])
        await queue.resume()
        await waitForCount(1, operations: operations)
        let started = await operations.paths()
        XCTAssertEqual(started, [URL(fileURLWithPath: "/later")])
        for id in [removable, later] { await queue.cancel(id) }
    }

    func testRemoveDuringAnEnqueueInFlightWaitsForItAndRemovesFromTheQueue() async {
        let operations = ControlledOperations()
        let queue = FileOperationQueue(operations: operations)
        await queue.pause()
        let sequencer = OperationEnqueueSequencer()
        let inFlight = EnqueueHold()
        let id = UUID()
        sequencer.submit(id) {
            await inFlight.hold()
            _ = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/removable")), id: id)
        }
        await mainActorEventually { inFlight.isHolding }

        let removal = Task { await sequencer.removeQueued(id) { await queue.removeQueued($0) } }
        inFlight.release()
        let removed = await removal.value
        XCTAssertTrue(removed)
        let queued = await queue.snapshot().operations.map(\.id)
        XCTAssertEqual(queued, [])
        await queue.resume()
        let started = await operations.paths()
        XCTAssertEqual(started, [])
        await queue.cancel(id)
    }

    func testControlIssuedBeforeEnqueueReachesTheQueuedOperation() async {
        let operations = ControlledOperations()
        let queue = FileOperationQueue(operations: operations)
        await queue.pause()
        let sequencer = OperationEnqueueSequencer()
        let earlierEnqueue = EnqueueHold()
        sequencer.submit(UUID()) { await earlierEnqueue.hold() }
        let id = UUID()
        sequencer.submit(id) { _ = await queue.enqueue(.createDirectory(at: URL(fileURLWithPath: "/cancelled")), id: id) }
        await mainActorEventually { earlierEnqueue.isHolding }

        let cancel = Task { () -> Bool in
            await sequencer.waitUntilEnqueued(id)
            return await queue.cancel(id)
        }
        earlierEnqueue.release()
        let didCancel = await cancel.value
        XCTAssertTrue(didCancel)
        let state = await queue.snapshot().operations.first { $0.id == id }?.state
        XCTAssertEqual(state, .cancelled)
        await queue.resume()
        let started = await operations.paths()
        XCTAssertEqual(started, [])
        await queue.cancel(id)
    }
}

/// Holds an enqueue open until the test releases it.
@MainActor
private final class EnqueueHold {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var isHolding = false

    func hold() async {
        isHolding = true
        await withCheckedContinuation { continuation = $0 }
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}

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
