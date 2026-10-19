import AppKit
import WscommanderCore
import os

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

@MainActor
final class FileOperationPresenter: NSObject, NSWindowDelegate {
    private let operations: any FileOperations = LocalFileOperations()
    private let progressUpdates = ProgressUpdateCoalescer()
    private let signposter = OSSignposter(subsystem: "com.wscommander.app", category: "File Operations")
    private weak var ownerWindow: NSWindow?
    private var panel: NSPanel?
    private var statusLabel: NSTextField?
    private var progressIndicator: NSProgressIndicator?
    private var cancelButton: NSButton?
    private var task: Task<Void, Never>?
    private var finishing = false

    func run(_ operation: FileOperation, in window: NSWindow, completion: @escaping (FileOperationReport) -> Void) {
        guard task == nil else {
            statusLabel?.stringValue = "An operation is already in progress."
            return
        }
        ownerWindow = window
        finishing = false
        showProgressPanel()
        let progressUpdates = self.progressUpdates
        task = Task { [weak self] in
            guard let self else { return }
            let interval = signposter.beginInterval("File Operation")
            defer { signposter.endInterval("File Operation", interval) }
            let report = await operations.perform(
                operation,
                resolveConflict: { [weak self] conflict in
                    guard let self else { return .cancelRemaining }
                    return await self.resolve(conflict)
                },
                progress: { [weak self] update in
                    progressUpdates.submit(update) { [weak self] update in
                        Task { @MainActor [weak self] in self?.updateProgress(update) }
                    }
                }
            )
            complete(report, completion: completion)
        }
    }

    @objc private func cancelOperation(_ sender: Any?) {
        guard task != nil else { return }
        cancelButton?.isEnabled = false
        cancelButton?.title = "Cancelling…"
        statusLabel?.stringValue = "Cancelling after the current filesystem step…"
        task?.cancel()
    }

    func windowWillClose(_ notification: Notification) {
        guard !finishing, task != nil else { return }
        cancelOperation(nil)
    }

    private func showProgressPanel() {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 132), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.title = "File Operation"
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        let label = NSTextField(labelWithString: "Preparing…")
        label.lineBreakMode = .byTruncatingMiddle
        let progress = NSProgressIndicator()
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 1
        progress.doubleValue = 0
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelOperation(_:)))
        cancel.bezelStyle = .rounded
        let stack = NSStackView(views: [label, progress, cancel])
        stack.orientation = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 16, right: 18)
        panel.contentView?.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: panel.contentView!.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: panel.contentView!.trailingAnchor),
            stack.topAnchor.constraint(equalTo: panel.contentView!.topAnchor),
            stack.bottomAnchor.constraint(equalTo: panel.contentView!.bottomAnchor),
            cancel.widthAnchor.constraint(equalToConstant: 96)
        ])
        self.panel = panel
        statusLabel = label
        progressIndicator = progress
        cancelButton = cancel
        panel.center()
        panel.makeKeyAndOrderFront(nil)
    }

    private func updateProgress(_ update: FileOperationProgress) {
        guard task != nil else { return }
        let itemName = update.currentPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Preparing…"
        statusLabel?.stringValue = "\(itemName) · \(update.completedItems) of \(update.totalItems) items · \(ByteCountFormatter.string(fromByteCount: update.bytesCopied, countStyle: .file))"
        if update.bytesCopied > 0 {
            progressIndicator?.isIndeterminate = true
            progressIndicator?.startAnimation(nil)
        } else {
            progressIndicator?.stopAnimation(nil)
            progressIndicator?.isIndeterminate = false
            progressIndicator?.doubleValue = update.totalItems > 0 ? Double(update.completedItems) / Double(update.totalItems) : 0
        }
    }

    private func resolve(_ conflict: FileConflict) async -> ConflictResolution {
        await withCheckedContinuation { continuation in
            guard let ownerWindow else {
                continuation.resume(returning: .cancelRemaining)
                return
            }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "An item already exists"
            alert.informativeText = "\(conflict.destination.lastPathComponent) already exists at the destination. Choose whether to replace it, skip this item, or cancel the remaining operation."
            alert.addButton(withTitle: "Replace")
            alert.addButton(withTitle: "Skip")
            alert.addButton(withTitle: "Cancel Remaining")
            alert.beginSheetModal(for: ownerWindow) { response in
                switch response {
                case .alertFirstButtonReturn: continuation.resume(returning: .replace)
                case .alertSecondButtonReturn: continuation.resume(returning: .skip)
                default: continuation.resume(returning: .cancelRemaining)
                }
            }
        }
    }

    private func complete(_ report: FileOperationReport, completion: (FileOperationReport) -> Void) {
        if let pending = progressUpdates.flush() { updateProgress(pending) }
        finishing = true
        panel?.delegate = nil
        panel?.close()
        panel = nil
        statusLabel = nil
        progressIndicator = nil
        cancelButton = nil
        task = nil
        completion(report)
    }
}
