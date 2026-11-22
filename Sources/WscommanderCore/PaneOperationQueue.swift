import Foundation

public struct QueuedPaneOperationSnapshot: Sendable, Identifiable {
    public let id: UUID
    public let operation: PaneOperation
    public let state: FileOperationQueueState
    public let progress: FileOperationProgress
    public let report: PaneOperationReport?
    public let speedBytesPerSecond: Double?
}
public struct PaneOperationQueueSnapshot: Sendable {
    public let operations: [QueuedPaneOperationSnapshot]
    public let progress: FileOperationProgress
}

/// Serial FIFO execution. Queued work starts in order; global and per-operation pauses compose, and cancellation terminates only the selected entry.
public actor PaneOperationQueue {
    private struct Entry: Sendable {
        let id: UUID
        let operation: PaneOperation
        let gate: ProgressGate
        var state: FileOperationQueueState = .queued
        var individuallyPaused = false
        var report: PaneOperationReport?
        var speedEstimator = TransferSpeedEstimator()
        var task: Task<Void, Never>?
        /// See `enqueue(_:id:mayStart:authority:)`.
        var mayStart: (@Sendable () -> Bool)?
        var authority: OperationAuthority?
    }
    private var entries: [Entry] = []
    private var executor: PaneFileOperations
    private let resolveConflict: PaneFileOperations.ConflictResolver
    private let confirmUnconfirmedName: PaneFileOperations.UnconfirmedNameConfirmation
    private var activeID: UUID?
    private var paused = false
    private var waiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]
    private let onOperationStarted: @Sendable (UUID) -> Void
    private let clock: @Sendable () -> TimeInterval
    private let admission: OperationAdmissionOrder?
    private var observesAdmission = false
    /// Queues sharing an `admission` order start their operations in combined enqueue order.
    public init(
        executor: PaneFileOperations,
        resolveConflict: @escaping PaneFileOperations.ConflictResolver = { _ in .cancelRemaining },
        confirmUnconfirmedName: @escaping PaneFileOperations.UnconfirmedNameConfirmation = { _ in false },
        clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        onOperationStarted: @escaping @Sendable (UUID) -> Void = { _ in },
        admission: OperationAdmissionOrder? = nil
    ) {
        self.executor = executor
        self.resolveConflict = resolveConflict
        self.confirmUnconfirmedName = confirmUnconfirmedName
        self.clock = clock
        self.onOperationStarted = onOperationStarted
        self.admission = admission
    }

    /// Operations already running hold their executor. Pending and future entries use this one.
    public func updateExecutor(_ executor: PaneFileOperations) { self.executor = executor }

    @discardableResult public func enqueue(_ operation: PaneOperation) -> UUID { enqueue(operation, id: operation.id) }
    /// `mayStart` is asked immediately before the operation starts, however long it waited: an
    /// operation it refuses ends as cancelled without running. Automation API operations pass
    /// the check of the switches they were allowed under, which the user may turn off meanwhile.
    /// `authority` is what the operation may still do once it runs, asked before each later
    /// change (`OperationAuthority`); an operation with a start permission and no authority of
    /// its own stops before its next change when that permission no longer holds.
    @discardableResult public func enqueue(_ operation: PaneOperation, id: UUID, mayStart: (@Sendable () -> Bool)? = nil,
                                           authority: OperationAuthority? = nil) -> UUID {
        if let admission {
            if !observesAdmission {
                observesAdmission = true
                admission.observe { [weak self] in Task { await self?.startNext() } }
            }
            admission.register(id)
        }
        let progress = FileOperationProgress(completedItems: 0, totalItems: operation.itemCount, currentPath: nil, bytesCopied: 0)
        var entry = Entry(id: id, operation: operation, gate: ProgressGate(paused: paused, initialProgress: progress))
        entry.speedEstimator = TransferSpeedEstimator(clock: clock)
        entry.mayStart = mayStart
        entry.authority = authority ?? mayStart.map(OperationAuthority.init(holds:))
        entries.append(entry)
        startNext(); return id
    }
    public func snapshot() -> PaneOperationQueueSnapshot {
        let observed = entries.indices.map { index in
            let progress = entries[index].gate.latestProgress()
            let speed = entries[index].speedEstimator.update(bytesCopied: progress.bytesCopied)
            return (entries[index], progress, speed)
        }
        let rows = observed.map { QueuedPaneOperationSnapshot(id: $0.0.id, operation: $0.0.operation,
            state: $0.0.state, progress: $0.1, report: $0.0.report, speedBytesPerSecond: $0.2) }
        let complete = observed.reduce(0) { $0 + $1.1.completedItems }
        let total = observed.reduce(0) { $0 + $1.1.totalItems }
        let bytes = observed.reduce(Int64(0)) { $0 + $1.1.bytesCopied }
        let path = observed.first(where: { $0.0.id == activeID })?.1.currentPath
        return PaneOperationQueueSnapshot(operations: rows, progress: .init(completedItems: complete, totalItems: total, currentPath: path, bytesCopied: bytes))
    }
    public func waitUntilFinished(_ id: UUID) async {
        guard let row = entries.first(where: { $0.id == id }), !Self.terminal(row.state) else { return }
        await withCheckedContinuation { waiters[id, default: []].append($0) }
    }
    /// Pauses the whole FIFO queue while preserving per-operation pause requests.
    public func pause() {
        guard !paused else { return }; paused = true
        guard let id = activeID, let index = entries.firstIndex(where: { $0.id == id }), entries[index].state == .running else { return }
        entries[index].state = .paused; entries[index].gate.pause()
    }
    /// Resumes the whole queue; individually paused entries remain paused.
    public func resume() {
        guard paused else { return }; paused = false
        for index in entries.indices where !entries[index].individuallyPaused { entries[index].gate.resume() }
        if let id = activeID, let index = entries.firstIndex(where: { $0.id == id }),
           entries[index].state == .paused, !entries[index].individuallyPaused { entries[index].state = .running }
        startNext()
    }
    public func pause(_ id: UUID) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == id }),
              entries[index].state == .queued || entries[index].state == .running || entries[index].state == .paused else { return false }
        entries[index].individuallyPaused = true
        if entries[index].state == .running { entries[index].state = .paused; entries[index].gate.pause() }
        return true
    }
    public func resume(_ id: UUID) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == id }),
              entries[index].state == .queued || entries[index].state == .running || entries[index].state == .paused else { return false }
        entries[index].individuallyPaused = false
        if !paused {
            entries[index].gate.resume()
            if entries[index].state == .paused { entries[index].state = .running }
            startNext()
        }
        return true
    }
    /// Removes queued work without cancellation side effects; active and terminal entries are retained.
    public func removeQueued(_ id: UUID) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].state == .queued else { return false }
        entries.remove(at: index)
        complete(id)
        startNext()
        return true
    }
    @discardableResult public func cancel(_ id: UUID) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == id }), !Self.terminal(entries[index].state) else { return false }
        entries[index].gate.cancel()
        if let task = entries[index].task { task.cancel() }
        else { endUnstarted(at: index); startNext() }
        return true
    }
    /// Ends an operation that has not started, as cancelled. A started operation is left alone
    /// and false is returned: withdrawing an authorization does not stop running work.
    public func withdrawQueued(_ id: UUID) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].state == .queued else { return false }
        entries[index].gate.cancel()
        endUnstarted(at: index); startNext()
        return true
    }
    private func endUnstarted(at index: Int) {
        entries[index].state = .cancelled
        entries[index].report = PaneOperationReport(items: entries[index].operation.sources.map { .init(source: $0, destination: nil, outcome: .cancelled) }, wasCancelled: true)
        complete(entries[index].id)
    }
    public func discardCompletedEntries() { entries.removeAll { Self.terminal($0.state) } }
    public func discardCompletedEntry(_ id: UUID) { entries.removeAll { $0.id == id && Self.terminal($0.state) } }
    private func startNext() {
        guard !paused, activeID == nil, let index = entries.firstIndex(where: { $0.state == .queued }) else { return }
        let id = entries[index].id
        let operation = entries[index].operation
        guard !entries[index].individuallyPaused,
              admission?.mayStart(id) ?? true,
              admission?.start(id, operation: .pane(operation)) ?? true else { return }
        // Asked here, in the step that starts it: what allowed the operation when it was queued
        // may have been withdrawn while it waited.
        if let mayStart = entries[index].mayStart, !mayStart() {
            entries[index].gate.cancel()
            endUnstarted(at: index)
            return startNext()
        }
        activeID = id; entries[index].state = .running
        let gate = entries[index].gate
        let executor = self.executor, resolve = resolveConflict, confirm = confirmUnconfirmedName
        let authority = entries[index].authority
        onOperationStarted(id)
        entries[index].task = Task { [self] in
            let report = await OperationAuthority.$current.withValue(authority) {
                await executor.perform(operation, resolveConflict: resolve, confirmUnconfirmedName: confirm) {
                    _ = gate.recordIfPermitted($0)
                }
            }
            finish(report, id: id)
        }
    }
    private func finish(_ report: PaneOperationReport, id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].report = report; entries[index].task = nil
        if report.wasCancelled || report.items.contains(where: { $0.outcome == .cancelled }) { entries[index].state = .cancelled }
        else if report.items.contains(where: { if case .failed = $0.outcome { true } else if case .unsupported = $0.outcome { true } else { false } }) { entries[index].state = .failed(String(localized: "Operation failed", bundle: .main, comment: "Queued operation state.")) }
        else { entries[index].state = .completed }
        complete(id); if activeID == id { activeID = nil }; startNext()
    }
    private func complete(_ id: UUID) {
        waiters.removeValue(forKey: id)?.forEach { $0.resume() }
        admission?.release(id)
    }
    private static func terminal(_ state: FileOperationQueueState) -> Bool {
        switch state { case .completed, .failed, .cancelled: true; case .queued, .running, .paused: false }
    }
}
