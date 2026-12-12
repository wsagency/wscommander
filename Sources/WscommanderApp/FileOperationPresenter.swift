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

struct ToolbarTransferSummary {
    let display: OperationProgressDisplay
    let text: String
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
    let admission: OperationAdmissionOrder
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
        // The queue holds this job's execution context (or FIFO claim) for the entire call.
        guard let id = OperationExecutionContext.currentOperationID ?? admission.activeBackgroundID else {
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
        var title: String
        var state: FileOperationQueueState = .queued
        var progress: FileOperationProgress
        var lastSpeedBytes: Int64 = 0
        var lastSpeedTime = ProcessInfo.processInfo.systemUptime
        var smoothedBytesPerSecond: Double?
        var transferKind: PaneOperationKind?
        var destination: PaneLocation?
        var isDirectCopy = false
        var usesPaneQueue = false
        var phase: PaneOperationPhase?
        var hasStarted = false
        var reportsInOperations = false
        var notifyOnRemoval = false
        var result: String?
        var hasUnfinishedWork = true
        var preparingSubmission = false
        var cancelRequested = false
        var individuallyPaused = false
        /// Set for automation API operations.
        var startPermission: StartPermission?
        /// Set for automation API operations: what the operation may still do while it runs.
        var authority: OperationAuthority?

        var canPause: Bool { hasUnfinishedWork && !cancelRequested && phase != .foreground }
        var canRunNow: Bool {
            hasUnfinishedWork && !cancelRequested && !preparingSubmission
                && state == .queued && phase != .foreground && phase != .finishingCurrentItem
        }
        var canRemove: Bool { canPause && state == .queued && !hasStarted }
        var isActive: Bool { hasUnfinishedWork && state == .running && !cancelRequested }
    }
    var onActivityChange: (() -> Void)?
    var onSummaryDismissed: (() -> Void)?
    var onOpenDestination: ((PaneLocation, Bool) -> Void)?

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
        present: { [weak self] _ in self?.scheduleSheetPresentation() },
        dismiss: { [weak self] request in self?.dismissConflictSheet(request.id) }
    )
    private var visibleConflict: (id: UUID, alert: NSAlert, window: NSWindow)?
    private struct ForegroundTransfer {
        let id: UUID
        let sheet: TransferProgressSheet
        let onStatus: (String) -> Void
        var handoffSubmission: UUID?
    }
    private struct QueueOffer {
        let explanation: String
        let queue: () -> Void
    }
    private var foreground: ForegroundTransfer?
    private var queueOffers: [QueueOffer] = []
    private let summaries = OperationPresentationCoordinator()
    private var sheetPresentationScheduled = false
    /// Shared by both queues so Move to Trash and pane operations start in enqueue order.
    private let admissionOrder = OperationAdmissionOrder()
    private let progressRegistry = ProgressCoalescerRegistry()
    private var ownerWindow: NSWindow?
    private var operationsPanel: NSPanel?
    private var operationsTable: NSTableView?
    private var completedTable: NSTableView?
    private var clearCompletedButton: NSButton?
    private var operationResult: NSTextView?
    private var selectedOperationID: UUID?
    private var isReloadingOperations = false
    private var aggregateLabel: NSTextField?
    private var aggregateIndicator: OperationProgressIndicator?
    private var pauseButton: NSButton?
    private var resumeButton: NSButton?
    private var cancelActiveButton: NSButton?
    private var rows: [OperationRow] = []
    private var completions: [UUID: (FileOperationReport) -> Void] = [:]
    private var paneQueue: FileOperationQueue?
    private var paneCompletions: [UUID: (PaneOperationReport, _ presentsSummary: Bool) -> Void] = [:]
    private var paneMonitor: Task<Void, Never>?
    private var paneExecutor: PaneFileOperations?
    private var interactiveRenameTask: Task<Void, Never>?
    private var isQueuePaused = false
    private var isTerminating = false
    private let enqueueSequencer = OperationEnqueueSequencer()
    private var snapshotRevision: UInt64 = 0
    private var didDrainQueues = false
    private var terminationCompletion: (() -> Void)?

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
        admission: admissionOrder,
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
    }, admission: admissionOrder, onOperationWithdrawn: { [weak self] id in
        Task { @MainActor [weak self] in self?.operationFinished(id, report: FileOperationReport(items: [], wasCancelled: true)) }
    })

    private var inProgressRows: [OperationRow] { rows.filter(\.hasUnfinishedWork) }
    private var completedRows: [OperationRow] { Array(rows.filter { !$0.hasUnfinishedWork }.reversed()) }

    private var switchingGitBranch = false
    var hasPendingOperations: Bool { switchingGitBranch || interactiveRenameTask != nil || rows.contains(where: \.hasUnfinishedWork) }

    func switchGitBranch(_ branch: GitBranch, in snapshot: GitSnapshot, stash: GitStashConfirmation?) async throws {
        guard !isTerminating, !switchingGitBranch else { throw GitError.unsafeSwitch }
        switchingGitBranch = true
        defer {
            switchingGitBranch = false
            finishTerminationIfReady()
        }
        try await GitRepository.shared.switchBranch(branch, in: snapshot, stash: stash, admission: admissionOrder)
    }
    var activeTransferProgress: OperationProgressDisplay? {
        let transfers = rows.filter { $0.transferKind != nil && $0.isActive }
        guard !transfers.isEmpty, !isTerminating else { return nil }
        return OperationProgressDisplay(transfers.map(\.progress), isTransfer: true, isActive: true)
    }

    var activeTransferToolbarSummary: ToolbarTransferSummary? {
        let transfers = rows.filter { $0.transferKind != nil && $0.isActive }
        guard !transfers.isEmpty, !isTerminating else { return nil }
        let display = OperationProgressDisplay(transfers.map(\.progress), isTransfer: true, isActive: true)
        let speed = transfers.compactMap(\.smoothedBytesPerSecond).filter(\.isFinite).reduce(0, +)
        return ToolbarTransferSummary(display: display, text: Self.toolbarProgressText(display: display, bytesPerSecond: speed))
    }

    static func toolbarProgressText(display: OperationProgressDisplay, bytesPerSecond: Double?) -> String {
        var parts: [String] = []
        if let percentage = display.percentageText {
            parts.append(percentage)
        } else {
            parts.append(display.byteText)
        }
        if let bytesPerSecond, bytesPerSecond.isFinite {
            let speed = bytesPerSecond < Double(Int64.max) ? Int64(max(0, bytesPerSecond)) : Int64.max
            parts.append(String.localizedStringWithFormat(
                String(localized: "%@/s"),
                ByteCountFormatter.string(fromByteCount: speed, countStyle: .file)
            ))
        }
        return parts.joined(separator: " · ")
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
        let transferKind: PaneOperationKind? = switch operation {
        case .copy, .copyItem: .copy
        case .move, .moveItem: .move
        default: nil
        }
        let permission = mayStart.map(StartPermission.init)
        rows.append(OperationRow(
            id: id,
            title: Self.title(for: operation),
            progress: FileOperationProgress(completedItems: 0, totalItems: totalItems, currentPath: nil, bytesCopied: 0),
            transferKind: transferKind, destination: Self.destination(for: operation),
            startPermission: permission, authority: authority
        ))
        completions[id] = completion
        progressRegistry.register(id)
        pruneDisplayedHistory()
        updateQueueUI()

        enqueueSequencer.submit(id) { [weak self] in
            guard let self else { return }
            guard !isTerminating else {
                operationFinished(id, report: FileOperationReport(items: [], wasCancelled: true))
                return
            }
            _ = await queue.enqueue(operation, id: id, mayStart: permission.map { permission in { @Sendable in permission.stillHolds() } },
                                    authority: authority)
            await refreshQueueSnapshot()
        }
    }
    func configurePaneOperations(_ executor: PaneFileOperations) {
        // Connect calls updatePaneExecutor so existing rows keep their running tasks.
        precondition(paneQueue == nil)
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
        }
    }

    func paneTransferControlsState(for location: PaneLocation) -> (visible: Bool, paused: Bool) {
        let transfers = activeTransfers(targeting: location)
        return (!transfers.isEmpty, !transfers.isEmpty && transfers.allSatisfy(\.individuallyPaused))
    }

    func togglePaneTransfers(at location: PaneLocation) {
        let transfers = activeTransfers(targeting: location)
        guard !transfers.isEmpty else { return }
        let shouldResume = transfers.allSatisfy(\.individuallyPaused)
        for row in transfers {
            setRow(row.id, paused: !shouldResume)
        }
    }

    func cancelPaneTransfers(at location: PaneLocation) {
        for row in activeTransfers(targeting: location) { cancelRow(row.id) }
    }

    private func activeTransfers(targeting location: PaneLocation) -> [OperationRow] {
        guard case .local(let paneURL) = location else { return [] }
        let root = paneURL.standardizedFileURL.pathComponents
        return rows.filter { row in
            guard row.canPause, row.hasStarted, row.transferKind != nil,
                  case .some(.local(let destinationURL)) = row.destination else { return false }
            let destination = destinationURL.standardizedFileURL.pathComponents
            return destination.count >= root.count && destination.prefix(root.count).elementsEqual(root)
        }
    }

    /// `mayStart` and `authority` are given for automation API operations: see `withdrawUnpermittedOperations`.
    func run(_ operation: PaneOperation, in window: NSWindow, mayStart: (@Sendable () -> Bool)? = nil,
             authority: OperationAuthority? = nil, notifyOnRemoval: Bool = false,
             completion: @escaping (PaneOperationReport) -> Void) {
        enqueuePaneOperation(operation, in: window, mayStart: mayStart, authority: authority, notifyOnRemoval: notifyOnRemoval,
                             completion: { report, _ in completion(report) })
    }

    func runUserTransfer(_ operation: PaneOperation, action: TransferDestinationSheet.Action, in window: NSWindow,
                         prepare: ((PaneOperation) async throws -> PaneOperation)? = nil,
                         onStatus: @escaping (String) -> Void,
                         completion: @escaping (PaneOperationReport, _ presentsSummary: Bool, _ directCopyDestination: PaneLocation?) -> Void) {
        guard !isTerminating, let paneQueue else { return }
        ownerWindow = window
        let id = operation.id
        let isBackground = action == .queue
        let didComplete: (PaneOperationReport, Bool) -> Void = { [weak self] report, presentsSummary in
            let row = self?.rows.first { $0.id == id }
            completion(report, presentsSummary, row?.isDirectCopy == true ? row?.destination : nil)
        }
        addPaneRow(operation, phase: isBackground ? .backgroundWaiting : .foreground,
                   reportsInOperations: isBackground, completion: didComplete)
        if isBackground { onStatus(String(localized: "Transfer queued in Operations.")) }
        enqueueSequencer.submit(id) { [weak self, weak window] in
            guard let self else { return }
            guard !isTerminating, let window, let initialIndex = rows.firstIndex(where: { $0.id == id }) else {
                forgetRemovedOperation(id)
                return
            }
            // Reserve the slot before route lookup. Its result goes directly to this queue
            // turn, ahead of later submissions and controls, under the original ID.
            let prepared: PaneOperation
            do {
                rows[initialIndex].preparingSubmission = prepare != nil
                prepared = try await prepare?(operation) ?? operation
            } catch {
                guard !isTerminating, let index = rows.firstIndex(where: { $0.id == id }) else {
                    forgetRemovedOperation(id)
                    return
                }
                rows[index].isDirectCopy = true
                rows[index].preparingSubmission = false
                rows[index].title = Self.title(for: operation, directCopy: true)
                let cancelled = rows[index].cancelRequested
                let outcome: PaneOperationOutcome = cancelled ? .cancelled : .failed(error.localizedDescription)
                completePaneRow(id, report: PaneOperationReport(items: operation.sources.map {
                    .init(source: $0, destination: nil, outcome: outcome)
                }, wasCancelled: cancelled))
                return
            }
            guard !isTerminating, let index = rows.firstIndex(where: { $0.id == id }) else {
                forgetRemovedOperation(id)
                return
            }
            rows[index].preparingSubmission = false
            rows[index].isDirectCopy = prepared.directCopy != nil
            rows[index].title = Self.title(for: prepared)
            if rows[index].cancelRequested {
                completePaneRow(id, report: PaneOperationReport(items: prepared.sources.map {
                    .init(source: $0, destination: nil, outcome: .cancelled)
                }, wasCancelled: true))
                return
            }
            if isBackground {
                _ = await paneQueue.enqueue(prepared, id: id)
                startPaneMonitor()
                return
            }
            let progress = TransferProgressSheet(
                directCopy: prepared.directCopy != nil,
                onCancel: { [weak self] in self?.cancelRow(id) },
                onQueue: { [weak self] in self?.handoffForeground(id) }
            )
            progress.onDismissal = { [weak self] in self?.scheduleSheetPresentation() }
            progress.update(FileOperationProgress(completedItems: 0, totalItems: prepared.itemCount,
                                                  currentPath: nil, bytesCopied: 0), isActive: false)
            let transfer = ForegroundTransfer(id: id, sheet: progress, onStatus: onStatus)
            if foreground == nil {
                foreground = transfer
                presentNextSheet()
            }
            let result = await paneQueue.startForeground(prepared)
            switch result {
            case .started:
                startPaneMonitor()
                guard !isTerminating else {
                    if let index = rows.firstIndex(where: { $0.id == id }) { rows[index].hasStarted = true }
                    return
                }
                if foreground?.id != id {
                    endForeground()
                    foreground = transfer
                }
                if let index = rows.firstIndex(where: { $0.id == id }) {
                    rows[index].hasStarted = true
                    rows[index].state = .running
                    announce(String(localized: "Operation started: \(rows[index].title)"))
                }
                scheduleSheetPresentation()
            case .busy, .overlap:
                // A rejected foreground attempt has no Core row. The Queue button explicitly
                // submits that operation and its captured settings to the FIFO.
                endForeground(id)
                let cancelled = rows.first(where: { $0.id == id })?.cancelRequested == true
                forgetRemovedOperation(id)
                guard !isTerminating, !cancelled else { return }
                let explanation = result == .overlap
                    ? String(localized: "Another file operation is using this location. Queue this transfer to run when the location is available.")
                    : String(localized: "A foreground transfer is already in progress. Queue this transfer to run in the background.")
                onStatus(explanation)
                queueOffers.append(QueueOffer(explanation: explanation) { [weak self, weak window] in
                    guard let self, let window else { return }
                    onStatus(String(localized: "Transfer queued in Operations."))
                    self.enqueuePaneOperation(prepared, in: window, reportsInOperations: true, completion: didComplete)
                })
                scheduleSheetPresentation()
            case .ineligible:
                completePaneRow(id, report: Self.unsupportedTransfer(prepared))
            case .stopped:
                endForeground(id)
                forgetRemovedOperation(id)
            }
        }
    }

    private func handoffForeground(_ id: UUID) {
        guard !isTerminating, let paneQueue, foreground?.id == id, foreground?.handoffSubmission == nil,
              rows.first(where: { $0.id == id })?.cancelRequested == false else { return }
        let submission = UUID()
        foreground?.handoffSubmission = submission
        let precedingRows = Set(rows.map(\.id))
        // A separate submission orders F2 between the earlier and later background admissions.
        enqueueSequencer.submit(submission) { [weak self] in
            guard let self else { return }
            let result = await paneQueue.handoffForeground(id)
            if result == .backgroundRunning || result == .finishingCurrentItem {
                if let index = rows.firstIndex(where: { $0.id == id }) {
                    var row = rows.remove(at: index)
                    row.reportsInOperations = true
                    row.phase = result == .backgroundRunning ? .backgroundRunning : .finishingCurrentItem
                    let position = rows.lastIndex { precedingRows.contains($0.id) }.map { $0 + 1 } ?? 0
                    rows.insert(row, at: position)
                }
                let status = String(localized: "Transfer queued in Operations.")
                if foreground?.id == id, !isTerminating { foreground?.onStatus(status) }
                endForeground(id)
                announce(status)
            } else if foreground?.id == id {
                // The worker may already have finished. Leave its report on the foreground path.
                foreground?.handoffSubmission = nil
            }
            await refreshQueueSnapshot()
        }
    }

    private func enqueuePaneOperation(_ operation: PaneOperation, in window: NSWindow,
                                      mayStart: (@Sendable () -> Bool)? = nil, authority: OperationAuthority? = nil,
                                      reportsInOperations: Bool = false, notifyOnRemoval: Bool = false,
                                      completion: @escaping (PaneOperationReport, Bool) -> Void) {
        guard !isTerminating, let paneQueue else {
            completion(PaneOperationReport(items: [], wasCancelled: true), false)
            return
        }
        ownerWindow = window
        let id = operation.id
        let permission = mayStart.map(StartPermission.init)
        addPaneRow(operation, phase: .backgroundWaiting, startPermission: permission, authority: authority,
                   reportsInOperations: reportsInOperations, notifyOnRemoval: notifyOnRemoval, completion: completion)
        enqueueSequencer.submit(id) { [weak self] in
            guard let self else { return }
            guard !isTerminating else {
                completePaneRow(id, report: PaneOperationReport(items: [], wasCancelled: true))
                return
            }
            _ = await paneQueue.enqueue(operation, id: id, mayStart: permission.map { permission in { @Sendable in permission.stillHolds() } },
                                        authority: authority)
            startPaneMonitor()
        }
    }

    private func addPaneRow(_ operation: PaneOperation, phase: PaneOperationPhase,
                            startPermission: StartPermission? = nil, authority: OperationAuthority? = nil,
                            reportsInOperations: Bool = false, notifyOnRemoval: Bool = false, completion: @escaping (PaneOperationReport, Bool) -> Void) {
        let id = operation.id
        let totalItems = operation.itemCount
        let transferKind: PaneOperationKind?
        switch operation.kind {
        case .copy, .move: transferKind = operation.kind
        default: transferKind = nil
        }
        rows.append(OperationRow(
            id: id, title: Self.title(for: operation),
            progress: FileOperationProgress(completedItems: 0, totalItems: totalItems, currentPath: nil, bytesCopied: 0),
            transferKind: transferKind, destination: operation.destination, isDirectCopy: operation.directCopy != nil, usesPaneQueue: true,
            phase: phase, reportsInOperations: reportsInOperations, notifyOnRemoval: notifyOnRemoval, startPermission: startPermission, authority: authority
        ))
        paneCompletions[id] = completion
        pruneDisplayedHistory()
        updateQueueUI()
    }

    private func startPaneMonitor() {
        guard paneMonitor == nil else { return }
        paneMonitor = Task { [weak self] in
            while let self, rows.contains(where: { $0.usesPaneQueue && $0.hasUnfinishedWork }) {
                await refreshQueueSnapshot()
                try? await Task.sleep(nanoseconds: 75_000_000)
            }
            self?.paneMonitor = nil
        }
    }

    private func completePaneRow(_ id: UUID, report: PaneOperationReport) {
        guard let index = rows.firstIndex(where: { $0.id == id && $0.hasUnfinishedWork }) else { return }
        let state = Self.state(for: report)
        rows[index].state = state
        rows[index].phase = nil
        rows[index].hasUnfinishedWork = false
        let presentsSummary = !rows[index].reportsInOperations
        if !presentsSummary {
            let summary = OperationPresentationCoordinator.summary(for: .pane(report),
                directCopyDestination: rows[index].isDirectCopy ? rows[index].destination : nil)
            rows[index].result = summary.messageText + "\n" + summary.informativeText
            if selectedOperationID == nil { selectedOperationID = id }
        }
        endForeground(id)
        publishTerminal(rows[index])
        if report.items.first?.outcome == .uploadUnconfirmed { announce(String(localized: "Upload unconfirmed"), priority: .high) }
        else if case .failed = state { announce(String(localized: "Operation failed"), priority: .high) }
        else if state == .cancelled { announce(String(localized: "Operation cancelled")) }
        else { announce(String(localized: "Operation finished")) }
        let completion = paneCompletions.removeValue(forKey: id)
        completion?(report, presentsSummary)
        pruneDisplayedHistory()
        updateQueueUI()
        scheduleSheetPresentation()
    }

    func toggleOperations(in window: NSWindow) {
        ownerWindow = window
        ensureOperationsPanel()
        if operationsPanel?.isVisible == true { operationsPanel?.orderOut(nil) }
        else { showOperationsPanel() }
        updateAggregateProgress()
    }

    func cancelOperationsForTermination(in window: NSWindow?, completion: @escaping () -> Void) {
        admissionOrder.freeze()
        isTerminating = true
        terminationCompletion = completion
        let rename = interactiveRenameTask
        rename?.cancel()
        summaries.stopPresentation()
        queueOffers.removeAll()
        conflictPrompts.cancelAll()
        endForeground()
        if let window {
            for sheet in window.sheets where sheet.sheetParent === window {
                window.endSheet(sheet, returnCode: .cancel)
                sheet.orderOut(nil)
            }
        }
        updateQueueUI()
        Task { [weak self] in
            guard let self else { return }
            await enqueueSequencer.waitUntilAllEnqueued()
            async let drainFileQueue: Void = queue.shutdown()
            async let drainPaneQueue: Void? = paneQueue?.shutdown()
            _ = await (drainFileQueue, drainPaneQueue)
            await rename?.value
            didDrainQueues = true
            await refreshQueueSnapshot()
            finishTerminationIfReady()
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === operationsPanel else { return true }
        if isTerminating { return true }
        sender.orderOut(nil)
        updateAggregateProgress()
        return false
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === completedTable { return completedRows.count }
        return inProgressRows.count
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isReloadingOperations, let table = notification.object as? NSTableView else { return }
        if table === completedTable {
            let items = completedRows
            if items.indices.contains(table.selectedRow) {
                selectedOperationID = items[table.selectedRow].id
                isReloadingOperations = true
                operationsTable?.deselectAll(nil)
                isReloadingOperations = false
            } else if operationsTable?.selectedRow == -1 {
                selectedOperationID = nil
            }
        } else if table === operationsTable {
            let items = inProgressRows
            if items.indices.contains(table.selectedRow) {
                selectedOperationID = items[table.selectedRow].id
                isReloadingOperations = true
                completedTable?.deselectAll(nil)
                isReloadingOperations = false
            } else if completedTable?.selectedRow == -1 {
                selectedOperationID = nil
            }
        }
        updateOperationResult()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === completedTable {
            return completedRowView(for: tableColumn, row: row)
        }
        let items = inProgressRows
        guard items.indices.contains(row) else { return nil }
        let item = items[row]
        let identifier = tableColumn?.identifier ?? NSUserInterfaceItemIdentifier("operation-name")
        let text = NSTextField(labelWithString: "")
        text.lineBreakMode = .byTruncatingMiddle
        text.font = .systemFont(ofSize: 12)
        text.setAccessibilityIdentifier("operation-queue-cell-\(identifier.rawValue)-\(row)")
        switch identifier.rawValue {
        case "operation-state":
            text.stringValue = Self.stateTitle(item, isQueuePaused: isQueuePaused)
            text.toolTip = text.stringValue
        case "operation-progress":
            let display = OperationProgressDisplay([item.progress], isTransfer: item.transferKind != nil, isActive: item.isActive)
            text.stringValue = display.rowText(bytesPerSecond: item.hasUnfinishedWork ? item.smoothedBytesPerSecond ?? 0 : nil)
            text.toolTip = display.detailText
            text.setAccessibilityValueDescription(display.valueDescription)
        case "operation-name": text.stringValue = item.title
        case "operation-options":
            let runNow = NSButton(title: String(localized: "Run Now"),
                                  target: self, action: #selector(runQueuedOperationNow(_:)))
            runNow.bezelStyle = .smallSquare
            runNow.identifier = NSUserInterfaceItemIdentifier("\(item.id.uuidString):run-now")
            runNow.setAccessibilityIdentifier("operation-\(item.id.uuidString)-run-now")
            runNow.setAccessibilityLabel(runNow.title)
            runNow.toolTip = String(localized: "Start this queued operation now in parallel")
            runNow.isEnabled = !isTerminating && item.canRunNow
            let pause = NSButton(title: item.individuallyPaused ? String(localized: "Resume") : String(localized: "Pause"),
                                 target: self, action: #selector(toggleOperationPause(_:)))
            pause.bezelStyle = .smallSquare
            pause.identifier = NSUserInterfaceItemIdentifier("\(item.id.uuidString):pause")
            pause.setAccessibilityIdentifier("operation-\(item.id.uuidString)-pause")
            pause.setAccessibilityLabel(pause.title)
            pause.isEnabled = !isTerminating && item.canPause
            let cancel = NSButton(title: item.isDirectCopy ? String(localized: "Stop") : String(localized: "Cancel"),
                                  target: self, action: #selector(cancelOperation(_:)))
            cancel.bezelStyle = .smallSquare
            cancel.identifier = NSUserInterfaceItemIdentifier("\(item.id.uuidString):cancel")
            cancel.setAccessibilityIdentifier("operation-\(item.id.uuidString)-cancel")
            cancel.setAccessibilityLabel(cancel.title)
            cancel.isEnabled = !isTerminating && item.hasUnfinishedWork && !item.cancelRequested
            let removeLabel = String(localized: "Remove queued operation")
            let remove = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: removeLabel) ?? NSImage(),
                                  target: self, action: #selector(removeQueuedOperation(_:)))
            remove.bezelStyle = .smallSquare
            remove.identifier = NSUserInterfaceItemIdentifier("\(item.id.uuidString):remove")
            remove.setAccessibilityIdentifier("operation-\(item.id.uuidString)-remove")
            remove.setAccessibilityLabel(removeLabel)
            remove.toolTip = removeLabel
            remove.isEnabled = !isTerminating && item.canRemove
            let stack = NSStackView(views: [runNow, pause, cancel, remove])
            stack.orientation = .horizontal
            stack.spacing = 3
            return stack
        default: text.stringValue = item.title
        }
        return text
    }

    private func completedRowView(for tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let items = completedRows
        guard items.indices.contains(row) else { return nil }
        let item = items[row]
        let identifier = tableColumn?.identifier ?? NSUserInterfaceItemIdentifier("operation-name")
        switch identifier.rawValue {
        case "operation-state":
            let text = NSTextField(labelWithString: Self.stateTitle(item, isQueuePaused: isQueuePaused))
            text.lineBreakMode = .byTruncatingMiddle
            text.font = .systemFont(ofSize: 12)
            text.toolTip = text.stringValue
            text.setAccessibilityIdentifier("operation-completed-cell-operation-state-\(row)")
            return text
        case "operation-destination":
            guard let destination = item.destination else {
                let empty = NSTextField(labelWithString: String(localized: "—"))
                empty.font = .systemFont(ofSize: 12)
                empty.textColor = .tertiaryLabelColor
                empty.setAccessibilityIdentifier("operation-completed-cell-operation-destination-\(row)")
                return empty
            }
            let display = destination.displayString
            let link = NSButton(frame: .zero)
            link.bezelStyle = .inline
            link.isBordered = false
            link.alignment = .left
            link.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            link.imagePosition = .imageLeading
            link.contentTintColor = .linkColor
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingHead
            link.attributedTitle = NSAttributedString(string: display, attributes: [
                .font: NSFont.systemFont(ofSize: 12),
                .foregroundColor: NSColor.linkColor,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
                .paragraphStyle: paragraph
            ])
            link.target = self
            link.action = #selector(openCompletedDestination(_:))
            link.identifier = NSUserInterfaceItemIdentifier("\(item.id.uuidString):open")
            link.setAccessibilityIdentifier("operation-\(item.id.uuidString)-destination")
            link.setAccessibilityLabel(display)
            link.toolTip = String(localized: "Open in active pane")
            return link
        case "operation-actions":
            guard item.destination != nil else { return NSView() }
            let open = NSButton(title: String(localized: "Open"), target: self, action: #selector(openCompletedDestination(_:)))
            open.bezelStyle = .smallSquare
            open.identifier = NSUserInterfaceItemIdentifier("\(item.id.uuidString):open")
            open.setAccessibilityIdentifier("operation-\(item.id.uuidString)-open")
            open.setAccessibilityLabel(String(localized: "Open destination in active pane"))
            open.toolTip = String(localized: "Open destination in active pane")
            let openTab = NSButton(title: String(localized: "New Tab"), target: self, action: #selector(openCompletedDestinationInNewTab(_:)))
            openTab.bezelStyle = .smallSquare
            openTab.identifier = NSUserInterfaceItemIdentifier("\(item.id.uuidString):open-tab")
            openTab.setAccessibilityIdentifier("operation-\(item.id.uuidString)-open-tab")
            openTab.setAccessibilityLabel(String(localized: "Open destination in new tab"))
            openTab.toolTip = String(localized: "Open destination in new tab")
            let stack = NSStackView(views: [open, openTab])
            stack.orientation = .horizontal
            stack.spacing = 4
            return stack
        default:
            let text = NSTextField(labelWithString: item.title)
            text.lineBreakMode = .byTruncatingMiddle
            text.font = .systemFont(ofSize: 12)
            text.toolTip = item.title
            text.setAccessibilityIdentifier("operation-completed-cell-operation-name-\(row)")
            return text
        }
    }

    @objc private func openCompletedDestination(_ sender: Any?) {
        guard let id = operationID(from: sender),
              let destination = rows.first(where: { $0.id == id })?.destination else { return }
        onOpenDestination?(destination, false)
    }

    @objc private func openCompletedDestinationInNewTab(_ sender: Any?) {
        guard let id = operationID(from: sender),
              let destination = rows.first(where: { $0.id == id })?.destination else { return }
        onOpenDestination?(destination, true)
    }

    @objc private func clearCompletedOperations(_ sender: Any?) {
        let removedIDs = Set(rows.filter { !$0.hasUnfinishedWork }.map(\.id))
        guard !removedIDs.isEmpty else { return }
        rows.removeAll { !$0.hasUnfinishedWork }
        for id in removedIDs {
            progressRegistry.remove(id)
            completions.removeValue(forKey: id)
            paneCompletions.removeValue(forKey: id)
        }
        if let selectedOperationID, removedIDs.contains(selectedOperationID) {
            self.selectedOperationID = nil
        }
        updateQueueUI()
    }

    @objc private func pauseQueue(_ sender: Any?) {
        setQueuePaused(true)
    }

    @objc private func resumeQueue(_ sender: Any?) {
        setQueuePaused(false)
    }

    private func setQueuePaused(_ paused: Bool) {
        guard !isTerminating, isQueuePaused != paused else { return }
        isQueuePaused = paused
        updateQueueUI()
        enqueueSequencer.submit(UUID()) { [weak self] in
            guard let self, !isTerminating else { return }
            if paused {
                async let pauseFileQueue: Void = queue.pause()
                async let pausePaneQueue: Void? = paneQueue?.pause()
                _ = await (pauseFileQueue, pausePaneQueue)
            } else {
                async let resumeFileQueue: Void = queue.resume()
                async let resumePaneQueue: Void? = paneQueue?.resume()
                _ = await (resumeFileQueue, resumePaneQueue)
            }
            await refreshQueueSnapshot()
        }
    }

    @objc private func cancelActive(_ sender: Any?) {
        if let id = admissionOrder.activeBackgroundID { cancelRow(id) }
    }
    private func operationID(from sender: Any?) -> UUID? {
        guard let button = sender as? NSButton,
              let raw = button.identifier?.rawValue.split(separator: ":").first else { return nil }
        return UUID(uuidString: String(raw))
    }

    @objc private func runQueuedOperationNow(_ sender: Any?) {
        guard let id = operationID(from: sender) else { return }
        runQueuedRowNow(id)
    }

    @discardableResult
    private func runQueuedRowNow(_ id: UUID) -> Task<Bool, Never>? {
        guard !isTerminating, let index = rows.firstIndex(where: { $0.id == id && $0.canRunNow }) else { return nil }
        rows[index].individuallyPaused = false
        updateQueueUI()
        let usesPaneQueue = rows[index].usesPaneQueue
        return enqueueSequencer.control(id) { [self] in
            let outcome: OperationRunNowResult
            if usesPaneQueue {
                outcome = await paneQueue?.runNow(id) ?? .ineligible
            } else {
                outcome = await queue.runNow(id)
            }
            if outcome == .started {
                if let rowIndex = rows.firstIndex(where: { $0.id == id }) {
                    rows[rowIndex].result = nil
                }
            } else if outcome == .overlap {
                let message = String(localized: "Cannot run in parallel while an active operation uses the same location or server.")
                if let rowIndex = rows.firstIndex(where: { $0.id == id }) {
                    rows[rowIndex].result = message
                    selectedOperationID = id
                }
                announce(message, priority: .high)
            }
            await refreshQueueSnapshot()
            return outcome == .started
        }
    }

    @objc private func toggleOperationPause(_ sender: Any?) {
        guard let id = operationID(from: sender), let row = rows.first(where: { $0.id == id }) else { return }
        setRow(id, paused: !row.individuallyPaused)
    }

    /// Pauses or resumes one operation; the task reports whether its queue accepted the control.
    /// `permitted` (automation API controls) is asked again in the turn that sends the control
    /// to the queue, which can be later than this call; a refusal puts the row back.
    @discardableResult
    private func setRow(_ id: UUID, paused: Bool, permitted: (() -> Bool)? = nil) -> Task<Bool, Never>? {
        guard !isTerminating, let index = rows.firstIndex(where: { $0.id == id && $0.canPause }) else { return nil }
        let row = rows[index]
        rows[index].individuallyPaused = paused
        updateQueueUI()
        return enqueueSequencer.control(id) { [self] in
            if let permitted, !permitted() {
                if let index = rows.firstIndex(where: { $0.id == id && $0.individuallyPaused == paused }) {
                    rows[index].individuallyPaused = row.individuallyPaused
                }
                await refreshQueueSnapshot()
                return false
            }
            let accepted: Bool?
            if row.usesPaneQueue {
                if paused { accepted = await paneQueue?.pause(id) }
                else { accepted = await paneQueue?.resume(id) }
            } else {
                if paused { accepted = await queue.pause(id) }
                else { accepted = await queue.resume(id) }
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
        guard !isTerminating,
              let index = rows.firstIndex(where: { $0.id == id && $0.hasUnfinishedWork && !$0.cancelRequested }) else { return nil }
        // Cancelling the queue task dismisses its own conflict prompt. A rename can have a
        // different prompt waiting at the same time.
        rows[index].cancelRequested = true
        updateQueueUI()
        let usesPaneQueue = rows[index].usesPaneQueue
        let pendingHandoff = foreground?.id == id ? foreground?.handoffSubmission : nil
        return enqueueSequencer.control(pendingHandoff ?? id) { [self] in
            if let permitted, !permitted() {
                if let index = rows.firstIndex(where: { $0.id == id }) { rows[index].cancelRequested = false }
                await refreshQueueSnapshot()
                return false
            }
            let accepted: Bool
            if usesPaneQueue {
                accepted = await paneQueue?.cancel(id) ?? false
            } else if await queue.withdrawQueued(id) {
                // The unstarted file job has no worker completion callback. Withdrawal reports it.
                accepted = true
            } else {
                accepted = await queue.cancel(id)
            }
            await refreshQueueSnapshot()
            return accepted
        }
    }

    @objc private func removeQueuedOperation(_ sender: Any?) {
        guard let id = operationID(from: sender) else { return }
        removeQueuedRow(id)
    }

    /// Removes a still-queued operation; the task reports whether it was removed.
    @discardableResult
    private func removeQueuedRow(_ id: UUID, permitted: (() -> Bool)? = nil) -> Task<Bool, Never>? {
        guard !isTerminating, let index = rows.firstIndex(where: { $0.id == id && $0.canRemove }) else { return nil }
        // A submission waiting for route lookup still has no Core queue entry.
        if rows[index].preparingSubmission {
            guard permitted?() != false else { return Task { false } }
            forgetRemovedOperation(id)
            return Task { true }
        }
        if enqueueSequencer.dropUnenqueued(id) {
            forgetRemovedOperation(id)
            return Task { true }
        }
        let usesPaneQueue = rows[index].usesPaneQueue
        let removal = enqueueSequencer.control(id) { [self] in
            if let permitted, !permitted() { return false }
            if usesPaneQueue { return await paneQueue?.removeQueued(id) ?? false }
            return await queue.removeQueued(id)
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
            guard let permission = row.startPermission, !permission.stillHolds() else { continue }
            let queueID = row.id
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
            AutomationLiveOperation(id: $0.id, title: $0.title,
                                    state: $0.hasUnfinishedWork && $0.cancelRequested ? .cancelled : $0.state, progress: $0.progress,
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
            guard row.canPause else { return false }
            if row.individuallyPaused == (action == .pause) { return true }
            return await setRow(id, paused: action == .pause, permitted: permitted)?.value ?? false
        case .cancel:
            guard row.hasUnfinishedWork else { return false }
            return await cancelRow(id, permitted: permitted)?.value ?? false
        case .remove:
            return await removeQueuedRow(id, permitted: permitted)?.value ?? false
        }
    }

    private func forgetRemovedOperation(_ id: UUID) {
        let notify = rows.first(where: { $0.id == id })?.notifyOnRemoval == true
        rows.removeAll { $0.id == id }
        completions.removeValue(forKey: id)
        let completion = paneCompletions.removeValue(forKey: id)
        progressRegistry.remove(id)
        updateQueueUI()
        // Editor sessions own pending bytes until their upload settles, even on Remove.
        if notify { completion?(.init(items: [], wasCancelled: true), false) }
    }

    private func operationStarted(_ id: UUID) {
        if let index = rows.firstIndex(where: { $0.id == id && $0.hasUnfinishedWork }) {
            rows[index].hasStarted = true
            rows[index].state = .running
            announce(String(localized: "Operation started: \(rows[index].title)"))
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
        guard let index = rows.firstIndex(where: { $0.id == id && $0.hasUnfinishedWork }) else { return }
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
        guard let index = rows.firstIndex(where: { $0.id == id && $0.hasUnfinishedWork }) else { return }
        rows[index].hasUnfinishedWork = false
        rows[index].state = Self.state(for: report)
        publishTerminal(rows[index])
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
        }
    }

    private func refreshQueueSnapshot() async {
        snapshotRevision &+= 1
        let revision = snapshotRevision
        async let localSnapshot = queue.snapshot()
        async let paneSnapshot = paneQueue?.paneSnapshot()
        let (local, pane) = await (localSnapshot, paneSnapshot)
        // The monitor and controls can both request snapshots. An older turn must never
        // put a row back into foreground or replace the bytes already shown at handoff.
        guard revision == snapshotRevision else { return }
        // Snapshots are read across suspensions; a row finished meanwhile keeps its terminal state.
        for operation in local.operations {
            guard let index = rows.firstIndex(where: { $0.id == operation.id && $0.hasUnfinishedWork }) else { continue }
            rows[index].state = operation.state
            if operation.state == .running || operation.state == .paused { rows[index].hasStarted = true }
            if let progress = operation.progress, progress.bytesCopied >= rows[index].progress.bytesCopied {
                rows[index].progress = progress
            }
            rows[index].smoothedBytesPerSecond = operation.speedBytesPerSecond
        }
        var terminalPaneIDs: [UUID] = []
        for operation in pane?.operations ?? [] {
            guard let index = rows.firstIndex(where: { $0.id == operation.id && $0.hasUnfinishedWork }),
                  rows[index].phase != .foreground || rows[index].hasStarted else { continue }
            rows[index].progress = operation.progress
            rows[index].smoothedBytesPerSecond = operation.speedBytesPerSecond
            if foreground?.id == operation.id {
                let isActive = operation.state == .running && !rows[index].cancelRequested
                foreground?.sheet.update(operation.progress, isActive: isActive)
            }
            if let report = operation.report {
                // An accepted F2 owns reporting even if the worker finished during the actor hop.
                guard foreground?.id != operation.id || foreground?.handoffSubmission == nil else { continue }
                completePaneRow(operation.id, report: report)
                terminalPaneIDs.append(operation.id)
                continue
            }
            if operation.hasStarted && !rows[index].hasStarted {
                announce(String(localized: "Operation started: \(rows[index].title)"))
            }
            rows[index].hasStarted = operation.hasStarted
            rows[index].state = operation.state
            rows[index].phase = operation.phase
        }
        updateQueueUI()
        for id in terminalPaneIDs { await paneQueue?.discardPaneCompletedEntry(id) }
        finishTerminationIfReady()
    }

    private func finishTerminationIfReady() {
        guard didDrainQueues, !hasPendingOperations, let completion = terminationCompletion else { return }
        terminationCompletion = nil
        completion()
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
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 950, height: 470), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        panel.title = String(localized: "Operations")
        panel.minSize = NSSize(width: 770, height: 340)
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
        let indicator = OperationProgressIndicator()
        indicator.isIndeterminate = false
        indicator.minValue = 0
        indicator.maxValue = 1
        indicator.doubleValue = 0
        indicator.isDisplayedWhenStopped = true
        indicator.setAccessibilityLabel(String(localized: "Aggregate operation progress"))
        indicator.setAccessibilityIdentifier("operation-queue-progress")

        let inProgressHeading = NSTextField(labelWithString: String(localized: "In Progress", comment: "Operations window section heading for active and queued operations."))
        inProgressHeading.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
        inProgressHeading.textColor = .secondaryLabelColor
        inProgressHeading.setAccessibilityIdentifier("operation-in-progress-heading")

        let table = NSTableView()
        table.setAccessibilityIdentifier("operation-queue-table")
        table.setAccessibilityLabel(String(localized: "In progress operations"))
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 28
        table.dataSource = self
        table.delegate = self
        for (identifier, title, width) in [
            ("operation-name", String(localized: "Operation"), 260.0),
            ("operation-state", String(localized: "State"), 135.0),
            ("operation-progress", String(localized: "Progress"), 215.0),
            ("operation-options", String(localized: "Options"), 280.0)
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

        let completedHeading = NSTextField(labelWithString: String(localized: "Completed"))
        completedHeading.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
        completedHeading.textColor = .secondaryLabelColor
        completedHeading.setAccessibilityIdentifier("operation-completed-heading")
        let clearCompleted = NSButton(title: String(localized: "Clear Completed"), target: self, action: #selector(clearCompletedOperations(_:)))
        clearCompleted.bezelStyle = .rounded
        clearCompleted.controlSize = .small
        clearCompleted.setAccessibilityIdentifier("operation-completed-clear")
        clearCompleted.setAccessibilityLabel(String(localized: "Clear completed operations"))
        let completedHeaderRow = NSStackView(views: [completedHeading, NSView(), clearCompleted])
        completedHeaderRow.orientation = .horizontal
        completedHeaderRow.alignment = .centerY

        let finishedTable = NSTableView()
        finishedTable.setAccessibilityIdentifier("operation-completed-table")
        finishedTable.setAccessibilityLabel(String(localized: "Completed operations"))
        finishedTable.usesAlternatingRowBackgroundColors = true
        finishedTable.rowHeight = 28
        finishedTable.dataSource = self
        finishedTable.delegate = self
        for (identifier, title, width) in [
            ("operation-name", String(localized: "Operation"), 220.0),
            ("operation-state", String(localized: "State"), 105.0),
            ("operation-destination", String(localized: "Destination"), 310.0),
            ("operation-actions", String(localized: "Actions"), 170.0)
        ] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
            column.title = title
            column.width = width
            finishedTable.addTableColumn(column)
        }
        let completedScroll = NSScrollView()
        completedScroll.documentView = finishedTable
        completedScroll.hasVerticalScroller = true
        completedScroll.borderType = .bezelBorder

        let resultScroll = NSTextView.scrollableTextView()
        let result = resultScroll.documentView as? NSTextView
        result?.isEditable = false
        result?.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        result?.textContainerInset = NSSize(width: 6, height: 5)
        result?.setAccessibilityIdentifier("operation-queue-result")
        result?.setAccessibilityLabel(String(localized: "Result"))
        resultScroll.borderType = .bezelBorder
        resultScroll.isHidden = true

        let stack = NSStackView(views: [controls, aggregate, indicator, inProgressHeading, scroll, completedHeaderRow, completedScroll, resultScroll])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        panel.contentView?.addSubview(stack)
        panel.initialFirstResponder = table
        table.nextKeyView = finishedTable
        finishedTable.nextKeyView = pause
        pause.nextKeyView = resume
        resume.nextKeyView = cancel
        cancel.nextKeyView = clearCompleted
        clearCompleted.nextKeyView = result ?? table
        result?.nextKeyView = table
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: panel.contentView!.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: panel.contentView!.trailingAnchor),
            stack.topAnchor.constraint(equalTo: panel.contentView!.topAnchor),
            stack.bottomAnchor.constraint(equalTo: panel.contentView!.bottomAnchor),
            controls.heightAnchor.constraint(equalToConstant: 28),
            indicator.heightAnchor.constraint(equalToConstant: 12),
            indicator.widthAnchor.constraint(equalTo: scroll.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 105),
            completedHeaderRow.widthAnchor.constraint(equalTo: scroll.widthAnchor),
            completedScroll.widthAnchor.constraint(equalTo: scroll.widthAnchor),
            completedScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 125),
            scroll.heightAnchor.constraint(equalTo: completedScroll.heightAnchor, multiplier: 0.85),
            resultScroll.heightAnchor.constraint(equalToConstant: 84),
            resultScroll.widthAnchor.constraint(equalTo: scroll.widthAnchor)
        ])
        operationsPanel = panel
        operationsTable = table
        completedTable = finishedTable
        clearCompletedButton = clearCompleted
        operationResult = result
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
        isReloadingOperations = true
        operationsTable?.reloadData()
        completedTable?.reloadData()
        let activeItems = inProgressRows
        let finishedItems = completedRows
        if let selectedOperationID, let index = activeItems.firstIndex(where: { $0.id == selectedOperationID }) {
            if let operationsTable, operationsTable.selectedRow != index {
                operationsTable.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            }
            completedTable?.deselectAll(nil)
        } else if let selectedOperationID, let index = finishedItems.firstIndex(where: { $0.id == selectedOperationID }) {
            if let completedTable, completedTable.selectedRow != index {
                completedTable.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            }
            operationsTable?.deselectAll(nil)
        } else {
            selectedOperationID = nil
            operationsTable?.deselectAll(nil)
            completedTable?.deselectAll(nil)
        }
        isReloadingOperations = false
        updateOperationResult()
        updateAggregateProgress()
        pauseButton?.isEnabled = !isTerminating && !isQueuePaused
        resumeButton?.isEnabled = !isTerminating && isQueuePaused
        let activeBackground = admissionOrder.activeBackgroundID.flatMap { id in rows.first { $0.id == id } }
        cancelActiveButton?.isEnabled = !isTerminating && activeBackground.map { $0.hasUnfinishedWork && !$0.cancelRequested } == true
        clearCompletedButton?.isEnabled = !isTerminating && !finishedItems.isEmpty
        rebuildOperationsKeyViewLoop()
        DispatchQueue.main.async { [weak self] in self?.rebuildOperationsKeyViewLoop() }
        onActivityChange?()
    }

    private func rebuildOperationsKeyViewLoop() {
        guard let panel = operationsPanel,
              let table = operationsTable,
              let finishedTable = completedTable,
              let pause = pauseButton,
              let resume = resumeButton,
              let cancel = cancelActiveButton,
              let clearCompleted = clearCompletedButton else { return }
        panel.contentView?.layoutSubtreeIfNeeded()
        func rowButtons(in tableView: NSTableView) -> [NSView] {
            var buttons: [NSView] = []
            func collect(_ view: NSView) {
                if let button = view as? NSButton, button.isEnabled, !button.isHidden {
                    buttons.append(button)
                }
                for child in view.subviews { collect(child) }
            }
            for row in 0..<tableView.numberOfRows {
                for column in 0..<tableView.numberOfColumns {
                    if let cell = tableView.view(atColumn: column, row: row, makeIfNecessary: false) {
                        collect(cell)
                    }
                }
            }
            return buttons
        }
        var chain: [NSView] = [table] + rowButtons(in: table)
            + [finishedTable] + rowButtons(in: finishedTable)
            + [pause, resume, cancel, clearCompleted]
        if let result = operationResult, result.enclosingScrollView?.isHidden == false {
            chain.append(result)
        }
        for (current, next) in zip(chain, chain.dropFirst()) {
            current.nextKeyView = next
        }
        chain.last?.nextKeyView = chain.first
        panel.initialFirstResponder = chain.first
    }

    private func updateAggregateProgress() {
        guard let aggregateIndicator else { return }
        let unfinished = rows.filter(\.hasUnfinishedWork)
        let transfers = unfinished.filter { $0.transferKind != nil }
        let otherOperations = unfinished.filter { $0.transferKind == nil }
        let hasRunningTransfer = transfers.contains(where: \.isActive)
        let showsTransferProgress = !transfers.isEmpty && (hasRunningTransfer || !otherOperations.contains(where: \.isActive))
        // Waiting jobs have not measured their sources. Include them once they start so
        // an unmeasured job in the FIFO cannot hide the current file's byte progress.
        let startedTransfers = transfers.filter(\.hasStarted)
        let progressRows = showsTransferProgress ? (startedTransfers.isEmpty ? transfers : startedTransfers) : otherOperations
        let display = OperationProgressDisplay(progressRows.map(\.progress), isTransfer: showsTransferProgress,
                                               isActive: hasRunningTransfer)
        aggregateLabel?.stringValue = display.detailText
        aggregateIndicator.show(display, allowsAnimation: !isTerminating && operationsPanel?.isVisible == true)
    }

    private func updateOperationResult() {
        let result = selectedOperationID.flatMap { id in rows.first { $0.id == id }?.result }
        if let operationResult, operationResult.string != (result ?? "") { operationResult.string = result ?? "" }
        operationResult?.enclosingScrollView?.isHidden = result == nil
    }

    func presentSummary(_ report: OperationReport, in window: NSWindow, summary: OperationSummary? = nil) {
        ownerWindow = window
        let context = OperationContext(afterDismissal: { [weak self] in
            self?.onSummaryDismissed?()
        })
        summaries.accept(report, context: context, summary: summary)
        scheduleSheetPresentation()
    }

    func scheduleSheetPresentation() {
        guard !isTerminating, !sheetPresentationScheduled else { return }
        sheetPresentationScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            sheetPresentationScheduled = false
            presentNextSheet()
        }
    }

    private func presentNextSheet() {
        guard !isTerminating, let ownerWindow else { return }
        let conflict = conflictPrompts.presented
        if let sheet = foreground?.sheet, sheet.isPresented {
            if conflict != nil || !queueOffers.isEmpty || summaries.hasPendingReports { sheet.dismiss() }
            return
        }
        guard ownerWindow.attachedSheet == nil, visibleConflict == nil, !summaries.isPresenting else { return }
        if let conflict {
            showConflictSheet(conflict)
        } else if !queueOffers.isEmpty {
            showQueueOffer(queueOffers.removeFirst(), in: ownerWindow)
        } else if summaries.hasPendingReports {
            summaries.presentNext(in: ownerWindow, advance: { [weak self] in self?.scheduleSheetPresentation() })
        } else {
            foreground?.sheet.present(on: ownerWindow)
        }
    }

    private func endForeground(_ id: UUID? = nil) {
        guard let transfer = foreground, id == nil || transfer.id == id else { return }
        foreground = nil
        transfer.sheet.dismiss()
        scheduleSheetPresentation()
    }

    private func showQueueOffer(_ offer: QueueOffer, in window: NSWindow) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Transfer could not start")
        alert.informativeText = offer.explanation
        alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1b}"
        let queue = alert.addButton(withTitle: String(localized: "Queue"))
        queue.setAccessibilityIdentifier("transfer-blocked-queue")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, !isTerminating else { return }
            if response == .alertSecondButtonReturn { offer.queue() }
            scheduleSheetPresentation()
        }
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
            self.scheduleSheetPresentation()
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
            defer { self.scheduleSheetPresentation() }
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
        scheduleSheetPresentation()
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
    private static func itemCount(for operation: FileOperation) -> Int {
        switch operation {
        case .copy(let sources, _), .move(let sources, _), .trash(let sources, _): return sources.count
        case .rename, .copyItem, .moveItem, .createDirectory: return 1
        }
    }

    private static func destination(for operation: FileOperation) -> PaneLocation? {
        switch operation {
        case .copy(_, let destination), .move(_, let destination):
            return .local(destination)
        case .copyItem(_, let destination), .moveItem(_, let destination), .rename(_, let destination):
            return .local(destination.deletingLastPathComponent())
        case .createDirectory(let directory):
            return .local(directory)
        case .trash:
            return nil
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

    private static func title(for operation: PaneOperation, directCopy: Bool = false) -> String {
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
        case .copy:
            let title = directCopy || operation.directCopy != nil ? String(localized: "Direct Copy (SMB)") : String(localized: "Copy")
            return "\(title) \(source) → \(destination)"
        case .move: return "\(String(localized: "Move")) \(source) → \(destination)"
        case .rename: return "\(String(localized: "Rename")) \(source)"
        case .createDirectory: return "\(String(localized: "Create folder")) \(operation.name ?? "")"
        case .delete: return "\(String(localized: "Delete")) \(source)"
        case .extractFromArchive: return "\(String(localized: "Extract")) \(source) → \(destination)"
        case .pack: return "\(String(localized: "Pack Archive")) \(operation.name ?? "") → \(destination)"
        }
    }
    private static func state(for report: PaneOperationReport) -> FileOperationQueueState {
        if report.items.first?.outcome == .uploadUnconfirmed { return .failed(String(localized: "Upload unconfirmed")) }
        if report.wasCancelled || report.items.contains(where: { $0.outcome == .cancelled }) { return .cancelled }
        if report.items.contains(where: { if case .failed = $0.outcome { true } else if case .unsupported = $0.outcome { true } else { false } }) {
            return .failed(String(localized: "Operation failed"))
        }
        return .completed
    }

    private static func unsupportedTransfer(_ operation: PaneOperation) -> PaneOperationReport {
        let message = if case .remote = operation.destination {
            String(localized: "Remote-to-remote copy is unsupported")
        } else {
            String(localized: "Copying this source into an archive location is unsupported")
        }
        return PaneOperationReport(items: [
            .init(source: operation.sources.first, destination: nil, outcome: .unsupported(message))
        ], wasCancelled: false)
    }

    private static func stateTitle(_ row: OperationRow, isQueuePaused: Bool = false) -> String {
        if row.hasUnfinishedWork && row.cancelRequested { return String(localized: "Cancelling…") }
        if row.phase == .finishingCurrentItem { return String(localized: "Finishing current item…") }
        if row.isDirectCopy, row.phase == .backgroundRunning, row.state == .running,
           isQueuePaused || row.individuallyPaused { return String(localized: "Pausing after current item…") }
        switch row.state {
        case .queued: return String(localized: "Queued")
        case .running: return row.phase == .foreground ? String(localized: "Foreground") : String(localized: "Running")
        case .paused: return String(localized: "Paused")
        case .completed: return String(localized: "Completed")
        case .failed(let message): return String(localized: String.LocalizationValue(message))
        case .cancelled: return String(localized: "Cancelled")
        }
    }
}
