import Foundation

public enum FileOperationQueueState: Sendable, Equatable {
    case queued, running, paused, completed, failed(String), cancelled
}

/// Estimates an operation's byte rate from progress samples in a recent time window.
public struct TransferSpeedEstimator: Sendable {
    private struct Sample: Sendable {
        let time: TimeInterval
        let bytes: Int64
    }
    private let clock: @Sendable () -> TimeInterval
    private let window: TimeInterval
    private var samples: [Sample] = []
    private var previousBytes: Int64 = 0
    private var speed: Double?

    public init(window: TimeInterval = 2, clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.window = max(0.1, window)
        self.clock = clock
    }

    @discardableResult
    public mutating func update(bytesCopied: Int64) -> Double? {
        let time = clock()
        guard bytesCopied > previousBytes else { return speed }
        samples.append(Sample(time: time, bytes: bytesCopied))
        previousBytes = bytesCopied
        while samples.count > 1 && time - samples[0].time > window { samples.removeFirst() }
        guard let first = samples.first, let last = samples.last, last.time > first.time else { return speed }
        let instant = Double(last.bytes - first.bytes) / (last.time - first.time)
        speed = speed.map { $0 * 0.65 + instant * 0.35 } ?? instant
        return speed
    }
}

public struct QueuedFileOperationSnapshot: Sendable, Identifiable {
    public let id: UUID
    public let operation: FileOperation
    public let state: FileOperationQueueState
    public let progress: FileOperationProgress?
    public let report: FileOperationReport?
    public let speedBytesPerSecond: Double?
}

public struct FileOperationQueueSnapshot: Sendable {
    public let operations: [QueuedFileOperationSnapshot]
    public let progress: FileOperationProgress
}

/// One start order shared by several serial queues. A confirmed interactive rename can run
/// alongside their head when the paths and remote profiles are disjoint.
public final class OperationAdmissionOrder: @unchecked Sendable {
    private let lock = NSLock()
    private var order: [UUID] = []
    private var active: (id: UUID, scope: AdmittedOperation.Scope)?
    private var interactiveRename: (id: UUID, access: AdmittedOperation.RenameAccess)?
    private var observers: [@Sendable () -> Void] = []
    private var frozen = false

    public init() {}

    /// Stops both queues from admitting new work while the app drains and cancels pending entries.
    public func freeze() { lock.withLock { frozen = true } }

    func register(_ id: UUID) {
        lock.lock()
        order.append(id)
        lock.unlock()
    }

    func mayStart(_ id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !frozen && order.first == id
    }

    func start(_ id: UUID, operation: AdmittedOperation) -> Bool {
        // Filesystem probes can block (for example on a mounted volume). Run them outside
        // the lock, then check and record admission together before beginning any writes.
        let scope = operation.scope
        return lock.withLock {
            guard !frozen, order.first == id, active == nil else { return false }
            if let interactiveRename, scope.conflict(with: interactiveRename.access) != nil { return false }
            active = (id, scope)
            return true
        }
    }

    func beginInteractiveRename(_ id: UUID, source: PaneEntryReference, name: String) throws {
        let access = AdmittedOperation.RenameAccess(source: source, newName: name)
        try lock.withLock {
            guard !frozen else { throw CancellationError() }
            guard interactiveRename == nil else { throw InteractiveRenameError.renameInProgress }
            if let conflict = active?.scope.conflict(with: access) { throw conflict }
            interactiveRename = (id, access)
        }
    }

    /// Releases an operation's place; the participating queues re-check their head.
    func release(_ id: UUID) {
        lock.lock()
        let wasRegistered = order.contains(id) || interactiveRename?.id == id
        if active?.id == id { active = nil }
        if interactiveRename?.id == id { interactiveRename = nil }
        order.removeAll { $0 == id }
        let observers = self.observers
        lock.unlock()
        guard wasRegistered else { return }
        observers.forEach { $0() }
    }

    func observe(_ observer: @escaping @Sendable () -> Void) {
        lock.lock()
        observers.append(observer)
        lock.unlock()
    }
}

/// Presents prompts one at a time in request order. Every request is resumed exactly once:
/// with its answer, or with the cancellation answer when it is cancelled.
@MainActor
public final class SerialPromptQueue<Prompt, Answer: Sendable> {
    public struct Request {
        public let id: UUID
        public let prompt: Prompt
    }

    private var waiting: [(request: Request, continuation: CheckedContinuation<Answer, Never>)] = []
    public private(set) var presented: Request?
    private let cancellationAnswer: Answer
    private let present: (Request) -> Void
    private let dismiss: (Request) -> Void

    /// `present` shows a request; `dismiss` hides a presented request that was cancelled.
    public init(cancellationAnswer: Answer, present: @escaping (Request) -> Void, dismiss: @escaping (Request) -> Void) {
        self.cancellationAnswer = cancellationAnswer
        self.present = present
        self.dismiss = dismiss
    }

    public var pendingCount: Int { waiting.count }

    /// Waits for this prompt's answer; a cancelled task receives the cancellation answer.
    public func request(_ prompt: Prompt) async -> Answer {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: cancellationAnswer)
                    return
                }
                waiting.append((Request(id: id, prompt: prompt), continuation))
                presentNextIfIdle()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(id) }
        }
    }

    /// Records the answer to a request and presents the next one.
    public func answer(_ id: UUID, with answer: Answer) {
        guard let index = waiting.firstIndex(where: { $0.request.id == id }) else { return }
        let entry = waiting.remove(at: index)
        if presented?.id == id { presented = nil }
        entry.continuation.resume(returning: answer)
        presentNextIfIdle()
    }

    public func cancel(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.request.id == id }) else { return }
        let entry = waiting.remove(at: index)
        if presented?.id == id {
            presented = nil
            dismiss(entry.request)
        }
        entry.continuation.resume(returning: cancellationAnswer)
        presentNextIfIdle()
    }

    /// Cancels every waiting request, including the presented one.
    public func cancelAll() {
        let entries = waiting
        waiting.removeAll()
        if let shown = presented {
            presented = nil
            dismiss(shown)
        }
        entries.forEach { $0.continuation.resume(returning: cancellationAnswer) }
    }

    private func presentNextIfIdle() {
        guard presented == nil, let next = waiting.first else { return }
        presented = next.request
        present(next.request)
    }
}

/// Sends operations to their queues one at a time, in submission order. Row controls go through
/// it too, so a control can never reach a queue ahead of its operation's enqueue and be lost.
@MainActor
public final class OperationEnqueueSequencer {
    private var tail: (id: UUID, task: Task<Void, Never>)?
    private var enqueues: [UUID: Task<Void, Never>] = [:]
    /// Submissions whose enqueue has not begun; dropping one of these skips its enqueue.
    private var unstarted: Set<UUID> = []
    /// The latest control sent for each operation; the next control for it waits for this one.
    private var controls: [UUID: (token: UUID, task: Task<Bool, Never>)] = [:]

    public init() {}

    /// Runs `enqueue` once every earlier submission's enqueue has finished, unless the
    /// operation was dropped first.
    public func submit(_ id: UUID, enqueue: @escaping @MainActor () async -> Void) {
        let previous = tail?.task
        unstarted.insert(id)
        let task = Task { @MainActor [weak self] in
            await previous?.value
            if self?.unstarted.remove(id) != nil { await enqueue() }
            self?.enqueues[id] = nil
            if self?.tail?.id == id { self?.tail = nil }
        }
        enqueues[id] = task
        tail = (id, task)
    }

    /// Waits for every submission made so far.
    public func waitUntilAllEnqueued() async { await tail?.task.value }

    /// Drops an operation whose enqueue has not begun, so it never reaches its queue. Returns
    /// false once the enqueue has begun; remove the operation from its queue with `control` then.
    public func dropUnenqueued(_ id: UUID) -> Bool { unstarted.remove(id) != nil }

    /// Sends a row control (Pause, Resume, Cancel or Remove) for one operation. `send` runs once
    /// the operation's enqueue has finished or been skipped and every control sent earlier for
    /// that operation has finished, so its queue sees controls in the order the user gave them.
    /// `send` returns whether the queue accepted the control; the task returns that result.
    @discardableResult
    public func control(_ id: UUID, _ send: @escaping @MainActor () async -> Bool) -> Task<Bool, Never> {
        let previous = controls[id]?.task
        let enqueue = enqueues[id]
        let token = UUID()
        let task = Task { @MainActor [weak self] in
            // Only this control waits on `previous`, so controls resume one at a time, in order.
            if let previous { _ = await previous.value } else { await enqueue?.value }
            let accepted = await send()
            if self?.controls[id]?.token == token { self?.controls[id] = nil }
            return accepted
        }
        controls[id] = (token, task)
        return task
    }
}

/// Serial FIFO executor. Progress callbacks are held at their natural item/chunk boundary while paused.
public actor FileOperationQueue {
    private struct Entry: Sendable {
        let id: UUID
        let operation: FileOperation
        var state: FileOperationQueueState = .queued
        var individuallyPaused = false
        var report: FileOperationReport?
        var task: Task<Void, Never>?
        let gate: ProgressGate
        var speedEstimator = TransferSpeedEstimator()
        /// See `enqueue(_:id:mayStart:authority:)`.
        let mayStart: (@Sendable () -> Bool)?
        let authority: OperationAuthority?

        init(id: UUID, operation: FileOperation, paused: Bool, clock: @escaping @Sendable () -> TimeInterval,
             mayStart: (@Sendable () -> Bool)?, authority: OperationAuthority?) {
            self.id = id
            self.mayStart = mayStart
            self.authority = authority ?? mayStart.map(OperationAuthority.init(holds:))
            self.speedEstimator = TransferSpeedEstimator(clock: clock)
            self.operation = operation
            self.gate = ProgressGate(paused: paused, initialProgress: FileOperationProgress(
                completedItems: 0,
                totalItems: operation.itemCount,
                currentPath: nil,
                bytesCopied: 0
            ))
        }
    }

    private var entries: [Entry] = []
    private let operations: any FileOperations
    private let resolveConflict: @Sendable (FileConflict) async -> ConflictResolution
    private var typedQueue: PaneOperationQueue?
    private var activeID: UUID?
    private var isPaused = false
    private var discardCompletedWhenFinished = false
    private var terminalWaiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]
    private let clock: @Sendable () -> TimeInterval
    private let admission: OperationAdmissionOrder?
    private var observesAdmission = false
    private let onOperationWithdrawn: @Sendable (UUID) -> Void

    /// Queues sharing an `admission` order start their operations in combined enqueue order.
    /// `onOperationWithdrawn` is called, before the queue starts anything else, for an operation
    /// that ended without being performed because it was withdrawn or refused at its start.
    public init(
        operations: any FileOperations,
        resolveConflict: @escaping @Sendable (FileConflict) async -> ConflictResolution = { _ in .cancelRemaining },
        clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        admission: OperationAdmissionOrder? = nil,
        onOperationWithdrawn: @escaping @Sendable (UUID) -> Void = { _ in }
    ) {
        self.operations = operations
        self.resolveConflict = resolveConflict
        self.clock = clock
        self.admission = admission
        self.typedQueue = nil
        self.onOperationWithdrawn = onOperationWithdrawn
    }

    public init(
        paneOperations: PaneFileOperations,
        resolveConflict: @escaping PaneFileOperations.ConflictResolver = { _ in .cancelRemaining },
        confirmUnconfirmedName: @escaping PaneFileOperations.UnconfirmedNameConfirmation = { _ in false },
        clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        onOperationStarted: @escaping @Sendable (UUID) -> Void = { _ in },
        admission: OperationAdmissionOrder? = nil
    ) {
        self.operations = LocalFileOperations()
        self.resolveConflict = { _ in .cancelRemaining }
        self.clock = clock
        self.admission = nil
        self.onOperationWithdrawn = { _ in }
        self.typedQueue = PaneOperationQueue(executor: paneOperations, resolveConflict: resolveConflict,
                                             confirmUnconfirmedName: confirmUnconfirmedName, clock: clock, onOperationStarted: onOperationStarted,
                                             admission: admission)
    }

    @discardableResult
    public func enqueue(_ operation: FileOperation) -> UUID {
        enqueue(operation, id: UUID())
    }

    /// Enqueues with a caller-provided ID that must be unique among retained entries.
    /// `mayStart` is asked immediately before the operation starts, however long it waited: an
    /// operation it refuses ends as cancelled without being performed. Automation API operations
    /// pass the check of the switches they were allowed under, which the user may turn off meanwhile.
    /// `authority` is what the operation may still do once it runs (`OperationAuthority`): it is
    /// asked before each item, so a Trash request stops when its permission is turned off.
    @discardableResult
    public func enqueue(_ operation: FileOperation, id: UUID, mayStart: (@Sendable () -> Bool)? = nil,
                        authority: OperationAuthority? = nil) -> UUID {
        if let admission {
            if !observesAdmission {
                observesAdmission = true
                admission.observe { [weak self] in Task { await self?.startNextIfPossible() } }
            }
            admission.register(id)
        }
        entries.append(Entry(id: id, operation: operation, paused: isPaused, clock: clock, mayStart: mayStart, authority: authority))
        startNextIfPossible()
        return id
    }

    @discardableResult
    public func enqueue(_ operation: PaneOperation) async -> UUID {
        guard let typedQueue else { preconditionFailure("Initialize with paneOperations before enqueuing a PaneOperation") }
        return await typedQueue.enqueue(operation)
    }
    @discardableResult
    public func enqueue(_ operation: PaneOperation, id: UUID, mayStart: (@Sendable () -> Bool)? = nil,
                        authority: OperationAuthority? = nil) async -> UUID {
        guard let typedQueue else { preconditionFailure("Initialize with paneOperations before enqueuing a PaneOperation") }
        return await typedQueue.enqueue(operation, id: id, mayStart: mayStart, authority: authority)
    }
    public func paneSnapshot() async -> PaneOperationQueueSnapshot? { await typedQueue?.snapshot() }
    public func updatePaneExecutor(_ executor: PaneFileOperations) async { await typedQueue?.updateExecutor(executor) }
    public func discardPaneCompletedEntries() async { await typedQueue?.discardCompletedEntries() }
    public func discardPaneCompletedEntry(_ id: UUID) async { await typedQueue?.discardCompletedEntry(id) }

    public func snapshot() -> FileOperationQueueSnapshot {
        let observed = entries.indices.map { index in
            let progress = entries[index].gate.latestProgress()
            let speed = entries[index].speedEstimator.update(bytesCopied: progress.bytesCopied)
            return (entries[index], progress, speed)
        }
        let snapshots = observed.map { entry, progress, speed in
            QueuedFileOperationSnapshot(id: entry.id, operation: entry.operation, state: entry.state,
                                        progress: progress, report: entry.report, speedBytesPerSecond: speed)
        }
        let progresses = observed.map { $0.1 }
        let total = progresses.reduce(0) { $0 + $1.totalItems }
        let complete = progresses.reduce(0) { $0 + $1.completedItems }
        let bytes = progresses.reduce(Int64(0)) { $0 + $1.bytesCopied }
        let currentPath = observed.first(where: { $0.0.id == activeID })?.1.currentPath
        return FileOperationQueueSnapshot(operations: snapshots, progress: FileOperationProgress(
            completedItems: complete,
            totalItems: total,
            currentPath: currentPath,
            bytesCopied: bytes
        ))
    }
    /// Drops terminal history after the UI has delivered operation completions.
    public func discardCompletedEntries() {
        discardCompletedWhenFinished = true
        entries.removeAll { Self.isTerminal($0.state) }
    }
    public func waitUntilFinished(_ id: UUID) async {
        if let typedQueue, await typedQueue.snapshot().operations.contains(where: { $0.id == id }) {
            await typedQueue.waitUntilFinished(id)
            return
        }
        guard let entry = entries.first(where: { $0.id == id }), !Self.isTerminal(entry.state) else { return }
        await withCheckedContinuation { continuation in terminalWaiters[id, default: []].append(continuation) }
    }

    /// Pauses the whole FIFO queue. Per-operation pauses remain in force when resumed.
    public func pause() async {
        if let typedQueue { await typedQueue.pause(); return }
        guard !isPaused else { return }
        isPaused = true
        guard let id = activeID, let i = entries.firstIndex(where: { $0.id == id }), entries[i].state == .running else { return }
        entries[i].state = .paused
        entries[i].gate.pause()
    }

    /// Resumes the whole FIFO queue without clearing per-operation pauses.
    public func resume() async {
        if let typedQueue { await typedQueue.resume(); return }
        guard isPaused else { return }
        isPaused = false
        for i in entries.indices where !entries[i].individuallyPaused { entries[i].gate.resume() }
        if let id = activeID, let i = entries.firstIndex(where: { $0.id == id }),
           entries[i].state == .paused, !entries[i].individuallyPaused {
            entries[i].state = .running
        }
        startNextIfPossible()
    }

    /// Pauses one retained operation; a queued operation starts paused when it reaches the head.
    public func pause(_ id: UUID) async -> Bool {
        if let typedQueue { return await typedQueue.pause(id) }
        guard let i = entries.firstIndex(where: { $0.id == id }),
              entries[i].state == .queued || entries[i].state == .running || entries[i].state == .paused else { return false }
        entries[i].individuallyPaused = true
        if entries[i].state == .running {
            entries[i].state = .paused
            entries[i].gate.pause()
        }
        return true
    }

    /// Clears one operation's pause, but keeps it paused while the whole queue is paused.
    public func resume(_ id: UUID) async -> Bool {
        if let typedQueue { return await typedQueue.resume(id) }
        guard let i = entries.firstIndex(where: { $0.id == id }),
              entries[i].state == .queued || entries[i].state == .running || entries[i].state == .paused else { return false }
        entries[i].individuallyPaused = false
        if !isPaused {
            entries[i].gate.resume()
            if entries[i].state == .paused { entries[i].state = .running }
            startNextIfPossible()
        }
        return true
    }

    /// Removes only an operation that is still queued; it is not cancelled or executed.
    @discardableResult
    public func removeQueued(_ id: UUID) async -> Bool {
        if let typedQueue { return await typedQueue.removeQueued(id) }
        guard let i = entries.firstIndex(where: { $0.id == id }), entries[i].state == .queued else { return false }
        entries.remove(at: i)
        resumeTerminalWaiters(for: id)
        startNextIfPossible()
        return true
    }

    /// Ends an operation that has not started, as cancelled. A started operation is left alone
    /// and false is returned: withdrawing an authorization does not stop running work.
    @discardableResult
    public func withdrawQueued(_ id: UUID) async -> Bool {
        if let typedQueue { return await typedQueue.withdrawQueued(id) }
        guard let i = entries.firstIndex(where: { $0.id == id }), entries[i].state == .queued else { return false }
        withdraw(at: i)
        startNextIfPossible()
        return true
    }

    private func withdraw(at i: Int) {
        let id = entries[i].id
        entries[i].state = .cancelled
        entries[i].report = FileOperationReport(items: [], wasCancelled: true)
        entries[i].gate.cancel()
        onOperationWithdrawn(id)
        resumeTerminalWaiters(for: id)
    }

    @discardableResult
    public func cancel(_ id: UUID) async -> Bool {
        if let typedQueue { return await typedQueue.cancel(id) }
        guard let i = entries.firstIndex(where: { $0.id == id }), entries[i].state == .queued || entries[i].state == .running || entries[i].state == .paused else { return false }
        if let task = entries[i].task {
            entries[i].gate.cancel()
            task.cancel()
        } else {
            entries[i].state = .cancelled
            entries[i].report = FileOperationReport(items: [], wasCancelled: true)
            entries[i].gate.cancel()
            resumeTerminalWaiters(for: id)
            startNextIfPossible()
        }
        return true
    }
    private func resumeTerminalWaiters(for id: UUID) {
        terminalWaiters.removeValue(forKey: id)?.forEach { $0.resume() }
        admission?.release(id)
    }

    private func startNextIfPossible() {
        guard !isPaused, activeID == nil, let i = entries.firstIndex(where: { $0.state == .queued }) else { return }
        let id = entries[i].id
        let operation = entries[i].operation
        guard !entries[i].individuallyPaused,
              admission?.mayStart(id) ?? true,
              admission?.start(id, operation: .file(operation)) ?? true else { return }
        // Asked here, in the step that starts it: what allowed the operation when it was queued
        // may have been withdrawn while it waited.
        if let mayStart = entries[i].mayStart, !mayStart() {
            withdraw(at: i)
            return startNextIfPossible()
        }
        activeID = id
        entries[i].state = .running
        let gate = entries[i].gate
        let operations = self.operations
        let resolveConflict = self.resolveConflict
        let authority = entries[i].authority
        entries[i].task = Task { [self] in
            let report = await OperationAuthority.$current.withValue(authority) {
                await operations.perform(operation, resolveConflict: resolveConflict) { progress in
                    _ = gate.recordIfPermitted(progress)
                }
            }
            finish(report, for: id)
        }
    }

    private static func isTerminal(_ state: FileOperationQueueState) -> Bool {
        switch state {
        case .completed, .failed, .cancelled: return true
        case .queued, .running, .paused: return false
        }
    }

    private func finish(_ report: FileOperationReport, for id: UUID) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].report = report
        if report.wasCancelled || report.items.contains(where: {
            switch $0.outcome {
            case .cancelled: return true
            case .completed, .skipped, .failed, .partialOutput: return false
            }
        }) {
            entries[i].state = .cancelled
        } else if report.items.contains(where: {
            switch $0.outcome {
            case .failed, .partialOutput: return true
            case .completed, .skipped, .cancelled: return false
            }
        }) {
            entries[i].state = .failed(String(localized: "Operation failed", bundle: .main, comment: "Queued operation state."))
        } else {
            entries[i].state = .completed
        }
        entries[i].task = nil
        resumeTerminalWaiters(for: id)
        if activeID == id { activeID = nil }
        if discardCompletedWhenFinished {
            entries.removeAll { Self.isTerminal($0.state) }
        }
        startNextIfPossible()
    }
}

private extension FileOperation {
    var itemCount: Int {
        switch self {
        case .copy(let sources, _), .move(let sources, _), .trash(let sources, _):
            return sources.count
        case .rename, .copyItem, .moveItem, .createDirectory:
            return 1
        }
    }
}

final class ProgressGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var paused: Bool
    private var cancelled = false
    private var progress: FileOperationProgress

    init(paused: Bool, initialProgress: FileOperationProgress) {
        self.paused = paused
        self.progress = initialProgress
    }

    func pause() {
        condition.lock()
        paused = true
        condition.unlock()
    }

    func resume() {
        condition.lock()
        paused = false
        condition.broadcast()
        condition.unlock()
    }

    func cancel() {
        condition.lock()
        cancelled = true
        paused = false
        condition.broadcast()
        condition.unlock()
    }

    func recordIfPermitted(_ value: FileOperationProgress) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        while paused && !cancelled && !Task.isCancelled {
            condition.wait()
        }
        guard !cancelled && !Task.isCancelled else { return false }
        progress = value
        return true
    }

    func latestProgress() -> FileOperationProgress {
        condition.lock()
        defer { condition.unlock() }
        return progress
    }
}
