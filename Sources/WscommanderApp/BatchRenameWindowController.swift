import Darwin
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
    private let regexToggle = NSButton(checkboxWithTitle: "Regex", target: nil, action: nil)
    private let caseSensitiveToggle = NSButton(checkboxWithTitle: "Case-sensitive", target: nil, action: nil)
    private let firstOnlyToggle = NSButton(checkboxWithTitle: "First match only", target: nil, action: nil)
    private let includeExtensionToggle = NSButton(checkboxWithTitle: "Include extension", target: nil, action: nil)
    private let prefixField = NSTextField()
    private let nameMaskField = NSTextField()
    private let extensionMaskField = NSTextField()
    private let suffixField = NSTextField()
    private let basenameChoice = NSPopUpButton()
    private let extensionChoice = NSPopUpButton()
    private let counterToggle = NSButton(checkboxWithTitle: "Append counter", target: nil, action: nil)
    private let counterStartField = NSTextField(string: "1")
    private let counterStepField = NSTextField(string: "1")
    private let counterWidthField = NSTextField(string: "3")
    private let counterResetToggle = NSButton(checkboxWithTitle: "Reset for each folder", target: nil, action: nil)
    private let previewOrderChoice = NSPopUpButton()
    private let editNamesButton = NSButton(title: "Edit new names…", target: nil, action: nil)
    private let presetChoice = NSPopUpButton()
    private let presetNameField = NSTextField()
    private let savePresetButton = NSButton(title: "Save Preset…", target: nil, action: nil)
    private let deletePresetButton = NSButton(title: "Delete Preset", target: nil, action: nil)
    private let presetStore: BatchRenamePresetStore
    private let lastSettingsStore: BatchRenameSettingsStore
    private var presets: [BatchRenamePreset] = []
    private let table = NSTableView()
    private let status = NSTextField(wrappingLabelWithString: "Preview the selected names before applying any changes.")
    private let progress = NSProgressIndicator()
    private let applyButton = NSButton(title: "Apply", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private let executor = BatchRenameExecutor()
    private let undoStore: RenameUndoStore
    private let progressRelay = BatchRenameProgressRelay()
    private let signposter = OSSignposter(subsystem: "com.wscommander.app", category: "Batch Rename")
    private var currentPlan: BatchRenamePlan?
    private var editedNames: [String]?
    private var rows: [PreviewRow] = []
    private var validationIssues: [BatchRenameIssue] = []
    private var executionResults: [FileOperationItemResult] = []
    private var validationTask: Task<Void, Never>?
    private var executionTask: Task<BatchRenameReport, Never>?
    private var validationGeneration = UUID()
    private var executionGeneration = UUID()
    private(set) var isRunning = false
    var onDidApply: (() -> Void)?

    init(selection: [URL], undoDirectoryURL: URL? = nil, presetFileURL: URL? = nil, lastSettingsFileURL: URL? = nil) {
        self.selection = selection
        let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let base = applicationSupport.appendingPathComponent("Wscommander", isDirectory: true)
        self.undoStore = RenameUndoStore(directoryURL: undoDirectoryURL ?? base.appendingPathComponent("rename-undo", isDirectory: true))
        self.presetStore = BatchRenamePresetStore(fileURL: presetFileURL ?? base.appendingPathComponent("rename-presets.json"))
        self.lastSettingsStore = BatchRenameSettingsStore(fileURL: lastSettingsFileURL ?? base.appendingPathComponent("rename-settings.json"))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 620), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Batch Rename"
        window.minSize = NSSize(width: 760, height: 500)
        super.init(window: window)
        window.delegate = self
        buildInterface()
        loadSavedSettings()
        reloadPresets()
        updatePreview()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    static func undoLast(directoryURL: URL? = nil) throws -> RenameUndoReport {
        let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let store = RenameUndoStore(directoryURL: directoryURL ?? applicationSupport.appendingPathComponent("Wscommander/rename-undo", isDirectory: true))
        return try store.undo()
    }
    private func apply(_ rules: BatchRenameRules) {
        findField.stringValue = rules.replacementPairs.isEmpty ? rules.find : rules.replacementPairs.map(\.search).joined(separator: "|")
        replaceField.stringValue = rules.replacementPairs.isEmpty ? rules.replace : rules.replacementPairs.map(\.replacement).joined(separator: "|")
        prefixField.stringValue = rules.prefix
        suffixField.stringValue = rules.suffix
        nameMaskField.stringValue = rules.nameMask ?? ""
        extensionMaskField.stringValue = rules.extensionMask ?? ""
        regexToggle.state = rules.usesRegularExpressions ? .on : .off
        caseSensitiveToggle.state = rules.isCaseSensitive ? .on : .off
        firstOnlyToggle.state = rules.replacesFirstOnly ? .on : .off
        includeExtensionToggle.state = rules.includesExtension ? .on : .off
        counterToggle.state = rules.appendsCounter ? .on : .off
        counterStepField.stringValue = String(rules.counter?.step ?? 1)
        counterWidthField.stringValue = String(rules.counter?.zeroPaddingWidth ?? 3)
        counterResetToggle.state = rules.counter?.resetForEachFolder == true ? .on : .off
        basenameChoice.selectItem(at: BatchRenameTextTransform.allCases.firstIndex(of: rules.basenameTransform) ?? 0)
        extensionChoice.selectItem(at: BatchRenameTextTransform.allCases.firstIndex(of: rules.extensionTransform) ?? 0)
        previewOrderChoice.selectItem(at: BatchRenamePreviewOrder.allCases.firstIndex(of: rules.previewOrder) ?? 0)
    }

    private func loadSavedSettings() {
        do {
            if let rules = try lastSettingsStore.load() { apply(rules) }
        } catch {
            status.stringValue = "Could not load saved rename settings: \(error.localizedDescription)"
        }
    }

    private func reloadPresets() {
        do {
            presets = try presetStore.load()
            presetChoice.removeAllItems()
            presetChoice.addItems(withTitles: presets.map(\.name))
            if presets.isEmpty { presetChoice.addItem(withTitle: "No presets") }
            deletePresetButton.isEnabled = !presets.isEmpty
        } catch {
            status.stringValue = "Could not load rename presets: \(error.localizedDescription)"
        }
    }

    @objc private func presetSelected(_ sender: Any?) {
        guard presets.indices.contains(presetChoice.indexOfSelectedItem) else { return }
        editedNames = nil
        apply(presets[presetChoice.indexOfSelectedItem].rules)
        updatePreview()
    }

    @objc private func savePreset(_ sender: Any?) {
        let name = presetNameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { status.stringValue = "Preset name cannot be empty."; return }
        let (rules, issues) = selectedRules()
        guard issues.isEmpty else { status.stringValue = issues.map(\.message).joined(separator: "  "); return }
        do {
            try presetStore.save(BatchRenamePreset(name: name, rules: rules))
            reloadPresets()
            if let index = presets.firstIndex(where: { $0.name == name }) { presetChoice.selectItem(at: index) }
        } catch {
            status.stringValue = "Could not save rename preset: \(error.localizedDescription)"
        }
    }

    @objc private func deletePreset(_ sender: Any?) {
        guard presets.indices.contains(presetChoice.indexOfSelectedItem) else { return }
        let name = presets[presetChoice.indexOfSelectedItem].name
        do {
            try presetStore.delete(named: name)
            reloadPresets()
        } catch {
            status.stringValue = "Could not delete rename preset: \(error.localizedDescription)"
        }
    }
    func updateSelection(_ selection: [URL]) {
        guard !isRunning else { return }
        validationTask?.cancel()
        editedNames = nil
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
        let highlighted = validationIssues.contains { $0.pairIndices.isEmpty || $0.pairIndices.contains(row) }
        cell.textField?.textColor = highlighted ? .systemRed : .labelColor
        return cell
    }

    func controlTextDidChange(_ notification: Notification) {
        editedNames = nil
        updatePreview()
    }

    private func buildInterface() {
        for field in [findField, replaceField, prefixField, suffixField, counterStartField, counterStepField, counterWidthField, nameMaskField, extensionMaskField] {
            field.delegate = self
            field.font = .systemFont(ofSize: 13)
        }
        findField.placeholderString = "Search terms, multiple pairs separated by |"
        replaceField.placeholderString = "Replacement terms, multiple pairs separated by |"
        findField.setAccessibilityIdentifier("batch-rename-find")
        replaceField.setAccessibilityIdentifier("batch-rename-replace")
        prefixField.setAccessibilityIdentifier("batch-rename-prefix")
        prefixField.placeholderString = "Prefix"
        suffixField.placeholderString = "Suffix"
        nameMaskField.placeholderString = "Name mask ([N]_[C])"
        extensionMaskField.placeholderString = "Extension mask ([E])"
        nameMaskField.setAccessibilityIdentifier("batch-rename-name-mask")
        extensionMaskField.setAccessibilityIdentifier("batch-rename-extension-mask")
        counterStartField.setAccessibilityIdentifier("batch-rename-counter-start")
        counterStepField.placeholderString = "Step"
        counterWidthField.placeholderString = "Width"

        for choice in [basenameChoice, extensionChoice] {
            choice.addItems(withTitles: ["Keep", "Uppercase", "Lowercase", "First letter uppercase", "First of each word"])
            choice.target = self
            choice.action = #selector(ruleChanged(_:))
        }
        basenameChoice.setAccessibilityIdentifier("batch-rename-basename-transform")
        extensionChoice.setAccessibilityIdentifier("batch-rename-extension-transform")
        counterToggle.target = self
        counterToggle.action = #selector(ruleChanged(_:))
        counterResetToggle.target = self
        counterResetToggle.action = #selector(ruleChanged(_:))
        previewOrderChoice.addItems(withTitles: ["Pane order", "Name", "Date", "Size"])
        previewOrderChoice.target = self
        previewOrderChoice.action = #selector(ruleChanged(_:))
        editNamesButton.target = self
        editNamesButton.action = #selector(editNewNames(_:))
        regexToggle.setAccessibilityIdentifier("batch-rename-regex")
        caseSensitiveToggle.setAccessibilityIdentifier("batch-rename-case-sensitive")
        firstOnlyToggle.setAccessibilityIdentifier("batch-rename-first-only")
        includeExtensionToggle.setAccessibilityIdentifier("batch-rename-include-extension")
        for toggle in [regexToggle, caseSensitiveToggle, firstOnlyToggle, includeExtensionToggle] {
            toggle.target = self
            toggle.action = #selector(ruleChanged(_:))
        }
        caseSensitiveToggle.state = .on
        presetNameField.placeholderString = "Preset name"
        presetNameField.setAccessibilityIdentifier("batch-rename-preset-name")
        presetChoice.target = self
        presetChoice.action = #selector(presetSelected(_:))
        presetChoice.setAccessibilityIdentifier("batch-rename-presets")
        savePresetButton.setAccessibilityIdentifier("batch-rename-save-preset")
        deletePresetButton.setAccessibilityIdentifier("batch-rename-delete-preset")
        savePresetButton.target = self
        savePresetButton.action = #selector(savePreset(_:))
        deletePresetButton.target = self
        deletePresetButton.action = #selector(deletePreset(_:))

        addColumn("Original name", identifier: "old", width: 260)
        addColumn("New name", identifier: "new", width: 300)
        addColumn("Validation / result", identifier: "result", width: 300)
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityIdentifier("batch-rename-preview-table")

        let findRow = NSStackView(views: [fieldGroup("Find", findField), fieldGroup("Replace", replaceField)])
        let replaceOptionsRow = NSStackView(views: [regexToggle, caseSensitiveToggle, firstOnlyToggle, includeExtensionToggle])
        let maskRow = NSStackView(views: [fieldGroup("Name mask", nameMaskField), fieldGroup("Extension mask", extensionMaskField)])
        let affixRow = NSStackView(views: [fieldGroup("Prefix", prefixField), fieldGroup("Suffix", suffixField)])
        let transformRow = NSStackView(views: [fieldGroup("Basename", basenameChoice), fieldGroup("Extension", extensionChoice)])
        let presetRow = NSStackView(views: [fieldGroup("Preset", presetChoice), fieldGroup("Preset name", presetNameField), savePresetButton, deletePresetButton])
        let counterRow = NSStackView(views: [counterToggle, fieldGroup("Start", counterStartField), fieldGroup("Step", counterStepField), fieldGroup("Zero-pad width", counterWidthField), counterResetToggle, fieldGroup("Preview order", previewOrderChoice), editNamesButton])
        for row in [presetRow, findRow, replaceOptionsRow, maskRow, affixRow, transformRow, counterRow] {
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
        let stack = NSStackView(views: [presetRow, findRow, replaceOptionsRow, maskRow, affixRow, transformRow, counterRow, scroll, buttonRow])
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
            presetRow.heightAnchor.constraint(equalToConstant: 28),
            replaceOptionsRow.heightAnchor.constraint(equalToConstant: 24),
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

    @objc private func ruleChanged(_ sender: Any?) {
        editedNames = nil
        updatePreview()
    }

    @objc private func editNewNames(_ sender: Any?) {
        let computedNames = currentPlan?.pairs.map(\.newName) ?? []
        guard !computedNames.isEmpty else { return }
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 480, height: 260))
        editor.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        editor.string = (editedNames ?? computedNames).joined(separator: "\n")
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 480, height: 260))
        scroll.hasVerticalScroller = true
        scroll.documentView = editor
        let alert = NSAlert()
        alert.messageText = "Edit new names"
        alert.informativeText = "Enter exactly one valid filename per line, in preview order."
        alert.accessoryView = scroll
        alert.addButton(withTitle: "Use Names")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            editedNames = try BatchRenameEditedNames.parse(editor.string, expectedCount: computedNames.count)
            updatePreview()
        } catch {
            editedNames = nil
            status.stringValue = error.localizedDescription
            applyButton.isEnabled = false
        }
    }

    private func selectedRules() -> (BatchRenameRules, [BatchRenameIssue]) {
        var issues: [BatchRenameIssue] = []
        var counter: BatchRenameCounter?
        let maskUsesCounter = nameMaskField.stringValue.contains("[C") || extensionMaskField.stringValue.contains("[C")
        if counterToggle.state == .on || maskUsesCounter {
            if let start = Int64(counterStartField.stringValue),
               let step = Int64(counterStepField.stringValue),
               let width = Int(counterWidthField.stringValue) {
                counter = BatchRenameCounter(start: start, step: step, zeroPaddingWidth: width, resetForEachFolder: counterResetToggle.state == .on)
            } else {
                issues.append(BatchRenameIssue(kind: .invalidRules, pairIndices: Array(selection.indices), message: "Counter start, step, and width must be whole numbers."))
            }
        }
        let searchValues = findField.stringValue.components(separatedBy: "|")
        let replacementValues = replaceField.stringValue.components(separatedBy: "|")
        var replacementPairs: [BatchRenameReplacementPair] = []
        if !findField.stringValue.isEmpty || !replaceField.stringValue.isEmpty {
            guard searchValues.count == replacementValues.count, searchValues.allSatisfy({ !$0.isEmpty }) else {
                issues.append(BatchRenameIssue(kind: .invalidRules, pairIndices: Array(selection.indices), message: "Search and replacement must contain the same number of non-empty | separated pairs."))
                return (BatchRenameRules(), issues)
            }
            replacementPairs = zip(searchValues, replacementValues).map { BatchRenameReplacementPair(search: $0, replacement: $1) }
        }
        let transforms = BatchRenameTextTransform.allCases
        let basename = transforms.indices.contains(basenameChoice.indexOfSelectedItem) ? transforms[basenameChoice.indexOfSelectedItem] : .keep
        let fileExtension = transforms.indices.contains(extensionChoice.indexOfSelectedItem) ? transforms[extensionChoice.indexOfSelectedItem] : .keep
        return (BatchRenameRules(find: findField.stringValue, replace: replaceField.stringValue, prefix: prefixField.stringValue, suffix: suffixField.stringValue, basenameTransform: basename, extensionTransform: fileExtension, counter: counter, appendsCounter: counterToggle.state == .on, nameMask: nameMaskField.stringValue.isEmpty ? nil : nameMaskField.stringValue, extensionMask: extensionMaskField.stringValue.isEmpty ? nil : extensionMaskField.stringValue, replacementPairs: replacementPairs, usesRegularExpressions: regexToggle.state == .on, isCaseSensitive: caseSensitiveToggle.state == .on, replacesFirstOnly: firstOnlyToggle.state == .on, includesExtension: includeExtensionToggle.state == .on, previewOrder: BatchRenamePreviewOrder.allCases.indices.contains(previewOrderChoice.indexOfSelectedItem) ? BatchRenamePreviewOrder.allCases[previewOrderChoice.indexOfSelectedItem] : .paneOrder), issues)
    }

    private func orderedSelection() -> [URL] {
        let indexed = selection.enumerated()
        switch previewOrderChoice.indexOfSelectedItem {
        case 1:
            return indexed.sorted {
                let comparison = $0.element.lastPathComponent.localizedStandardCompare($1.element.lastPathComponent)
                return comparison == .orderedSame ? $0.offset < $1.offset : comparison == .orderedAscending
            }.map(\.element)
        case 2:
            return indexed.sorted {
                let a = (try? $0.element.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let b = (try? $1.element.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return a == b ? $0.offset < $1.offset : a < b
            }.map(\.element)
        case 3:
            return indexed.sorted {
                let a = (try? $0.element.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                let b = (try? $1.element.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                return a == b ? $0.offset < $1.offset : a < b
            }.map(\.element)
        default:
            return selection
        }
    }
    private func updatePreview() {
        guard !isRunning else { return }
        validationTask?.cancel()
        let generation = UUID()
        validationGeneration = generation
        let (rules, ruleIssues) = selectedRules()
        let settingsWarning: String
        if ruleIssues.isEmpty {
            do {
                try lastSettingsStore.save(rules)
                settingsWarning = ""
            } catch {
                settingsWarning = " Could not remember these settings: \(error.localizedDescription)"
            }
        } else {
            settingsWarning = ""
        }
        var plan = BatchRenamePlanner.makePlan(selection: orderedSelection(), rules: rules)
        if let editedNames { plan = BatchRenameEditedNames.applying(editedNames, to: plan) }
        currentPlan = plan
        executionResults = []
        validationIssues = ruleIssues + plan.issues
        rows = plan.pairs.map { PreviewRow(pair: $0, resultText: "Checking…") }
        table.reloadData()
        applyButton.isEnabled = false

        guard validationIssues.isEmpty else {
            refreshRows()
            status.stringValue = validationIssues.map(\.message).joined(separator: "  ") + settingsWarning
            return
        }
        status.stringValue = "Checking target names and filesystem collisions…" + settingsWarning
        let executor = self.executor
        validationTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 100_000_000) }
            catch { return }
            let issues = await Task.detached(priority: .utility) { executor.validate(plan) }.value
            guard let self, !Task.isCancelled, self.validationGeneration == generation else { return }
            self.validationIssues = issues
            self.refreshRows()
            self.applyButton.isEnabled = issues.isEmpty && !self.isRunning
            self.status.stringValue = (issues.isEmpty
                ? "\(plan.pairs.count) preview item(s) ready. No changes made. Apply stages siblings; rollback is best-effort and not atomic."
                : issues.map(\.message).joined(separator: "  ")) + settingsWarning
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

    private func persistUndoLog(from report: BatchRenameReport) -> String? {
        let pairs = currentPlan?.pairs ?? []
        var entries: [RenameUndoEntry] = []
        for (index, pair) in pairs.enumerated() where report.items.indices.contains(index) && report.items[index].outcome == .completed && pair.oldName != pair.newName {
            var info = stat()
            let result = pair.destination.withUnsafeFileSystemRepresentation { path in path.map { lstat($0, &info) } ?? -1 }
            guard result == 0 else { continue }
            let modificationTime = TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000
            entries.append(RenameUndoEntry(device: UInt64(info.st_dev), inode: UInt64(info.st_ino), modificationTime: modificationTime, oldName: pair.oldName, newName: pair.newName, directory: pair.source.deletingLastPathComponent()))
        }
        guard !entries.isEmpty else { return nil }
        do {
            try undoStore.save(RenameUndoLog(entries: entries))
            return nil
        } catch {
            return " Undo log could not be saved: \(error.localizedDescription)"
        }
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
        let undoStatus = persistUndoLog(from: report) ?? ""
        status.stringValue = (report.validationIssues.isEmpty ? summary : summary + "  " + report.validationIssues.map(\.message).joined(separator: "  ")) + undoStatus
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
        [findField, replaceField, regexToggle, caseSensitiveToggle, firstOnlyToggle, includeExtensionToggle, prefixField, suffixField, nameMaskField, extensionMaskField, basenameChoice, extensionChoice, counterToggle, counterStartField, counterStepField, counterWidthField, counterResetToggle, previewOrderChoice, editNamesButton, presetChoice, presetNameField, savePresetButton, deletePresetButton].forEach { $0.isEnabled = enabled }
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
