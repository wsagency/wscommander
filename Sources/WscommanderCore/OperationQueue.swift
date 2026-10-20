import Foundation

public enum FileOperationQueueState: Sendable, Equatable {
    case queued, running, paused, completed, failed(String), cancelled
}

public struct QueuedFileOperationSnapshot: Sendable, Identifiable {
    public let id: UUID
    public let operation: FileOperation
    public let state: FileOperationQueueState
    public let progress: FileOperationProgress?
    public let report: FileOperationReport?
}

public struct FileOperationQueueSnapshot: Sendable {
    public let operations: [QueuedFileOperationSnapshot]
    public let progress: FileOperationProgress
}

/// Serial FIFO executor. Progress callbacks are held at their natural item/chunk boundary while paused.
public actor FileOperationQueue {
    private struct Entry: Sendable {
        let id: UUID
        let operation: FileOperation
        var state: FileOperationQueueState = .queued
        var report: FileOperationReport?
        var task: Task<Void, Never>?
        let gate: ProgressGate

        init(id: UUID, operation: FileOperation, paused: Bool) {
            self.id = id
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

    public init(operations: any FileOperations, resolveConflict: @escaping @Sendable (FileConflict) async -> ConflictResolution = { _ in .cancelRemaining }) {
        self.operations = operations
        self.resolveConflict = resolveConflict
        self.typedQueue = nil
    }

    public init(paneOperations: PaneFileOperations, resolveConflict: @escaping PaneFileOperations.ConflictResolver = { _ in .cancelRemaining }) {
        self.operations = LocalFileOperations()
        self.resolveConflict = { _ in .cancelRemaining }
        self.typedQueue = PaneOperationQueue(executor: paneOperations, resolveConflict: resolveConflict)
    }

    @discardableResult
    public func enqueue(_ operation: FileOperation) -> UUID {
        enqueue(operation, id: UUID())
    }

    /// Enqueues with a caller-provided ID that must be unique among retained entries.
    @discardableResult
    public func enqueue(_ operation: FileOperation, id: UUID) -> UUID {
        entries.append(Entry(id: id, operation: operation, paused: isPaused))
        startNextIfPossible()
        return id
    }

    @discardableResult
    public func enqueue(_ operation: PaneOperation) async -> UUID {
        guard let typedQueue else { preconditionFailure("Initialize with paneOperations before enqueuing a PaneOperation") }
        return await typedQueue.enqueue(operation)
    }
    @discardableResult
    public func enqueue(_ operation: PaneOperation, id: UUID) async -> UUID {
        guard let typedQueue else { preconditionFailure("Initialize with paneOperations before enqueuing a PaneOperation") }
        return await typedQueue.enqueue(operation, id: id)
    }
    public func paneSnapshot() async -> PaneOperationQueueSnapshot? { await typedQueue?.snapshot() }
    public func discardPaneCompletedEntries() async { await typedQueue?.discardCompletedEntries() }

    public func snapshot() -> FileOperationQueueSnapshot {
        let observed = entries.map { ($0, $0.gate.latestProgress()) }
        let snapshots = observed.map { entry, progress in
            QueuedFileOperationSnapshot(id: entry.id, operation: entry.operation, state: entry.state, progress: progress, report: entry.report)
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

    public func pause() async {
        if let typedQueue { await typedQueue.pause(); return }
        guard !isPaused else { return }
        isPaused = true
        guard let id = activeID, let i = entries.firstIndex(where: { $0.id == id }), entries[i].state == .running else { return }
        entries[i].state = .paused
        entries[i].gate.pause()
    }

    public func resume() async {
        if let typedQueue { await typedQueue.resume(); return }
        guard isPaused else { return }
        isPaused = false
        for entry in entries { entry.gate.resume() }
        if let id = activeID, let i = entries.firstIndex(where: { $0.id == id }), entries[i].state == .paused { entries[i].state = .running }
        startNextIfPossible()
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
    }

    private func startNextIfPossible() {
        guard !isPaused, activeID == nil, let i = entries.firstIndex(where: { $0.state == .queued }) else { return }
        let id = entries[i].id
        activeID = id
        entries[i].state = .running
        let gate = entries[i].gate
        let operation = entries[i].operation
        let operations = self.operations
        let resolveConflict = self.resolveConflict
        entries[i].task = Task { [self] in
            let report = await operations.perform(operation, resolveConflict: resolveConflict) { progress in
                _ = gate.recordIfPermitted(progress)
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
            entries[i].state = .failed("Operation failed")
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
        case .copy(let sources, _), .move(let sources, _), .trash(let sources):
            return sources.count
        case .rename, .createDirectory:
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
