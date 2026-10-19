import AppKit
import os
import WscommanderCore

@MainActor
final class BatchRenameWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSWindowDelegate {
    private struct PreviewRow {
        let pair: BatchRenamePair
        let resultText: String
    }

    private var selection: [URL]
    private let findField = NSTextField()
    private let replaceField = NSTextField()
    private let prefixField = NSTextField()
    private let suffixField = NSTextField()
    private let basenameChoice = NSPopUpButton()
    private let extensionChoice = NSPopUpButton()
    private let counterToggle = NSButton(checkboxWithTitle: "Append counter", target: nil, action: nil)
    private let counterStartField = NSTextField(string: "1")
    private let counterStepField = NSTextField(string: "1")
    private let counterWidthField = NSTextField(string: "3")
    private let table = NSTableView()
    private let status = NSTextField(wrappingLabelWithString: "Preview the selected names before applying any changes.")
    private let progress = NSProgressIndicator()
    private let applyButton = NSButton(title: "Apply", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private let executor = BatchRenameExecutor()
    private let progressRelay = BatchRenameProgressRelay()
    private let signposter = OSSignposter(subsystem: "com.wscommander.app", category: "Batch Rename")
    private var currentPlan: BatchRenamePlan?
    private var rows: [PreviewRow] = []
    private var validationIssues: [BatchRenameIssue] = []
    private var executionResults: [FileOperationItemResult] = []
    private var validationTask: Task<Void, Never>?
    private var executionTask: Task<BatchRenameReport, Never>?
    private var validationGeneration = UUID()
    private var executionGeneration = UUID()
    private(set) var isRunning = false
    var onDidApply: (() -> Void)?

    init(selection: [URL]) {
        self.selection = selection
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 620), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Batch Rename"
        window.minSize = NSSize(width: 760, height: 500)
        super.init(window: window)
        window.delegate = self
        buildInterface()
        updatePreview()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    func updateSelection(_ selection: [URL]) {
        guard !isRunning else { return }
        validationTask?.cancel()
        self.selection = selection
        updatePreview()
    }

    func windowWillClose(_ notification: Notification) {
        validationTask?.cancel()
        executionTask?.cancel()
        progressRelay.finish()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let preview = rows[row]
        let identifier = tableColumn?.identifier ?? NSUserInterfaceItemIdentifier("old")
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView ?? {
            let view = NSTableCellView()
            let text = NSTextField(labelWithString: "")
            text.lineBreakMode = .byTruncatingMiddle
            text.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(text)
            view.textField = text
            NSLayoutConstraint.activate([
                text.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
                text.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
                text.centerYAnchor.constraint(equalTo: view.centerYAnchor)
            ])
            view.identifier = identifier
            return view
        }()
        switch identifier.rawValue {
        case "old": cell.textField?.stringValue = preview.pair.oldName
        case "new": cell.textField?.stringValue = preview.pair.newName
        default: cell.textField?.stringValue = preview.resultText
        }
        return cell
    }

    func controlTextDidChange(_ notification: Notification) { updatePreview() }

    private func buildInterface() {
        for field in [findField, replaceField, prefixField, suffixField, counterStartField, counterStepField, counterWidthField] {
            field.delegate = self
            field.font = .systemFont(ofSize: 13)
        }
        findField.placeholderString = "Find in basename"
        replaceField.placeholderString = "Replacement"
        prefixField.setAccessibilityIdentifier("batch-rename-prefix")
        prefixField.placeholderString = "Prefix"
        suffixField.placeholderString = "Suffix"
        counterStartField.setAccessibilityIdentifier("batch-rename-counter-start")
        counterStepField.placeholderString = "Step"
        counterWidthField.placeholderString = "Width"

        for choice in [basenameChoice, extensionChoice] {
            choice.addItems(withTitles: ["Keep", "Uppercase", "Lowercase"])
            choice.target = self
            choice.action = #selector(ruleChanged(_:))
        }
        basenameChoice.setAccessibilityIdentifier("batch-rename-basename-transform")
        extensionChoice.setAccessibilityIdentifier("batch-rename-extension-transform")
        counterToggle.target = self
        counterToggle.action = #selector(ruleChanged(_:))

        addColumn("Original name", identifier: "old", width: 260)
        addColumn("New name", identifier: "new", width: 300)
        addColumn("Validation / result", identifier: "result", width: 300)
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityIdentifier("batch-rename-preview-table")

        let findRow = NSStackView(views: [fieldGroup("Find", findField), fieldGroup("Replace", replaceField)])
        let affixRow = NSStackView(views: [fieldGroup("Prefix", prefixField), fieldGroup("Suffix", suffixField)])
        let transformRow = NSStackView(views: [fieldGroup("Basename", basenameChoice), fieldGroup("Extension", extensionChoice)])
        let counterRow = NSStackView(views: [counterToggle, fieldGroup("Start", counterStartField), fieldGroup("Step", counterStepField), fieldGroup("Zero-pad width", counterWidthField)])
        for row in [findRow, affixRow, transformRow, counterRow] {
            row.orientation = .horizontal
            row.spacing = 12
            row.alignment = .centerY
        }

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 1
        progress.isDisplayedWhenStopped = false
        status.lineBreakMode = .byWordWrapping
        status.setAccessibilityIdentifier("batch-rename-status")
        status.maximumNumberOfLines = 2
        applyButton.target = self
        applyButton.action = #selector(applyRename(_:))
        applyButton.setAccessibilityIdentifier("batch-rename-apply")
        applyButton.isEnabled = false
        cancelButton.target = self
        cancelButton.action = #selector(cancelRename(_:))
        cancelButton.isEnabled = false

        let buttonRow = NSStackView(views: [progress, status, cancelButton, applyButton])
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 10
        let stack = NSStackView(views: [findRow, affixRow, transformRow, counterRow, scroll, buttonRow])
        stack.orientation = .vertical
        stack.spacing = 9
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        window?.contentView?.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: window!.contentView!.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: window!.contentView!.trailingAnchor),
            stack.topAnchor.constraint(equalTo: window!.contentView!.topAnchor),
            stack.bottomAnchor.constraint(equalTo: window!.contentView!.bottomAnchor),
            findRow.heightAnchor.constraint(equalToConstant: 28),
            affixRow.heightAnchor.constraint(equalToConstant: 28),
            transformRow.heightAnchor.constraint(equalToConstant: 28),
            counterRow.heightAnchor.constraint(equalToConstant: 28),
            buttonRow.heightAnchor.constraint(equalToConstant: 38),
            progress.widthAnchor.constraint(equalToConstant: 100),
            cancelButton.widthAnchor.constraint(equalToConstant: 88),
            applyButton.widthAnchor.constraint(equalToConstant: 88),
            counterStartField.widthAnchor.constraint(equalToConstant: 64),
            counterStepField.widthAnchor.constraint(equalToConstant: 64),
            counterWidthField.widthAnchor.constraint(equalToConstant: 64)
        ])
    }

    private func fieldGroup(_ title: String, _ control: NSView) -> NSStackView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11)
        let group = NSStackView(views: [label, control])
        group.orientation = .vertical
        group.spacing = 2
        group.alignment = .leading
        return group
    }

    private func addColumn(_ title: String, identifier: String, width: CGFloat) {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
        column.title = title
        column.width = width
        table.addTableColumn(column)
    }

    @objc private func ruleChanged(_ sender: Any?) { updatePreview() }

    private func selectedRules() -> (BatchRenameRules, [BatchRenameIssue]) {
        var issues: [BatchRenameIssue] = []
        var counter: BatchRenameCounter?
        if counterToggle.state == .on {
            if let start = Int64(counterStartField.stringValue),
               let step = Int64(counterStepField.stringValue),
               let width = Int(counterWidthField.stringValue) {
                counter = BatchRenameCounter(start: start, step: step, zeroPaddingWidth: width)
            } else {
                issues.append(BatchRenameIssue(kind: .invalidRules, pairIndices: Array(selection.indices), message: "Counter start, step, and width must be whole numbers."))
            }
        }
        let transforms = BatchRenameTextTransform.allCases
        let basename = transforms.indices.contains(basenameChoice.indexOfSelectedItem) ? transforms[basenameChoice.indexOfSelectedItem] : .keep
        let fileExtension = transforms.indices.contains(extensionChoice.indexOfSelectedItem) ? transforms[extensionChoice.indexOfSelectedItem] : .keep
        return (BatchRenameRules(find: findField.stringValue, replace: replaceField.stringValue, prefix: prefixField.stringValue, suffix: suffixField.stringValue, basenameTransform: basename, extensionTransform: fileExtension, counter: counter), issues)
    }

    private func updatePreview() {
        guard !isRunning else { return }
        validationTask?.cancel()
        let generation = UUID()
        validationGeneration = generation
        let (rules, ruleIssues) = selectedRules()
        let plan = BatchRenamePlanner.makePlan(selection: selection, rules: rules)
        currentPlan = plan
        executionResults = []
        validationIssues = ruleIssues + plan.issues
        rows = plan.pairs.map { PreviewRow(pair: $0, resultText: "Checking…") }
        table.reloadData()
        applyButton.isEnabled = false

        guard validationIssues.isEmpty else {
            refreshRows()
            status.stringValue = validationIssues.map(\.message).joined(separator: "  ")
            return
        }
        status.stringValue = "Checking target names and filesystem collisions…"
        let executor = self.executor
        validationTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 100_000_000) }
            catch { return }
            let issues = await Task.detached(priority: .utility) { executor.validate(plan) }.value
            guard let self, !Task.isCancelled, self.validationGeneration == generation else { return }
            self.validationIssues = issues
            self.refreshRows()
            self.applyButton.isEnabled = issues.isEmpty && !self.isRunning
            self.status.stringValue = issues.isEmpty
                ? "\(plan.pairs.count) preview item(s) ready. No changes made. Apply stages siblings; rollback is best-effort and not atomic."
                : issues.map(\.message).joined(separator: "  ")
            self.validationTask = nil
        }
    }

    private func refreshRows() {
        rows = currentPlan?.pairs.enumerated().map { index, pair in
            let result: String
            if executionResults.indices.contains(index) {
                result = outcomeText(executionResults[index].outcome)
            } else {
                let messages = validationIssues.filter { $0.pairIndices.isEmpty || $0.pairIndices.contains(index) }.map(\.message)
                result = messages.isEmpty ? "Ready" : messages.joined(separator: "; ")
            }
            return PreviewRow(pair: pair, resultText: result)
        } ?? []
        table.reloadData()
    }

    private func outcomeText(_ outcome: FileOperationOutcome) -> String {
        switch outcome {
        case .completed: return "Renamed"
        case .skipped: return "Skipped"
        case .cancelled: return "Cancelled"
        case .failed(let message): return "Not applied: \(message)"
        case .partialOutput(let url, let message): return "Partial at \(url?.lastPathComponent ?? "unknown"): \(message)"
        }
    }

    @objc private func applyRename(_ sender: Any?) {
        guard let plan = currentPlan, validationIssues.isEmpty, !isRunning else { return }
        isRunning = true
        applyButton.isEnabled = false
        cancelButton.isEnabled = true
        setRuleControlsEnabled(false)
        progress.isIndeterminate = true
        progress.startAnimation(nil)
        status.stringValue = "Preparing batch rename…"
        executionResults = []
        refreshRows()
        progressRelay.finish()
        let generation = UUID()
        executionGeneration = generation
        let executor = self.executor
        let relay = progressRelay
        let signposter = self.signposter
        let worker = Task.detached(priority: .userInitiated) {
            let interval = signposter.beginInterval("Batch Rename")
            defer { signposter.endInterval("Batch Rename", interval) }
            return executor.execute(plan) { update in
                relay.submit(update) { [weak self] update in
                    Task { @MainActor [weak self] in
                        guard let self, self.executionGeneration == generation else { return }
                        self.status.stringValue = self.progressText(update)
                    }
                }
            }
        }
        executionTask = worker
        Task { @MainActor [weak self] in
            let report = await worker.value
            guard let self, self.executionGeneration == generation else { return }
            self.finish(report)
        }
    }

    @objc private func cancelRename(_ sender: Any?) {
        executionTask?.cancel()
        status.stringValue = "Cancelling; restoring original names where possible…"
        cancelButton.isEnabled = false
    }

    private func finish(_ report: BatchRenameReport) {
        progressRelay.finish()
        progress.stopAnimation(nil)
        progress.isIndeterminate = false
        progress.doubleValue = 1
        cancelButton.isEnabled = false
        isRunning = false
        executionTask = nil
        executionResults = report.items
        validationIssues = report.validationIssues
        refreshRows()
        let completed = report.items.filter { $0.outcome == .completed }.count
        let partial = report.items.filter { if case .partialOutput = $0.outcome { return true }; return false }.count
        let failed = report.items.filter { if case .failed = $0.outcome { return true }; return false }.count
        let cancelled = report.items.filter { $0.outcome == .cancelled }.count
        let summary = "Batch rename finished: \(completed) completed, \(failed) failed, \(partial) partial, \(cancelled) cancelled. Atomicity is not guaranteed; see each row for rollback results."
        status.stringValue = report.validationIssues.isEmpty ? summary : summary + "  " + report.validationIssues.map(\.message).joined(separator: "  ")
        setRuleControlsEnabled(true)
        applyButton.isEnabled = false
        onDidApply?()
    }

    private func progressText(_ update: BatchRenameProgress) -> String {
        let phase: String
        switch update.phase {
        case .validating: phase = "Validating"
        case .staging: phase = "Staging"
        case .committing: phase = "Renaming"
        case .rollingBack: phase = "Rolling back"
        }
        return "\(phase) · \(update.completedItems) of \(update.totalItems)"
    }

    private func setRuleControlsEnabled(_ enabled: Bool) {
        [findField, replaceField, prefixField, suffixField, basenameChoice, extensionChoice, counterToggle, counterStartField, counterStepField, counterWidthField].forEach { $0.isEnabled = enabled }
    }
}

private final class BatchRenameProgressRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: BatchRenameProgress?
    private var isScheduled = false
    private var generation = 0

    func submit(_ update: BatchRenameProgress, deliver: @escaping @Sendable (BatchRenameProgress) -> Void) {
        lock.lock()
        pending = update
        guard !isScheduled else { lock.unlock(); return }
        isScheduled = true
        generation += 1
        let token = generation
        lock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            guard self.isScheduled, self.generation == token else { self.lock.unlock(); return }
            let latest = self.pending
            self.pending = nil
            self.isScheduled = false
            self.lock.unlock()
            if let latest { deliver(latest) }
        }
    }

    func finish() {
        lock.lock()
        pending = nil
        isScheduled = false
        generation += 1
        lock.unlock()
    }
}
