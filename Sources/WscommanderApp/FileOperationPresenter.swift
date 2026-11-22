import AppKit
import WscommanderCore
import os

struct FileOperationTerminalSnapshot {
    let generation: UInt64
    let id: UUID?
    let title: String?
    let state: String?
    let isPaneOperation: Bool
}

private final class ProgressUpdateCoalescer: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: FileOperationProgress?
    private var isScheduled = false
    private var generation = 0

    func submit(_ update: FileOperationProgress, deliver: @escaping @Sendable (FileOperationProgress) -> Void) {
        lock.lock()
        pending = update
        let terminal = update.totalItems > 0 && update.completedItems >= update.totalItems
        if terminal {
            isScheduled = false
            generation += 1
            let terminalGeneration = generation
            lock.unlock()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.lock.lock()
                guard self.generation == terminalGeneration else {
                    self.lock.unlock()
                    return
                }
                let latest = self.pending
                self.pending = nil
                self.generation += 1
                self.lock.unlock()
                if let latest { deliver(latest) }
            }
            return
        }
        guard !isScheduled else { lock.unlock(); return }
        isScheduled = true
        generation += 1
        let scheduledGeneration = generation
        lock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            guard self.isScheduled, self.generation == scheduledGeneration else {
                self.lock.unlock()
                return
            }
            let latest = self.pending
            self.pending = nil
            self.isScheduled = false
            self.lock.unlock()
            if let latest { deliver(latest) }
        }
    }

    func flush() -> FileOperationProgress? {
        lock.lock()
        defer { lock.unlock() }
        let latest = pending
        pending = nil
        isScheduled = false
        generation += 1
        return latest
    }
}
private final class ProgressCoalescerRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var coalescers: [UUID: ProgressUpdateCoalescer] = [:]

    func register(_ id: UUID) {
        lock.lock()
        coalescers[id] = ProgressUpdateCoalescer()
        lock.unlock()
    }

    func submit(_ update: FileOperationProgress, for id: UUID, deliver: @escaping @Sendable (FileOperationProgress) -> Void) {
        lock.lock()
        let coalescer = coalescers[id]
        lock.unlock()
        coalescer?.submit(update, deliver: deliver)
    }

    func flush(_ id: UUID) -> FileOperationProgress? {
        lock.lock()
        let coalescer = coalescers[id]
        lock.unlock()
        return coalescer?.flush()
    }

    func remove(_ id: UUID) {
        lock.lock()
        coalescers.removeValue(forKey: id)
        lock.unlock()
    }
}

private final class OperationTokenRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [UUID] = []

    func register(_ id: UUID) {
        lock.lock()
        pending.append(id)
        lock.unlock()
    }

    func startNext() -> UUID? {
        lock.lock()
        defer { lock.unlock() }
        guard !pending.isEmpty else { return nil }
        return pending.removeFirst()
    }

    func remove(_ id: UUID) {
        lock.lock()
        pending.removeAll { $0 == id }
        lock.unlock()
    }
    func clear() {
        lock.lock()
        pending.removeAll(keepingCapacity: false)
        lock.unlock()
    }
}

/// Whether an automation API operation that waits in the queue may still start. The queue asks
/// immediately before it starts the operation; the presenter asks when a switch is turned off.
/// Once the answer was no it stays no: a switch turned off and on again does not bring a
/// withdrawn operation back.
private final class StartPermission: @unchecked Sendable {
    private let lock = NSLock()
    private var withdrawn = false
    private let holds: @Sendable () -> Bool

    init(_ holds: @escaping @Sendable () -> Bool) { self.holds = holds }

    func stillHolds() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if !withdrawn && !holds() { withdrawn = true }
        return !withdrawn
    }
}

private struct TrackedFileOperations: FileOperations {
    let base: any FileOperations
    let relay: OperationTokenRelay
    let progressRegistry: ProgressCoalescerRegistry
    let onStart: @Sendable (UUID) -> Void
    let onProgress: @Sendable (UUID, FileOperationProgress) -> Void
    let onFinish: @Sendable (UUID, FileOperationReport) -> Void
    private static let signposter = OSSignposter(subsystem: "com.wscommander.app", category: "File Operations")

    func perform(
        _ operation: FileOperation,
        resolveConflict: @escaping @Sendable (FileConflict) async -> ConflictResolution,
        progress: @escaping @Sendable (FileOperationProgress) -> Void
    ) async -> FileOperationReport {
        let interval = Self.signposter.beginInterval("File Operation")
        defer { Self.signposter.endInterval("File Operation", interval) }
        guard let id = relay.startNext() else {
            return await base.perform(operation, resolveConflict: resolveConflict, progress: progress)
        }
        onStart(id)
        let report = await base.perform(operation, resolveConflict: resolveConflict) { update in
            progress(update)
            progressRegistry.submit(update, for: id) { [onProgress] update in onProgress(id, update) }
        }
        onFinish(id, report)
        return report
    }
}

@MainActor
final class FileOperationPresenter: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private struct OperationRow {
        let id: UUID
        let title: String
        let totalItems: Int
        var state: FileOperationQueueState = .queued
        var progress: FileOperationProgress
        var lastSpeedBytes: Int64 = 0
        var lastSpeedTime = ProcessInfo.processInfo.systemUptime
        var smoothedBytesPerSecond: Double?
        var transferKind: PaneOperationKind?
        var destination: PaneLocation?
        var queueID: UUID?
        var usesPaneQueue = false
        var countsTowardAggregate = true
        var hasUnfinishedWork = true
        var cancelRequested = false
        var individuallyPaused = false
        /// Set for automation API operations.
        var startPermission: StartPermission?
        /// Set for automation API operations: what the operation may still do while it runs.
        var authority: OperationAuthority?
    }
    var onActivityChange: (() -> Void)?

    private struct ConflictPrompt {
        let name: String
        let sourceInfo: ConflictItemInfo?
        let destinationInfo: ConflictItemInfo?
        let allowsKeepBoth: Bool
        let isTypeMismatch: Bool
        /// False for a conflict that is never overwritten: a type clash, or a rename that cannot replace its target.
        let canOverwrite: Bool
        /// Not a conflict: the server cannot show the rename's new name to be unused. Continue is `.replace`.
        var warnsOfUnconfirmedName = false
        /// The destination changed after an Overwrite answer, so the conflict is shown again.
        var isAskedAgain = false
        /// An upload onto a file on a server that cannot replace a file safely.
        var serverCannotReplace = false
    }

    /// Conflict requests from any operation wait here and are shown one sheet at a time.
    private lazy var conflictPrompts = SerialPromptQueue<ConflictPrompt, ConflictResolution>(
        cancellationAnswer: .cancelRemaining,
        present: { [weak self] request in self?.showConflictSheet(request) },
        dismiss: { [weak self] request in self?.dismissConflictSheet(request.id) }
    )
    private var visibleConflict: (id: UUID, alert: NSAlert, window: NSWindow)?
    /// Shared by both queues so Move to Trash and pane operations start in enqueue order.
    private let admissionOrder = OperationAdmissionOrder()
    private let tokenRelay = OperationTokenRelay()
    private let progressRegistry = ProgressCoalescerRegistry()
    private var ownerWindow: NSWindow?
    private var operationsPanel: NSPanel?
    private var operationsTable: NSTableView?
    private var aggregateLabel: NSTextField?
    private var aggregateIndicator: NSProgressIndicator?
    private var pauseButton: NSButton?
    private var resumeButton: NSButton?
    private var cancelActiveButton: NSButton?
    private var rows: [OperationRow] = []
    private var completions: [UUID: (FileOperationReport) -> Void] = [:]
    private var paneQueue: FileOperationQueue?
    private var paneCompletions: [UUID: (PaneOperationReport) -> Void] = [:]
    private var paneExecutor: PaneFileOperations?
    private var interactiveRenameTask: Task<Void, Never>?
    private var activeOperationID: UUID?
    private var isQueuePaused = false
    private var isTerminating = false
    private let enqueueSequencer = OperationEnqueueSequencer()
    private var terminationCompletions: [() -> Void] = []
    private var aggregateProgress = FileOperationProgress(completedItems: 0, totalItems: 0, currentPath: nil, bytesCopied: 0)

    private var terminalObservers: [UUID: (FileOperationTerminalSnapshot) -> Void] = [:]
    private(set) var terminalSnapshot = FileOperationTerminalSnapshot(
        generation: 0, id: nil, title: nil, state: nil, isPaneOperation: false
    )

    @discardableResult
    func observeTerminal(_ observer: @escaping (FileOperationTerminalSnapshot) -> Void) -> UUID {
        let id = UUID()
        terminalObservers[id] = observer
        observer(terminalSnapshot)
        return id
    }

    func removeTerminalObserver(_ id: UUID) { terminalObservers.removeValue(forKey: id) }

    private func publishTerminal(_ row: OperationRow) {
        terminalSnapshot = FileOperationTerminalSnapshot(
            generation: terminalSnapshot.generation &+ 1,
            id: row.id,
            title: row.title,
            state: String(describing: row.state),
            isPaneOperation: row.usesPaneQueue
        )
        terminalObservers.values.forEach { $0(terminalSnapshot) }
    }

    private lazy var trackedOperations = TrackedFileOperations(
        base: LocalFileOperations(),
        relay: tokenRelay,
        progressRegistry: progressRegistry,
        onStart: { [weak self] id in
            Task { @MainActor [weak self] in self?.operationStarted(id) }
        },
        onProgress: { [weak self] id, update in
            Task { @MainActor [weak self] in self?.updateProgress(update, for: id) }
        },
        onFinish: { [weak self] id, report in
            Task { @MainActor [weak self] in self?.operationFinished(id, report: report) }
        }
    )
    private lazy var queue = FileOperationQueue(operations: trackedOperations, resolveConflict: { [weak self] conflict in
        guard let self else { return .cancelRemaining }
        return await self.resolve(conflict)
    }, admission: admissionOrder, onOperationWithdrawn: { [weak self, tokenRelay] id in
        // The operation is never performed, so it must not take the next performed one's place.
        tokenRelay.remove(id)
        Task { @MainActor [weak self] in self?.operationFinished(id, report: FileOperationReport(items: [], wasCancelled: true)) }
    })

    var hasPendingOperations: Bool { interactiveRenameTask != nil || rows.contains(where: \.hasUnfinishedWork) }
    var isTransferRunning: Bool {
        rows.contains { $0.hasUnfinishedWork && $0.transferKind.map { _ in true } == true && $0.state == .running }
    }

    /// `mayStart` and `authority` are given for automation API operations: see `withdrawUnpermittedOperations`.
    func run(_ operation: FileOperation, id: UUID = UUID(), in window: NSWindow, mayStart: (@Sendable () -> Bool)? = nil,
             authority: OperationAuthority? = nil,
             completion: @escaping (FileOperationReport) -> Void) {
        guard !isTerminating else {
            completion(FileOperationReport(items: [], wasCancelled: true))
            return
        }
        ownerWindow = window
        let totalItems = Self.itemCount(for: operation)
        let permission = mayStart.map(StartPermission.init)
        rows.append(OperationRow(
            id: id,
            title: Self.title(for: operation),
            totalItems: totalItems,
            progress: FileOperationProgress(completedItems: 0, totalItems: totalItems, currentPath: nil, bytesCopied: 0),
            queueID: id, startPermission: permission, authority: authority
        ))
        completions[id] = completion
        progressRegistry.register(id)
        tokenRelay.register(id)
        pruneDisplayedHistory()
        updateQueueUI()

        enqueueSequencer.submit(id) { [weak self] in
            guard let self else { return }
            guard !isTerminating else {
                if let index = rows.firstIndex(where: { $0.id == id }) {
                    rows[index].state = .cancelled
                    rows[index].hasUnfinishedWork = false
                    rows[index].countsTowardAggregate = false
                    publishTerminal(rows[index])
                }
                progressRegistry.remove(id)
                let completion = completions.removeValue(forKey: id)
                completion?(FileOperationReport(items: [], wasCancelled: true))
                updateQueueUI()
                return
            }
            if isQueuePaused { await queue.pause() }
            _ = await queue.enqueue(operation, id: id, mayStart: permission.map { permission in { permission.stillHolds() } },
                                    authority: authority)
            await refreshQueueSnapshot()
        }
    }
    func configurePaneOperations(_ executor: PaneFileOperations) {
        paneExecutor = executor
        paneQueue = FileOperationQueue(
            paneOperations: executor,
            resolveConflict: { [weak self] conflict in
                guard let self else { return .cancelRemaining }
                return await self.resolve(conflict)
            },
            confirmUnconfirmedName: { [weak self] warning in
                guard let self else { return false }
                return await self.confirm(warning)
            },
            onOperationStarted: { [weak self] id in
                Task { @MainActor [weak self] in self?.operationStarted(id) }
            },
            admission: admissionOrder
        )
    }

    func updatePaneExecutor(_ executor: PaneFileOperations) async {
        paneExecutor = executor
        await paneQueue?.updatePaneExecutor(executor)
    }

    /// The name sheet has been confirmed. Uses the same engine and prompts as a queued
    /// rename, without creating a row or giving Copy/Move's Pause control ownership of it.
    func renameInteractively(_ source: InteractiveRenameSource, to name: String, settings: OperationSettings,
                             in window: NSWindow, completion: @escaping (PaneOperationReport) -> Void) {
        guard !isTerminating, let paneExecutor else { return }
        guard interactiveRenameTask == nil else {
            completion(PaneOperationReport(items: [
                .init(source: source.reference, destination: nil, outcome: .failed(
                    String(localized: "Another rename is in progress. Try again when it finishes.")
                ))
            ], wasCancelled: false))
            return
        }
        ownerWindow = window
        interactiveRenameTask = Task { [weak self, admissionOrder] in
            let report = await paneExecutor.renameInteractively(
                source, to: name, settings: settings, admission: admissionOrder,
                resolveConflict: { [weak self] in await self?.resolve($0) ?? .cancelRemaining },
                confirmUnconfirmedName: { [weak self] in await self?.confirm($0) ?? false }
            )
            guard let self else { return }
            interactiveRenameTask = nil
            if !isTerminating { completion(report) }
            await finishTerminationIfReady()
        }
    }

    func paneTransferControlsState(for location: PaneLocation) -> (visible: Bool, paused: Bool) {
        let transfers = activeTransfers(targeting: location)
        return (!transfers.isEmpty, !transfers.isEmpty && transfers.allSatisfy { $0.state == .paused || $0.individuallyPaused })
    }

    func togglePaneTransfers(at location: PaneLocation) {
        let transfers = activeTransfers(targeting: location)
        guard !transfers.isEmpty else { return }
        let shouldResume = transfers.allSatisfy { $0.state == .paused || $0.individuallyPaused }
        for row in transfers {
            guard let index = rows.firstIndex(where: { $0.id == row.id }) else { continue }
            rows[index].individuallyPaused = !shouldResume
            rows[index].state = shouldResume ? .running : .paused
        }
        updateQueueUI()
        Task {
            for row in transfers {
                guard let queueID = row.queueID else { continue }
                if shouldResume {
                    if row.usesPaneQueue { _ = await paneQueue?.resume(queueID) }
                    else { _ = await queue.resume(queueID) }
                } else {
                    if row.usesPaneQueue { _ = await paneQueue?.pause(queueID) }
                    else { _ = await queue.pause(queueID) }
                }
            }
            await refreshQueueSnapshot()
        }
    }

    func cancelPaneTransfers(at location: PaneLocation) {
        let transfers = activeTransfers(targeting: location)
        guard !transfers.isEmpty else { return }
        for row in transfers {
            guard let index = rows.firstIndex(where: { $0.id == row.id }) else { continue }
            rows[index].cancelRequested = true
            rows[index].state = .cancelled
        }
        updateQueueUI()
        Task {
            for row in transfers {
                guard let queueID = row.queueID else { continue }
                if row.usesPaneQueue { _ = await paneQueue?.cancel(queueID) }
                else { _ = await queue.cancel(queueID) }
            }
            await refreshQueueSnapshot()
        }
    }

    private func activeTransfers(targeting location: PaneLocation) -> [OperationRow] {
        guard case .local(let paneURL) = location else { return [] }
        let root = paneURL.standardizedFileURL.pathComponents
        return rows.filter { row in
            guard row.hasUnfinishedWork, case .some = row.transferKind,
                  row.state == .running || row.state == .paused,
                  case .some(.local(let destinationURL)) = row.destination else { return false }
            let destination = destinationURL.standardizedFileURL.pathComponents
            return destination.count >= root.count && destination.prefix(root.count).elementsEqual(root)
        }
    }

    /// `mayStart` and `authority` are given for automation API operations: see `withdrawUnpermittedOperations`.
    func run(_ operation: PaneOperation, in window: NSWindow, mayStart: (@Sendable () -> Bool)? = nil,
             authority: OperationAuthority? = nil,
             completion: @escaping (PaneOperationReport) -> Void) {
        guard !isTerminating, let paneQueue else {
            completion(PaneOperationReport(items: [], wasCancelled: true))
            return
        }
        ownerWindow = window
        let id = operation.id
        let totalItems = operation.itemCount
        let transferKind: PaneOperationKind?
        switch operation.kind {
        case .copy, .move: transferKind = operation.kind
        default: transferKind = nil
        }
        let permission = mayStart.map(StartPermission.init)
        rows.append(OperationRow(
            id: id, title: Self.title(for: operation), totalItems: totalItems,
            progress: FileOperationProgress(completedItems: 0, totalItems: totalItems, currentPath: nil, bytesCopied: 0),
            transferKind: transferKind, destination: operation.destination, queueID: id, usesPaneQueue: true,
            startPermission: permission, authority: authority
        ))
        paneCompletions[id] = completion
        pruneDisplayedHistory()
        updateQueueUI()
        enqueueSequencer.submit(id) { [weak self] in
            guard let self else { return }
            guard !isTerminating else {
                if let index = rows.firstIndex(where: { $0.id == id }) {
                    rows[index].state = .cancelled
                    rows[index].hasUnfinishedWork = false
                    rows[index].countsTowardAggregate = false
                    publishTerminal(rows[index])
                }
                let completion = paneCompletions.removeValue(forKey: id)
                completion?(PaneOperationReport(items: [], wasCancelled: true))
                updateQueueUI()
                return
            }
            if isQueuePaused { await paneQueue.pause() }
            _ = await paneQueue.enqueue(operation, id: id, mayStart: permission.map { permission in { permission.stillHolds() } },
                                        authority: authority)
            // The chain orders enqueues only; monitoring lasts until the operation ends.
            Task { [weak self] in await self?.monitorPaneOperation(id) }
        }
    }

    private func monitorPaneOperation(_ id: UUID) async {
        guard let paneQueue else { return }
        while !Task.isCancelled {
            guard let snapshot = await paneQueue.paneSnapshot(),
                  let operation = snapshot.operations.first(where: { $0.id == id }) else { return }
            if let index = rows.firstIndex(where: { $0.id == id }) {
                let wasRunning = rows[index].state == .running
                rows[index].progress = operation.progress
                rows[index].state = operation.state
                if operation.state == .running || operation.state == .paused { activeOperationID = id }
                if operation.state == .running && !wasRunning {
                    announce(String(localized: "Operation started: \(rows[index].title)"))
                }
            }
            aggregateProgress = snapshot.progress
            updateQueueUI()
            switch operation.state {
            case .completed, .failed, .cancelled:
                guard let report = operation.report else { return }
                if let index = rows.firstIndex(where: { $0.id == id }) {
                    rows[index].countsTowardAggregate = false
                    rows[index].hasUnfinishedWork = false
                    rows[index].state = Self.state(for: report)
                    publishTerminal(rows[index])
                }
                if activeOperationID == id { activeOperationID = nil }
                let failed = report.items.contains { if case .failed = $0.outcome { true } else if case .unsupported = $0.outcome { true } else { false } }
                let announcement = failed
                    ? String(localized: "Operation failed")
                    : (report.wasCancelled ? String(localized: "Operation cancelled") : String(localized: "Operation finished"))
                announce(announcement, priority: failed ? .high : .medium)
                let completion = paneCompletions.removeValue(forKey: id)
                updateQueueUI()
                completion?(report)
                pruneDisplayedHistory()
                updateQueueUI()
                await paneQueue.waitUntilFinished(id)
                // Monitors run concurrently; discarding every terminal entry could hide another monitor's report.
                await paneQueue.discardPaneCompletedEntry(id)
                await refreshQueueSnapshot()
                await finishTerminationIfReady()
                return
            case .queued, .running, .paused:
                try? await Task.sleep(nanoseconds: 75_000_000)
            }
        }
    }

    func toggleOperations(in window: NSWindow) {
        ownerWindow = window
        ensureOperationsPanel()
        if operationsPanel?.isVisible == true { operationsPanel?.orderOut(nil) }
        else { showOperationsPanel() }
    }

    func cancelOperationsForTermination(completion: @escaping () -> Void) {
        isTerminating = true
        admissionOrder.freeze()
        interactiveRenameTask?.cancel()
        cancelOutstandingConflict()
        terminationCompletions.append(completion)
        isQueuePaused = true
        updateQueueUI()
        Task { [weak self] in
            guard let self else { return }
            await enqueueSequencer.waitUntilAllEnqueued()
            await queue.pause()
            let snapshot = await queue.snapshot()
            for operation in snapshot.operations where Self.isPending(operation.state) {
                if let index = rows.firstIndex(where: { $0.queueID == operation.id }) {
                    rows[index].cancelRequested = true
                    rows[index].state = .cancelled
                    if operation.state == .queued {
                        rows[index].hasUnfinishedWork = false
                        rows[index].countsTowardAggregate = false
                    }
                }
                _ = await queue.cancel(operation.id)
            }
            for operation in snapshot.operations {
                await queue.waitUntilFinished(operation.id)
            }
            await queue.discardCompletedEntries()
            await paneQueue?.pause()
            if let paneSnapshot = await paneQueue?.paneSnapshot() {
                for operation in paneSnapshot.operations where Self.isPending(operation.state) {
                    if let index = rows.firstIndex(where: { $0.queueID == operation.id }) {
                        rows[index].cancelRequested = true
                        rows[index].state = .cancelled
                    }
                    _ = await paneQueue?.cancel(operation.id)
                }
                for operation in paneSnapshot.operations { await paneQueue?.waitUntilFinished(operation.id) }
                await paneQueue?.discardPaneCompletedEntries()
            }
            tokenRelay.clear()
            await refreshQueueSnapshot()
            await finishTerminationIfReady()
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === operationsPanel else { return true }
        if isTerminating { return true }
        sender.orderOut(nil)
        return false
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let item = rows[row]
        let identifier = tableColumn?.identifier ?? NSUserInterfaceItemIdentifier("operation-name")
        let text = NSTextField(labelWithString: "")
        text.lineBreakMode = .byTruncatingMiddle
        text.font = .systemFont(ofSize: 12)
        text.setAccessibilityIdentifier("operation-queue-cell-\(identifier.rawValue)-\(row)")
        switch identifier.rawValue {
        case "operation-state":
            text.stringValue = item.cancelRequested && item.hasUnfinishedWork ? String(localized: "Cancelling…") : Self.stateTitle(item.state)
        case "operation-progress":
            let percent = item.totalItems > 0 ? Int((Double(item.progress.completedItems) / Double(item.totalItems) * 100).rounded()) : 0
            if item.hasUnfinishedWork {
                let bytesPerSecond = item.smoothedBytesPerSecond ?? 0
                let rate = String.localizedStringWithFormat(
                    String(localized: "%@/s"),
                    ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file)
                )
                text.stringValue = String.localizedStringWithFormat(String(localized: "%1$lld%% · %2$@"), Int64(percent), rate)
            } else {
                text.stringValue = String.localizedStringWithFormat(String(localized: "%lld%%"), Int64(percent))
            }
        case "operation-name": text.stringValue = item.title
        case "operation-options":
            let pause = NSButton(title: item.state == .paused || item.individuallyPaused ? String(localized: "Resume") : String(localized: "Pause"),
                                 target: self, action: #selector(toggleOperationPause(_:)))
            pause.bezelStyle = .smallSquare
            pause.identifier = NSUserInterfaceItemIdentifier("\(item.id.uuidString):pause")
            pause.setAccessibilityIdentifier("operation-\(item.id.uuidString)-pause")
            pause.setAccessibilityLabel(pause.title)
            pause.isEnabled = item.state == .running || item.state == .paused || item.state == .queued
            let cancel = NSButton(title: String(localized: "Cancel"), target: self, action: #selector(cancelOperation(_:)))
            cancel.bezelStyle = .smallSquare
            cancel.identifier = NSUserInterfaceItemIdentifier("\(item.id.uuidString):cancel")
            cancel.setAccessibilityIdentifier("operation-\(item.id.uuidString)-cancel")
            cancel.setAccessibilityLabel(cancel.title)
            cancel.isEnabled = item.hasUnfinishedWork
            let removeLabel = String(localized: "Remove queued operation")
            let remove = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: removeLabel) ?? NSImage(),
                                  target: self, action: #selector(removeQueuedOperation(_:)))
            remove.bezelStyle = .smallSquare
            remove.identifier = NSUserInterfaceItemIdentifier("\(item.id.uuidString):remove")
            remove.setAccessibilityIdentifier("operation-\(item.id.uuidString)-remove")
            remove.setAccessibilityLabel(removeLabel)
            remove.toolTip = removeLabel
            remove.isEnabled = item.state == .queued
            let stack = NSStackView(views: [pause, cancel, remove])
            stack.orientation = .horizontal
            stack.spacing = 3
            return stack
        default: text.stringValue = item.title
        }
        return text
    }

    @objc private func pauseQueue(_ sender: Any?) {
        guard !isQueuePaused else { return }
        isQueuePaused = true
        if let activeOperationID, let index = rows.firstIndex(where: { $0.id == activeOperationID }) { rows[index].state = .paused }
        updateQueueUI()
        Task {
            await queue.pause()
            await paneQueue?.pause()
            await refreshQueueSnapshot()
        }
    }

    @objc private func resumeQueue(_ sender: Any?) {
        guard isQueuePaused else { return }
        isQueuePaused = false
        if let activeOperationID, let index = rows.firstIndex(where: { $0.id == activeOperationID }), rows[index].state == .paused { rows[index].state = .running }
        updateQueueUI()
        Task {
            await queue.resume()
            await paneQueue?.resume()
            await refreshQueueSnapshot()
        }
    }

    @objc private func cancelActive(_ sender: Any?) {
        guard let activeOperationID, let row = rows.first(where: { $0.id == activeOperationID }), let queueID = row.queueID else { return }
        if let index = rows.firstIndex(where: { $0.id == activeOperationID }) {
            rows[index].cancelRequested = true
            rows[index].state = .cancelled
        }
        cancelActiveButton?.isEnabled = false
        updateQueueUI()
        Task {
            if row.usesPaneQueue { _ = await paneQueue?.cancel(queueID) }
            else { _ = await queue.cancel(queueID) }
            await refreshQueueSnapshot()
        }
    }
    private func operationID(from sender: Any?) -> UUID? {
        guard let button = sender as? NSButton,
              let raw = button.identifier?.rawValue.split(separator: ":").first else { return nil }
        return UUID(uuidString: String(raw))
    }

    @objc private func toggleOperationPause(_ sender: Any?) {
        guard let id = operationID(from: sender), let row = rows.first(where: { $0.id == id }) else { return }
        setRow(id, paused: !(row.state == .paused || row.individuallyPaused))
    }

    /// Pauses or resumes one operation; the task reports whether its queue accepted the control.
    /// `permitted` (automation API controls) is asked again in the turn that sends the control
    /// to the queue, which can be later than this call; a refusal puts the row back.
    @discardableResult
    private func setRow(_ id: UUID, paused: Bool, permitted: (() -> Bool)? = nil) -> Task<Bool, Never>? {
        guard let index = rows.firstIndex(where: { $0.id == id }), let queueID = rows[index].queueID else { return nil }
        let row = rows[index]
        let shouldResume = !paused
        rows[index].individuallyPaused = !shouldResume
        if row.state != .queued { rows[index].state = shouldResume ? .running : .paused }
        updateQueueUI()
        return enqueueSequencer.control(queueID) { [self] in
            if let permitted, !permitted() {
                if let index = rows.firstIndex(where: { $0.id == id }) { rows[index].individuallyPaused = row.individuallyPaused }
                await refreshQueueSnapshot()
                return false
            }
            let accepted: Bool?
            if row.usesPaneQueue {
                if shouldResume { accepted = await paneQueue?.resume(queueID) }
                else { accepted = await paneQueue?.pause(queueID) }
            } else {
                if shouldResume { accepted = await queue.resume(queueID) }
                else { accepted = await queue.pause(queueID) }
            }
            await refreshQueueSnapshot()
            return accepted ?? false
        }
    }

    @objc private func cancelOperation(_ sender: Any?) {
        guard let id = operationID(from: sender) else { return }
        cancelRow(id)
    }

    @discardableResult
    private func cancelRow(_ id: UUID, permitted: (() -> Bool)? = nil) -> Task<Bool, Never>? {
        guard let index = rows.firstIndex(where: { $0.id == id }),
              let queueID = rows[index].queueID, !rows[index].cancelRequested else { return nil }
        // Cancelling the queue task dismisses its own conflict prompt. A rename can have a
        // different prompt waiting at the same time.
        if rows[index].state == .queued && !rows[index].usesPaneQueue { tokenRelay.remove(id) }
        rows[index].cancelRequested = true
        rows[index].state = .cancelled
        updateQueueUI()
        let usesPaneQueue = rows[index].usesPaneQueue
        return enqueueSequencer.control(queueID) { [self] in
            if let permitted, !permitted() {
                if let index = rows.firstIndex(where: { $0.id == id }) { rows[index].cancelRequested = false }
                await refreshQueueSnapshot()
                return false
            }
            let accepted = usesPaneQueue ? await paneQueue?.cancel(queueID) : await queue.cancel(queueID)
            await refreshQueueSnapshot()
            return accepted ?? false
        }
    }

    @objc private func removeQueuedOperation(_ sender: Any?) {
        guard let id = operationID(from: sender) else { return }
        removeQueuedRow(id)
    }

    /// Removes a still-queued operation; the task reports whether it was removed.
    @discardableResult
    private func removeQueuedRow(_ id: UUID, permitted: (() -> Bool)? = nil) -> Task<Bool, Never>? {
        guard let index = rows.firstIndex(where: { $0.id == id }),
              let queueID = rows[index].queueID, rows[index].state == .queued else { return nil }
        // An operation whose enqueue has not begun is dropped now, before it reaches its queue.
        if enqueueSequencer.dropUnenqueued(queueID) {
            forgetRemovedOperation(id)
            return Task { true }
        }
        let usesPaneQueue = rows[index].usesPaneQueue
        let removal = enqueueSequencer.control(queueID) { [self] in
            if let permitted, !permitted() { return false }
            if usesPaneQueue { return await paneQueue?.removeQueued(queueID) ?? false }
            return await queue.removeQueued(queueID)
        }
        return Task {
            // It started first; show its real state instead of a stale Queued row.
            guard await removal.value else { await refreshQueueSnapshot(); return false }
            forgetRemovedOperation(id)
            return true
        }
    }

    /// Withdraws every automation API operation that has not started and no longer has the
    /// permission it was queued under. Called in the main-thread turn in which a switch in
    /// Settings > Automation was turned off. Each such row's permission is asked here, which
    /// settles its answer for good; its queue asks the same permission immediately before it
    /// would start the operation, and is told here to end it now. A running operation is not
    /// cancelled: its authority is asked here too, which settles what it has lost, and it stops
    /// before its next change, or asks before its next overwrite, by itself (`OperationAuthority`).
    /// Operations the user started carry no permission and are never touched.
    func withdrawUnpermittedOperations() {
        for row in rows where row.hasUnfinishedWork {
            _ = row.authority?.mayActUnattended()
            guard let permission = row.startPermission, !permission.stillHolds(), let queueID = row.queueID else { continue }
            let usesPaneQueue = row.usesPaneQueue
            // After the row's enqueue, like a row control; an operation that started first stays.
            enqueueSequencer.control(queueID) { [self] in
                let withdrawn = usesPaneQueue ? await paneQueue?.withdrawQueued(queueID) : await queue.withdrawQueued(queueID)
                await refreshQueueSnapshot()
                return withdrawn ?? false
            }
        }
    }

    /// Whether an operation an automation client queued has not finished.
    var hasUnfinishedAutomationOperation: Bool { rows.contains { $0.hasUnfinishedWork && $0.startPermission != nil } }

    /// The rows of the Operations window, for the automation API.
    var automationOperations: [AutomationLiveOperation] {
        rows.map {
            AutomationLiveOperation(id: $0.id, title: $0.title, state: $0.state, progress: $0.progress,
                                    bytesPerSecond: $0.hasUnfinishedWork ? $0.smoothedBytesPerSecond : nil)
        }
    }

    /// Applies an Operations-row control on behalf of the automation API, under the rules of the
    /// row's buttons. The caller has authorized the request in this turn; a control reaches its
    /// queue in a later turn, in order with the row's enqueue and earlier controls, and
    /// `permitted` is asked again there, directly before the queue is told. Only a row a client
    /// queued is controlled: a row of the user's carries no permission and no authority, so
    /// resuming it for a client would start work that no switch withdraws or stops.
    func controlOperation(_ id: UUID, action: AutomationOperationAction, permitted: @escaping () -> Bool) async -> Bool {
        guard let row = rows.first(where: { $0.id == id }), row.startPermission != nil else { return false }
        switch action {
        case .pause, .resume:
            guard row.hasUnfinishedWork, row.state == .running || row.state == .paused || row.state == .queued else { return false }
            let isPaused = row.state == .paused || row.individuallyPaused
            if isPaused == (action == .pause) { return true }
            return await setRow(id, paused: action == .pause, permitted: permitted)?.value ?? false
        case .cancel:
            guard row.hasUnfinishedWork else { return false }
            return await cancelRow(id, permitted: permitted)?.value ?? false
        case .remove:
            return await removeQueuedRow(id, permitted: permitted)?.value ?? false
        }
    }

    private func forgetRemovedOperation(_ id: UUID) {
        rows.removeAll { $0.id == id }
        completions.removeValue(forKey: id)
        tokenRelay.remove(id)
        paneCompletions.removeValue(forKey: id)
        progressRegistry.remove(id)
        updateQueueUI()
    }

    private func operationStarted(_ id: UUID) {
        activeOperationID = id
        if let index = rows.firstIndex(where: { $0.id == id }) {
            let wasActive = rows[index].state == .running || rows[index].state == .paused
            rows[index].state = isQueuePaused ? .paused : .running
            if !wasActive { announce(String(localized: "Operation started: \(rows[index].title)")) }
        }
        updateQueueUI()
        Task { [weak self] in await self?.refreshQueueSnapshot() }
    }
    private func announce(_ message: String, priority: NSAccessibilityPriorityLevel = .medium) {
        guard let ownerWindow else { return }
        NSAccessibility.post(element: ownerWindow, notification: .announcementRequested,
                             userInfo: [.announcement: message, .priority: priority.rawValue])
    }


    private func updateProgress(_ update: FileOperationProgress, for id: UUID) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].progress = update
        updateSpeed(for: index)
        Task { [weak self] in await self?.refreshQueueSnapshot() }
        updateQueueUI()
    }
    private func updateSpeed(for index: Int) {
        let now = ProcessInfo.processInfo.systemUptime
        let deltaBytes = rows[index].progress.bytesCopied - rows[index].lastSpeedBytes
        let elapsed = now - rows[index].lastSpeedTime
        if deltaBytes > 0, elapsed > 0 {
            let instant = Double(deltaBytes) / elapsed
            rows[index].smoothedBytesPerSecond = rows[index].smoothedBytesPerSecond.map { $0 * 0.65 + instant * 0.35 } ?? instant
            rows[index].lastSpeedBytes = rows[index].progress.bytesCopied
            rows[index].lastSpeedTime = now
        }
    }

    private func operationFinished(_ id: UUID, report: FileOperationReport) {
        if let final = progressRegistry.flush(id) { updateProgress(final, for: id) }
        progressRegistry.remove(id)
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].countsTowardAggregate = false
        rows[index].hasUnfinishedWork = false
        rows[index].state = Self.state(for: report)
        publishTerminal(rows[index])
        if activeOperationID == id { activeOperationID = nil }
        let failed = report.items.contains { if case .failed = $0.outcome { true } else { false } }
        let announcement = failed
            ? String(localized: "Operation failed")
            : (report.wasCancelled ? String(localized: "Operation cancelled") : String(localized: "Operation finished"))
        announce(announcement, priority: failed ? .high : .medium)
        let completion = completions.removeValue(forKey: id)
        updateQueueUI()
        completion?(report)
        pruneDisplayedHistory()
        updateQueueUI()
        Task { [weak self] in
            guard let self else { return }
            await queue.waitUntilFinished(id)
            await queue.discardCompletedEntries()
            await refreshQueueSnapshot()
            await finishTerminationIfReady()
        }
    }

    private func refreshQueueSnapshot() async {
        let local = await queue.snapshot()
        let pane = await paneQueue?.paneSnapshot()
        if let pane {
            aggregateProgress = FileOperationProgress(
                completedItems: local.progress.completedItems + pane.progress.completedItems,
                totalItems: local.progress.totalItems + pane.progress.totalItems,
                currentPath: pane.progress.currentPath ?? local.progress.currentPath,
                bytesCopied: local.progress.bytesCopied + pane.progress.bytesCopied
            )
        } else if local.progress.totalItems > 0 { aggregateProgress = local.progress }
        // Snapshots are read across suspensions; a row finished meanwhile keeps its terminal state.
        for operation in local.operations {
            guard let row = rows.first(where: { $0.queueID == operation.id }), row.hasUnfinishedWork,
                  let index = rows.firstIndex(where: { $0.id == row.id }) else { continue }
            rows[index].state = rows[index].cancelRequested ? .cancelled : operation.state
            if let progress = operation.progress { rows[index].progress = progress }
            rows[index].smoothedBytesPerSecond = operation.speedBytesPerSecond
        }
        for operation in pane?.operations ?? [] {
            guard let row = rows.first(where: { $0.queueID == operation.id }), row.hasUnfinishedWork,
                  let index = rows.firstIndex(where: { $0.id == row.id }) else { continue }
            rows[index].state = rows[index].cancelRequested ? .cancelled : operation.state
            rows[index].progress = operation.progress
            rows[index].smoothedBytesPerSecond = operation.speedBytesPerSecond
        }
        if let active = local.operations.first(where: { $0.state == .running || $0.state == .paused }),
           let row = rows.first(where: { $0.queueID == active.id }) { activeOperationID = row.id }
        else if let active = pane?.operations.first(where: { $0.state == .running || $0.state == .paused }) {
            activeOperationID = active.id
        }
        updateQueueUI()
    }

    private func finishTerminationIfReady() async {
        let local = await queue.snapshot()
        let pane = await paneQueue?.paneSnapshot()
        guard local.operations.allSatisfy({ !Self.isPending($0.state) }),
              (pane?.operations ?? []).allSatisfy({ !Self.isPending($0.state) }),
              interactiveRenameTask == nil,
              !terminationCompletions.isEmpty else { return }
        let completions = terminationCompletions
        terminationCompletions.removeAll()
        completions.forEach { $0() }
    }

    private func pruneDisplayedHistory() {
        while rows.filter({ !$0.hasUnfinishedWork }).count > 20 {
            guard let index = rows.firstIndex(where: { !$0.hasUnfinishedWork }) else { break }
            let removed = rows.remove(at: index)
            progressRegistry.remove(removed.id)
            completions.removeValue(forKey: removed.id)
        }
    }

    private func ensureOperationsPanel() {
        guard operationsPanel == nil else { return }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 720, height: 350), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        panel.title = String(localized: "Operations")
        panel.isReleasedWhenClosed = false
        panel.delegate = self

        let pause = NSButton(title: String(localized: "Pause"), target: self, action: #selector(pauseQueue(_:)))
        pause.bezelStyle = .rounded
        pause.setAccessibilityIdentifier("operation-queue-pause")
        pause.setAccessibilityLabel(pause.title)
        pause.setAccessibilityHelp(String(localized: "Pause queued file operations"))
        let resume = NSButton(title: String(localized: "Resume"), target: self, action: #selector(resumeQueue(_:)))
        resume.bezelStyle = .rounded
        resume.setAccessibilityIdentifier("operation-queue-resume")
        resume.setAccessibilityLabel(resume.title)
        resume.setAccessibilityHelp(String(localized: "Resume queued file operations"))
        let cancel = NSButton(title: String(localized: "Cancel Active"), target: self, action: #selector(cancelActive(_:)))
        cancel.bezelStyle = .rounded
        cancel.setAccessibilityIdentifier("operation-queue-cancel-active")
        cancel.setAccessibilityLabel(cancel.title)
        cancel.setAccessibilityHelp(String(localized: "Cancel the active file operation"))
        let controls = NSStackView(views: [pause, resume, cancel])
        controls.orientation = .horizontal
        controls.spacing = 8
        controls.alignment = .centerY

        let aggregate = NSTextField(labelWithString: String(localized: "Aggregate operation progress"))
        aggregate.setAccessibilityIdentifier("operation-queue-aggregate")
        aggregate.setAccessibilityLabel(String(localized: "Aggregate operation progress"))
        let indicator = NSProgressIndicator()
        indicator.isIndeterminate = false
        indicator.minValue = 0
        indicator.maxValue = 1
        indicator.doubleValue = 0
        indicator.setAccessibilityIdentifier("operation-queue-progress")

        let table = NSTableView()
        table.setAccessibilityIdentifier("operation-queue-table")
        table.setAccessibilityLabel(String(localized: "Operation queue"))
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 28
        table.dataSource = self
        table.delegate = self
        for (identifier, title, width) in [
            ("operation-name", String(localized: "Operation"), 240.0),
            ("operation-state", String(localized: "State"), 90.0),
            ("operation-progress", String(localized: "Progress"), 150.0),
            ("operation-options", String(localized: "Options"), 185.0)
        ] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
            column.title = title
            column.width = width
            table.addTableColumn(column)
        }
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        let stack = NSStackView(views: [controls, aggregate, indicator, scroll])
        stack.orientation = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        panel.contentView?.addSubview(stack)
        panel.initialFirstResponder = table
        table.nextKeyView = pause
        pause.nextKeyView = resume
        resume.nextKeyView = cancel
        cancel.nextKeyView = table
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: panel.contentView!.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: panel.contentView!.trailingAnchor),
            stack.topAnchor.constraint(equalTo: panel.contentView!.topAnchor),
            stack.bottomAnchor.constraint(equalTo: panel.contentView!.bottomAnchor),
            controls.heightAnchor.constraint(equalToConstant: 28),
            indicator.heightAnchor.constraint(equalToConstant: 12)
        ])
        operationsPanel = panel
        operationsTable = table
        aggregateLabel = aggregate
        aggregateIndicator = indicator
        pauseButton = pause
        resumeButton = resume
        cancelActiveButton = cancel
        updateQueueUI()
    }

    private func showOperationsPanel() {
        operationsPanel?.orderFront(nil)
    }

    private func updateQueueUI() {
        operationsTable?.reloadData()
        let progress = aggregateProgress
        let byteText = ByteCountFormatter.string(fromByteCount: progress.bytesCopied, countStyle: .file)
        aggregateLabel?.stringValue = String.localizedStringWithFormat(
            String(localized: "%1$lld of %2$lld items completed · %3$@"),
            Int64(progress.completedItems), Int64(progress.totalItems), byteText
        )
        aggregateIndicator?.doubleValue = progress.totalItems > 0 ? Double(progress.completedItems) / Double(progress.totalItems) : 0
        pauseButton?.isEnabled = !isQueuePaused
        resumeButton?.isEnabled = isQueuePaused
        let canCancel = activeOperationID.flatMap { id in rows.first(where: { $0.id == id }) }
            .map { !$0.cancelRequested && $0.queueID != nil } ?? false
        cancelActiveButton?.isEnabled = canCancel
        onActivityChange?()
    }

    private func resolve(_ conflict: FileConflict) async -> ConflictResolution {
        await presentConflict(named: conflict.destination.lastPathComponent,
                              sourceInfo: conflict.sourceInfo, destinationInfo: conflict.destinationInfo,
                              allowsKeepBoth: true, isTypeMismatch: conflict.isTypeMismatch,
                              canOverwrite: conflict.canOverwrite, isAskedAgain: conflict.isAskedAgain)
    }
    private func resolve(_ conflict: PaneFileConflict) async -> ConflictResolution {
        let target: String = switch conflict.destination {
        case .local(let url): url.lastPathComponent
        case .archive(_, let path), .remote(_, let path): (path as NSString).lastPathComponent
        }
        return await presentConflict(named: target,
                                     sourceInfo: conflict.sourceInfo, destinationInfo: conflict.destinationInfo,
                                     allowsKeepBoth: conflict.allowsKeepBoth, isTypeMismatch: conflict.isTypeMismatch,
                                     canOverwrite: conflict.canOverwrite, isAskedAgain: conflict.isAskedAgain,
                                     serverCannotReplace: conflict.serverCannotReplace)
    }

    /// Asks before a rename whose new name the server cannot show to be unused. Every such
    /// rename gets this sheet, also one an automation client asked for with every switch on. It
    /// waits its turn behind other conflict sheets; cancelling the operation or quitting answers Cancel.
    private func confirm(_ warning: PaneUnconfirmedName) async -> Bool {
        guard !isTerminating else { return false }
        return await conflictPrompts.request(ConflictPrompt(
            name: warning.name, sourceInfo: nil, destinationInfo: nil,
            allowsKeepBoth: false, isTypeMismatch: false, canOverwrite: false, warnsOfUnconfirmedName: true
        )) == .replace
    }

    private func showUnconfirmedNameSheet(_ request: SerialPromptQueue<ConflictPrompt, ConflictResolution>.Request,
                                          in ownerWindow: NSWindow) {
        let name = request.prompt.name
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "This server cannot confirm that “\(name)” is unused")
        alert.informativeText = String(localized: "If you continue, the rename might replace an existing item with that name.")
        let proceed = alert.addButton(withTitle: String(localized: "Continue"))
        proceed.setAccessibilityIdentifier("operation-unconfirmed-name-continue")
        // Return must not confirm a rename that may replace something.
        proceed.keyEquivalent = ""
        let cancel = alert.addButton(withTitle: String(localized: "Cancel"))
        cancel.setAccessibilityIdentifier("operation-unconfirmed-name-cancel")
        cancel.keyEquivalent = "\u{1b}"
        visibleConflict = (request.id, alert, ownerWindow)
        alert.beginSheetModal(for: ownerWindow) { [weak self] response in
            guard let self, self.visibleConflict?.id == request.id else { return }
            self.visibleConflict = nil
            self.conflictPrompts.answer(request.id, with: response == .alertFirstButtonReturn ? .replace : .cancelRemaining)
        }
    }

    private struct ConflictChoice {
        let title: String
        let identifier: String
        let once: ConflictResolution
        let all: ConflictResolution
    }

    /// Queues one conflict behind any earlier conflict sheet. "Apply to all" turns Overwrite/Skip/Keep Both
    /// into the operation-wide variant; Overwrite All Older is always operation-wide.
    private func presentConflict(named name: String, sourceInfo: ConflictItemInfo?, destinationInfo: ConflictItemInfo?,
                                 allowsKeepBoth: Bool, isTypeMismatch: Bool, canOverwrite: Bool,
                                 isAskedAgain: Bool, serverCannotReplace: Bool = false) async -> ConflictResolution {
        guard !isTerminating else { return .cancelRemaining }
        return await conflictPrompts.request(ConflictPrompt(
            name: name, sourceInfo: sourceInfo, destinationInfo: destinationInfo,
            allowsKeepBoth: allowsKeepBoth, isTypeMismatch: isTypeMismatch, canOverwrite: canOverwrite,
            isAskedAgain: isAskedAgain, serverCannotReplace: serverCannotReplace
        ))
    }

    private func showConflictSheet(_ request: SerialPromptQueue<ConflictPrompt, ConflictResolution>.Request) {
        let prompt = request.prompt
        guard !isTerminating, let ownerWindow else {
            conflictPrompts.answer(request.id, with: .cancelRemaining)
            return
        }
        if prompt.warnsOfUnconfirmedName {
            showUnconfirmedNameSheet(request, in: ownerWindow)
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "An item already exists")
        let explanation: String
        if prompt.isTypeMismatch {
            explanation = String(localized: "“%1$@” already exists at the destination as a different kind of item. A file and a folder cannot replace each other.")
        } else if prompt.serverCannotReplace {
            explanation = String(localized: "“%1$@” already exists, and this server cannot replace a file safely. Choose whether to skip this item, keep both items, or cancel.")
        } else if !prompt.canOverwrite {
            explanation = String(localized: "“%1$@” already exists and a rename cannot replace it here. Choose whether to skip this item, keep both items, or cancel.")
        } else {
            explanation = String(localized: "“%1$@” already exists at the destination. Choose whether to overwrite it, skip this item, keep both items, or cancel the remaining operation.")
        }
        alert.informativeText = String.localizedStringWithFormat(explanation, prompt.name)
        if prompt.isAskedAgain {
            alert.messageText = String(localized: "The existing item changed")
            alert.informativeText = String(localized: "The item at the destination changed after you chose to overwrite it, so nothing was replaced. Its current details are shown below.")
                + "\n\n" + alert.informativeText
        }
        alert.accessoryView = Self.conflictDetailsView(source: prompt.sourceInfo, destination: prompt.destinationInfo)
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = String(localized: "Apply to all remaining conflicts in this operation")
        alert.suppressionButton?.setAccessibilityIdentifier("operation-conflict-apply-to-all")
        var choices: [ConflictChoice] = []
        if prompt.canOverwrite {
            choices.append(ConflictChoice(title: String(localized: "Overwrite"), identifier: "operation-conflict-overwrite",
                                          once: .replace, all: .replaceAll))
        }
        choices.append(ConflictChoice(title: String(localized: "Skip"), identifier: "operation-conflict-skip",
                                      once: .skip, all: .skipAll))
        if prompt.allowsKeepBoth {
            choices.append(ConflictChoice(title: String(localized: "Keep Both"), identifier: "operation-conflict-keep-both",
                                          once: .keepBoth, all: .keepBothAll))
        }
        if prompt.canOverwrite, prompt.sourceInfo?.modificationDate != nil, prompt.destinationInfo?.modificationDate != nil {
            choices.append(ConflictChoice(title: String(localized: "Overwrite All Older"),
                                          identifier: "operation-conflict-overwrite-older",
                                          once: .replaceAllOlder, all: .replaceAllOlder))
        }
        choices.append(ConflictChoice(title: String(localized: "Cancel"), identifier: "operation-conflict-cancel",
                                      once: .cancelRemaining, all: .cancelRemaining))
        for choice in choices {
            let button = alert.addButton(withTitle: choice.title)
            button.setAccessibilityIdentifier(choice.identifier)
            if choice.once == .cancelRemaining { button.keyEquivalent = "\u{1b}" }
        }
        visibleConflict = (request.id, alert, ownerWindow)
        alert.beginSheetModal(for: ownerWindow) { [weak self] response in
            guard let self, self.visibleConflict?.id == request.id else { return }
            self.visibleConflict = nil
            let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            guard choices.indices.contains(index) else {
                self.conflictPrompts.answer(request.id, with: .cancelRemaining)
                return
            }
            let applyToAll = alert.suppressionButton?.state == .on
            self.conflictPrompts.answer(request.id, with: applyToAll ? choices[index].all : choices[index].once)
        }
    }

    private func dismissConflictSheet(_ id: UUID) {
        guard let shown = visibleConflict, shown.id == id else { return }
        visibleConflict = nil
        shown.alert.window.orderOut(nil)
        shown.window.endSheet(shown.alert.window, returnCode: .alertThirdButtonReturn)
    }

    private static let conflictDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .medium
        return formatter
    }()

    private static func conflictDetailsView(source: ConflictItemInfo?, destination: ConflictItemInfo?) -> NSView {
        func describe(_ info: ConflictItemInfo?, other: ConflictItemInfo?) -> String {
            guard let info else { return String(localized: "Size and date unavailable") }
            let formatter = ByteCountFormatter()
            formatter.countStyle = .file
            formatter.includesActualByteCount = true
            var parts = [info.isDirectory ? String(localized: "Folder")
                         : info.size.map { formatter.string(fromByteCount: $0) } ?? String(localized: "Size unavailable")]
            if let date = info.modificationDate {
                parts.append(conflictDateFormatter.string(from: date))
                // Dates show whole seconds, so only a visible difference is marked.
                if let otherDate = other?.modificationDate, date.timeIntervalSince(otherDate) >= 1 {
                    parts.append(String(localized: "newer"))
                }
            }
            return parts.joined(separator: " · ")
        }
        let rows: [(String, String, String)] = [
            (String(localized: "Source:"), describe(source, other: destination), "operation-conflict-source-details"),
            (String(localized: "Destination:"), describe(destination, other: source), "operation-conflict-destination-details")
        ]
        let grid = NSGridView(views: rows.map { title, value, identifier in
            let label = NSTextField(labelWithString: title)
            label.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
            let detail = NSTextField(wrappingLabelWithString: value)
            detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            detail.setAccessibilityIdentifier(identifier)
            detail.preferredMaxLayoutWidth = 280
            return [label, detail]
        })
        grid.rowSpacing = 4
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.frame = NSRect(x: 0, y: 0, width: 380, height: grid.fittingSize.height)
        return grid
    }

    /// Answers every waiting conflict with Cancel and closes the visible conflict sheet.
    private func cancelOutstandingConflict() {
        conflictPrompts.cancelAll()
    }

    private static func isPending(_ state: FileOperationQueueState) -> Bool {
        switch state {
        case .queued, .running, .paused: return true
        case .completed, .failed, .cancelled: return false
        }
    }

    private static func itemCount(for operation: FileOperation) -> Int {
        switch operation {
        case .copy(let sources, _), .move(let sources, _), .trash(let sources, _): return sources.count
        case .rename, .copyItem, .moveItem, .createDirectory: return 1
        }
    }

    private static func title(for operation: FileOperation) -> String {
        switch operation {
        case .copy(let sources, let destination):
            return "\(String(localized: "Copy")) \(sources.first?.lastPathComponent ?? "") → \(destination.lastPathComponent)"
        case .move(let sources, let destination):
            return "\(String(localized: "Move")) \(sources.first?.lastPathComponent ?? "") → \(destination.lastPathComponent)"
        case .rename(let source, let destination):
            return "\(String(localized: "Rename")) \(source.lastPathComponent) → \(destination.lastPathComponent)"
        case .copyItem(let source, let destination):
            return "\(String(localized: "Copy")) \(source.lastPathComponent) → \(destination.lastPathComponent)"
        case .moveItem(let source, let destination):
            return "\(String(localized: "Move")) \(source.lastPathComponent) → \(destination.lastPathComponent)"
        case .createDirectory(let location):
            return "\(String(localized: "Create folder")) \(location.lastPathComponent)"
        case .trash(let sources, _):
            return "\(String(localized: "Move to Trash")): \(sources.first?.lastPathComponent ?? "")"
        }
    }

    private static func state(for report: FileOperationReport) -> FileOperationQueueState {
        if report.wasCancelled || report.items.contains(where: { if case .cancelled = $0.outcome { return true }; return false }) { return .cancelled }
        if report.items.contains(where: { if case .failed = $0.outcome { return true }; if case .partialOutput = $0.outcome { return true }; return false } ) { return .failed(String(localized: "Operation failed")) }
        return .completed
    }

    private static func title(for operation: PaneOperation) -> String {
        let source = operation.sources.first.map {
            switch $0 {
            case .local(let url): url.lastPathComponent
            case .archive(_, let path), .remote(_, let path): (path as NSString).lastPathComponent
            }
        } ?? ""
        var destination = operation.destination?.displayString ?? ""
        if let name = operation.name, operation.kind == .copy || operation.kind == .move {
            destination = (destination as NSString).appendingPathComponent(name)
        }
        switch operation.kind {
        case .copy: return "\(String(localized: "Copy")) \(source) → \(destination)"
        case .move: return "\(String(localized: "Move")) \(source) → \(destination)"
        case .rename: return "\(String(localized: "Rename")) \(source)"
        case .createDirectory: return "\(String(localized: "Create folder")) \(operation.name ?? "")"
        case .delete: return "\(String(localized: "Delete")) \(source)"
        case .extractFromArchive: return "\(String(localized: "Extract")) \(source) → \(destination)"
        case .pack: return "\(String(localized: "Pack Archive")) \(operation.name ?? "") → \(destination)"
        }
    }
    private static func state(for report: PaneOperationReport) -> FileOperationQueueState {
        if report.wasCancelled || report.items.contains(where: { $0.outcome == .cancelled }) { return .cancelled }
        if report.items.contains(where: { if case .failed = $0.outcome { true } else if case .unsupported = $0.outcome { true } else { false } }) {
            return .failed(String(localized: "Operation failed"))
        }
        return .completed
    }
    private static func stateTitle(_ state: FileOperationQueueState) -> String {
        switch state {
        case .queued: return String(localized: "Queued")
        case .running: return String(localized: "Running")
        case .paused: return String(localized: "Paused")
        case .completed: return String(localized: "Completed")
        case .failed(let message): return String(localized: String.LocalizationValue(message))
        case .cancelled: return String(localized: "Cancelled")
        }
    }
}
