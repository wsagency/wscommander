import Foundation

public enum ForegroundTransferStartResult: Sendable, Equatable {
    case started, busy, overlap, ineligible, stopped
}

public enum ForegroundTransferHandoffResult: Sendable, Equatable {
    case backgroundRunning, finishingCurrentItem
    /// The transfer finished before the handoff took effect. Read its terminal report.
    case completed
    case ineligible, stopped
}

public enum PaneOperationPhase: Sendable, Equatable {
    case foreground, finishingCurrentItem, backgroundWaiting, backgroundRunning
}

public struct QueuedPaneOperationSnapshot: Sendable, Identifiable {
    public let id: UUID
    public let operation: PaneOperation
    public let state: FileOperationQueueState
    /// Nil once a terminal report is available.
    public let phase: PaneOperationPhase?
    /// A handed-off transfer can be waiting in the FIFO after it has already started.
    public let hasStarted: Bool
    public let progress: FileOperationProgress
    public let report: PaneOperationReport?
    public let speedBytesPerSecond: Double?
}

public struct PaneOperationQueueSnapshot: Sendable {
    public let operations: [QueuedPaneOperationSnapshot]
    public let progress: FileOperationProgress
    /// Work that has started and has yet to finish, including a parked handoff.
    public let activeProgress: FileOperationProgress
}

/// Runs the pane part of the shared FIFO and at most one foreground transfer.
public actor PaneOperationQueue {
    private struct Entry {
        let id: UUID
        let operation: PaneOperation
        let measurement: TransferMeasurement?
        let gate: ProgressGate
        let startedInForeground: Bool
        let mayStart: (@Sendable () -> Bool)?
        let authority: OperationAuthority?
        var speedEstimator: TransferSpeedEstimator
        var phase: PaneOperationPhase
        var individuallyPaused = false
        var bypassesQueuePause = false
        var task: Task<Void, Never>?
        var checkpoint: CheckedContinuation<Void, Never>?
        var terminalState: FileOperationQueueState?
        var report: PaneOperationReport?
    }

    private var entries: [Entry] = []
    private let analytics: AnalyticsStore?
    private var executor: PaneFileOperations
    private let resolveConflict: PaneFileOperations.ConflictResolver
    private let confirmUnconfirmedName: PaneFileOperations.UnconfirmedNameConfirmation
    private let onOperationStarted: @Sendable (UUID) -> Void
    private let clock: @Sendable () -> TimeInterval
    private let admission: OperationAdmissionOrder
    private var observesAdmission = false
    private var activeID: UUID?
    private var mostRecentForegroundID: UUID?
    private var paused = false
    private var waiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]

    /// Queues sharing an `admission` order start background operations in combined enqueue
    /// and handoff order. `onOperationStarted` fires once per task, in either slot.
    public init(
        executor: PaneFileOperations,
        analytics: AnalyticsStore? = nil,
        resolveConflict: @escaping PaneFileOperations.ConflictResolver = { _ in .cancelRemaining },
        confirmUnconfirmedName: @escaping PaneFileOperations.UnconfirmedNameConfirmation = { _ in false },
        clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        onOperationStarted: @escaping @Sendable (UUID) -> Void = { _ in },
        admission: OperationAdmissionOrder? = nil
    ) {
        self.analytics = analytics
        self.executor = executor
        self.resolveConflict = resolveConflict
        self.confirmUnconfirmedName = confirmUnconfirmedName
        self.clock = clock
        self.onOperationStarted = onOperationStarted
        self.admission = admission ?? OperationAdmissionOrder()
    }

    /// Replaces the executor for future starts. Every started task keeps its original executor.
    public func updateExecutor(_ executor: PaneFileOperations) { self.executor = executor }

    @discardableResult public func enqueue(_ operation: PaneOperation) -> UUID { enqueue(operation, id: operation.id) }

    /// `mayStart` is asked immediately before starting. A refusal ends the operation as cancelled.
    /// `authority` is what an API operation may still do once it runs, asked before each
    /// later change. When omitted, a supplied start permission is also used while it runs.
    @discardableResult public func enqueue(_ operation: PaneOperation, id: UUID, mayStart: (@Sendable () -> Bool)? = nil,
                                           authority: OperationAuthority? = nil) -> UUID {
        observeAdmission()
        let index = append(operation, id: id, foreground: false, mayStart: mayStart, authority: authority)
        if admission.register(id) { startNext() }
        else { endUnstarted(at: index) }
        return id
    }

    /// Starts one ordinary Copy/Move immediately when its access is disjoint from active work.
    public func startForeground(_ operation: PaneOperation) -> ForegroundTransferStartResult {
        guard !admission.isFrozen else { return .stopped }
        guard operation.isForegroundTransfer, !entries.contains(where: { $0.id == operation.id }) else { return .ineligible }
        observeAdmission()
        let result = admission.startForeground(operation.id, scope: AdmittedOperation.pane(operation).scope)
        if result == .started {
            mostRecentForegroundID = operation.id
            launch(at: append(operation, id: operation.id, foreground: true))
        }
        return result
    }

    /// Registers the existing task at the back of the shared FIFO. If it cannot take the
    /// background slot now, it keeps its claim until the next selected-item boundary.
    public func handoffForeground(_ id: UUID) -> ForegroundTransferHandoffResult {
        guard !admission.isFrozen else { return .stopped }
        guard let index = entries.firstIndex(where: { $0.id == id }) else {
            return mostRecentForegroundID == id ? .completed : .ineligible
        }
        let entry = entries[index]
        guard entry.startedInForeground else { return .ineligible }
        guard entry.terminalState == nil else { return .completed }
        guard entry.phase == .foreground else { return .ineligible }
        guard entry.task?.isCancelled == false else { return .stopped }
        guard entry.gate.latestProgress().completedItems < entry.operation.itemCount else { return .completed }

        let result = admission.handoffForeground(id, canAdopt: !paused)
        switch result {
        case .backgroundRunning:
            entries[index].phase = .backgroundRunning
            activeID = id
        case .finishingCurrentItem:
            entries[index].phase = .finishingCurrentItem
        case .completed, .ineligible, .stopped:
            return result
        }
        // The row now has the same position it would have if enqueued in this turn.
        let handedOff = entries.remove(at: index)
        entries.append(handedOff)
        return result
    }

    public func snapshot() -> PaneOperationQueueSnapshot {
        let rows = entries.indices.map { index in
            let progress = entries[index].gate.latestProgress()
            let speed = entries[index].speedEstimator.update(bytesCopied: progress.bytesCopied)
            let entry = entries[index]
            let phase = entry.terminalState == nil ? entry.phase : nil
            return QueuedPaneOperationSnapshot(id: entry.id, operation: entry.operation, state: state(of: entry),
                phase: phase, hasStarted: entry.startedInForeground || entry.phase == .backgroundRunning,
                progress: progress, report: entry.report, speedBytesPerSecond: speed)
        }
        let current = rows.first { $0.id == activeID }
            ?? rows.first { $0.phase == .backgroundRunning }
            ?? rows.first { $0.phase == .foreground || $0.phase == .finishingCurrentItem }
        let active = rows.filter { $0.hasStarted && $0.phase != nil }
        let path = current?.progress.currentPath ?? active.first?.progress.currentPath
        return PaneOperationQueueSnapshot(operations: rows,
            progress: .aggregate(rows.map(\.progress), currentPath: current?.progress.currentPath),
            activeProgress: .aggregate(active.map(\.progress), currentPath: path))
    }

    public func waitUntilFinished(_ id: UUID) async {
        guard entries.contains(where: { $0.id == id && $0.terminalState == nil }) else { return }
        await withCheckedContinuation { waiters[id, default: []].append($0) }
    }

    /// Pauses background work. A handed-off task observes this at selected-item boundaries.
    public func pause() {
        paused = true
        for index in entries.indices { entries[index].bypassesQueuePause = false }
        updateActivePause()
    }

    /// Clears the global pause. Per-operation pauses remain in force.
    public func resume() {
        paused = false
        for index in entries.indices { entries[index].bypassesQueuePause = false }
        updateActivePause()
        startNext()
    }

    public func pause(_ id: UUID) -> Bool { setPaused(true, id: id) }
    public func resume(_ id: UUID) -> Bool { setPaused(false, id: id) }

    /// Starts one waiting operation right away in parallel with active work when disjoint.
    @discardableResult
    public func runNow(_ id: UUID) -> OperationRunNowResult {
        guard !admission.isFrozen else { return .stopped }
        guard let index = entries.firstIndex(where: {
            $0.id == id && $0.terminalState == nil && $0.phase == .backgroundWaiting && $0.task?.isCancelled != true
        }) else { return .ineligible }
        if let mayStart = entries[index].mayStart, !mayStart() {
            endUnstarted(at: index)
            startNext()
            return .stopped
        }
        let result = admission.startParallel(id, operation: .pane(entries[index].operation))
        guard result == .started else { return result }
        entries[index].individuallyPaused = false
        entries[index].bypassesQueuePause = true
        entries[index].gate.resume()
        entries[index].phase = .backgroundRunning
        if entries[index].task == nil { launch(at: index) }
        else { wakeCheckpoint(at: index) }
        return .started
    }

    private func setPaused(_ value: Bool, id: UUID) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == id && $0.terminalState == nil }),
              entries[index].phase != .foreground else { return false }
        entries[index].individuallyPaused = value
        updateActivePause()
        if !value { startNext() }
        return true
    }

    private func isEntryPaused(_ entry: Entry) -> Bool {
        (paused && !entry.bypassesQueuePause) || entry.individuallyPaused
    }

    private func updateActivePause() {
        for index in entries.indices where entries[index].phase == .backgroundRunning && entries[index].terminalState == nil {
            let isPaused = isEntryPaused(entries[index])
            if entries[index].startedInForeground || entries[index].operation.directCopy != nil {
                if !isPaused { wakeCheckpoint(at: index) }
            } else if isPaused {
                entries[index].gate.pause()
            } else {
                entries[index].gate.resume()
            }
        }
    }

    /// Removes only work that has never started. A parked task can be cancelled.
    public func removeQueued(_ id: UUID) -> Bool {
        guard let index = unstartedIndex(for: id) else { return false }
        entries[index].measurement?.cancel()
        entries.remove(at: index)
        complete(id)
        startNext()
        return true
    }

    @discardableResult public func cancel(_ id: UUID) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == id && $0.terminalState == nil }) else { return false }
        cancel(at: index)
        startNext()
        return true
    }

    @discardableResult public func cancelActiveBackground() -> Bool {
        guard let id = activeID ?? entries.first(where: { $0.phase == .backgroundRunning && $0.terminalState == nil })?.id else {
            return false
        }
        return cancel(id)
    }

    /// Ends a never-started operation as cancelled when its authorization was withdrawn.
    public func withdrawQueued(_ id: UUID) -> Bool {
        guard let index = unstartedIndex(for: id) else { return false }
        endUnstarted(at: index)
        startNext()
        return true
    }

    /// Freezes the shared admission, cancels this queue's jobs and waits for their cleanup.
    public func shutdown() async {
        admission.freeze()
        let tasks = entries.compactMap(\.task)
        for index in entries.indices where entries[index].terminalState == nil { cancel(at: index) }
        for task in tasks { await task.value }
    }

    public func discardCompletedEntries() { entries.removeAll { $0.terminalState != nil } }
    public func discardCompletedEntry(_ id: UUID) { entries.removeAll { $0.id == id && $0.terminalState != nil } }

    private func observeAdmission() {
        guard !observesAdmission else { return }
        observesAdmission = true
        admission.observe { [weak self] in Task { await self?.startNext() } }
    }

    private func append(_ operation: PaneOperation, id: UUID, foreground: Bool, mayStart: (@Sendable () -> Bool)? = nil,
                        authority: OperationAuthority? = nil) -> Int {
        let progress = FileOperationProgress(completedItems: 0, totalItems: operation.itemCount, currentPath: nil, bytesCopied: 0)
        entries.append(Entry(id: id, operation: operation, measurement: TransferMeasurement(analytics), gate: ProgressGate(paused: false, initialProgress: progress),
                             startedInForeground: foreground, mayStart: mayStart,
                             authority: authority ?? mayStart.map(OperationAuthority.init(holds:)),
                             speedEstimator: TransferSpeedEstimator(clock: clock),
                             phase: foreground ? .foreground : .backgroundWaiting))
        return entries.count - 1
    }

    private func startNext() {
        while !paused, activeID == nil, let id = admission.nextBackgroundID,
              let index = entries.firstIndex(where: { $0.id == id && $0.phase == .backgroundWaiting && $0.terminalState == nil }) {
            let entry = entries[index]
            guard !entry.individuallyPaused, entry.task?.isCancelled != true, admission.mayStart(id),
                  admission.start(id, operation: .pane(entry.operation)) else { return }
            // Only never-started API work has a start permission. It is asked in the turn
            // that gives the task its slot, however long the operation waited.
            if let mayStart = entry.mayStart, !mayStart() {
                endUnstarted(at: index)
                continue
            }
            activeID = id
            entries[index].phase = .backgroundRunning
            if entry.task == nil { launch(at: index) }
            else { wakeCheckpoint(at: index) }
        }
    }

    private func launch(at index: Int) {
        let entry = entries[index]
        let executor = self.executor, resolve = resolveConflict, confirm = confirmUnconfirmedName
        let generations = executor.transferGenerations(for: entry.operation)
        let id = entry.id
        let beforeItem: PaneFileOperations.TransferCheckpoint?
        if entry.startedInForeground || entry.operation.directCopy != nil {
            beforeItem = { [self] in try await transferCheckpoint(id) }
        } else {
            beforeItem = nil
        }
        entry.measurement?.start()
        onOperationStarted(id)
        entries[index].task = Task { [self] in
            let report = await OperationAuthority.$current.withValue(entry.authority) {
                await TransferMeasurement.$current.withValue(entry.measurement) {
                    await executor.perform(entry.operation, resolveConflict: resolve, confirmUnconfirmedName: confirm,
                                           remoteGenerations: generations, beforeTransferItem: beforeItem) {
                        _ = entry.gate.recordIfPermitted($0)
                    }
                }
            }
            finish(report, id: id, executor: executor)
        }
    }

    /// This runs outside the provider call, after the preceding item's publication, removal
    /// and cleanup have returned. The continuation is resumed only by admission or cancellation.
    private func transferCheckpoint(_ id: UUID) async throws -> Bool {
        var waited = false
        while true {
            try Task.checkCancellation()
            guard let index = entries.firstIndex(where: { $0.id == id }) else { throw CancellationError() }
            let parking = entries[index].phase == .finishingCurrentItem
            let pausing = entries[index].phase == .backgroundRunning && isEntryPaused(entries[index])
            guard parking || pausing else { return waited }
            waited = true
            await withCheckedContinuation { continuation in
                entries[index].checkpoint = continuation
                if parking {
                    entries[index].phase = .backgroundWaiting
                    admission.parkForeground(id)
                    startNext()
                }
            }
        }
    }

    private func wakeCheckpoint(at index: Int) {
        let checkpoint = entries[index].checkpoint
        entries[index].checkpoint = nil
        checkpoint?.resume()
    }

    private func unstartedIndex(for id: UUID) -> Int? {
        entries.firstIndex { $0.id == id && $0.terminalState == nil && $0.task == nil }
    }

    private func cancel(at index: Int) {
        if let task = entries[index].task {
            task.cancel()
            entries[index].gate.cancel()
            wakeCheckpoint(at: index)
        } else {
            endUnstarted(at: index)
        }
    }

    private func endUnstarted(at index: Int) {
        entries[index].measurement?.cancel()
        entries[index].terminalState = .cancelled
        entries[index].report = PaneOperationReport(items: entries[index].operation.sources.map {
            .init(source: $0, destination: nil, outcome: .cancelled)
        }, wasCancelled: true)
        complete(entries[index].id)
    }

    private func finish(_ report: PaneOperationReport, id: UUID, executor: PaneFileOperations) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].gate.settle()
        let entry = entries[index]
        entry.measurement?.finish(entry.operation, report: report, progress: entry.gate.latestProgress(),
                                  agent: entry.authority != nil, executor: executor)
        entries[index].report = report
        entries[index].task = nil
        if report.wasCancelled || report.items.contains(where: { $0.outcome == .cancelled }) {
            entries[index].terminalState = .cancelled
        } else if report.items.contains(where: { item in
            switch item.outcome {
            case .failed, .unsupported: return true
            default: return false
            }
        }) {
            entries[index].terminalState = .failed(String(localized: "Operation failed", bundle: .main, comment: "Queued operation state."))
        } else {
            entries[index].terminalState = .completed
        }
        if activeID == id { activeID = nil }
        complete(id)
        startNext()
    }

    private func complete(_ id: UUID) {
        admission.release(id)
        waiters.removeValue(forKey: id)?.forEach { $0.resume() }
    }

    private func state(of entry: Entry) -> FileOperationQueueState {
        if let terminal = entry.terminalState { return terminal }
        switch entry.phase {
        case .backgroundWaiting: return .queued
        case .backgroundRunning:
            let wantsPause = isEntryPaused(entry)
            // The helper can finish its current item before acknowledging a pause.
            return wantsPause && (entry.operation.directCopy == nil || entry.checkpoint != nil) ? .paused : .running
        case .foreground, .finishingCurrentItem: return .running
        }
    }
}

private extension PaneOperation {
    var isForegroundTransfer: Bool {
        guard kind == .copy || kind == .move, protectedLocations == nil, let destination, !sources.isEmpty else { return false }
        if name != nil {
            guard sources.count == 1, case .local = sources[0], case .local = destination else { return false }
        }
        return sources.allSatisfy { source in
            switch (source, destination) {
            case (_, .local), (.local, _), (.archive, .remote): return true
            default: return false
            }
        }
    }
}
