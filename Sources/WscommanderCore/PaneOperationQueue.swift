import Foundation

public struct QueuedPaneOperationSnapshot: Sendable, Identifiable {
    public let id: UUID
    public let operation: PaneOperation
    public let state: FileOperationQueueState
    public let progress: FileOperationProgress
    public let report: PaneOperationReport?
}
public struct PaneOperationQueueSnapshot: Sendable {
    public let operations: [QueuedPaneOperationSnapshot]
    public let progress: FileOperationProgress
}

/// Serial FIFO execution for typed pane requests. Progress callbacks block at natural transfer boundaries while paused.
public actor PaneOperationQueue {
    private struct Entry: Sendable {
        let id: UUID
        let operation: PaneOperation
        let gate: ProgressGate
        var state: FileOperationQueueState = .queued
        var report: PaneOperationReport?
        var task: Task<Void, Never>?
    }
    private var entries: [Entry] = []
    private let executor: PaneFileOperations
    private let resolveConflict: PaneFileOperations.ConflictResolver
    private var activeID: UUID?
    private var paused = false
    private var waiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]
    public init(executor: PaneFileOperations, resolveConflict: @escaping PaneFileOperations.ConflictResolver = { _ in .cancelRemaining }) {
        self.executor = executor; self.resolveConflict = resolveConflict
    }
    @discardableResult public func enqueue(_ operation: PaneOperation) -> UUID { enqueue(operation, id: operation.id) }
    @discardableResult public func enqueue(_ operation: PaneOperation, id: UUID) -> UUID {
        let progress = FileOperationProgress(completedItems: 0, totalItems: operation.itemCount, currentPath: nil, bytesCopied: 0)
        entries.append(Entry(id: id, operation: operation, gate: ProgressGate(paused: paused, initialProgress: progress)))
        startNext(); return id
    }
    public func snapshot() -> PaneOperationQueueSnapshot {
        let observed = entries.map { ($0, $0.gate.latestProgress()) }
        let rows = observed.map { QueuedPaneOperationSnapshot(id: $0.0.id, operation: $0.0.operation, state: $0.0.state, progress: $0.1, report: $0.0.report) }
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
    public func pause() {
        guard !paused else { return }; paused = true
        guard let id = activeID, let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].state = .paused; entries[index].gate.pause()
    }
    public func resume() {
        guard paused else { return }; paused = false
        for entry in entries { entry.gate.resume() }
        if let id = activeID, let index = entries.firstIndex(where: { $0.id == id }), entries[index].state == .paused { entries[index].state = .running }
        startNext()
    }
    @discardableResult public func cancel(_ id: UUID) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == id }), !Self.terminal(entries[index].state) else { return false }
        entries[index].gate.cancel()
        if let task = entries[index].task { task.cancel() }
        else {
            entries[index].state = .cancelled
            entries[index].report = PaneOperationReport(items: entries[index].operation.sources.map { .init(source: $0, destination: nil, outcome: .cancelled) }, wasCancelled: true)
            complete(id); startNext()
        }
        return true
    }
    public func discardCompletedEntries() { entries.removeAll { Self.terminal($0.state) } }
    private func startNext() {
        guard !paused, activeID == nil, let index = entries.firstIndex(where: { $0.state == .queued }) else { return }
        let id = entries[index].id; activeID = id; entries[index].state = .running
        let gate = entries[index].gate, operation = entries[index].operation
        let executor = self.executor, resolve = resolveConflict
        entries[index].task = Task { [self] in
            let report = await executor.perform(operation, resolveConflict: resolve) { _ = gate.recordIfPermitted($0) }
            finish(report, id: id)
        }
    }
    private func finish(_ report: PaneOperationReport, id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].report = report; entries[index].task = nil
        if report.wasCancelled || report.items.contains(where: { $0.outcome == .cancelled }) { entries[index].state = .cancelled }
        else if report.items.contains(where: { if case .failed = $0.outcome { true } else if case .unsupported = $0.outcome { true } else { false } }) { entries[index].state = .failed("Operation failed") }
        else { entries[index].state = .completed }
        complete(id); if activeID == id { activeID = nil }; startNext()
    }
    private func complete(_ id: UUID) { waiters.removeValue(forKey: id)?.forEach { $0.resume() } }
    private static func terminal(_ state: FileOperationQueueState) -> Bool {
        switch state { case .completed, .failed, .cancelled: true; case .queued, .running, .paused: false }
    }
}
