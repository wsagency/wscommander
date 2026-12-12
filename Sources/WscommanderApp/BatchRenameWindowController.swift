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

    private var selection: [URL] {
        didSet { showsParentFolders = Self.hasMultipleParents(selection) }
    }
    private var showsParentFolders: Bool
    private static func hasMultipleParents(_ urls: [URL]) -> Bool {
        guard let parent = urls.first?.deletingLastPathComponent() else { return false }
        return urls.contains { $0.deletingLastPathComponent() != parent }
    }
    private let findField = NSTextField()
    private let replaceField = NSTextField()
    private let regexToggle = NSButton(checkboxWithTitle: String(localized: "Regex", comment: "Use regular expressions to match filename text."), target: nil, action: nil)
    private let caseSensitiveToggle = NSButton(checkboxWithTitle: String(localized: "Case-sensitive", comment: "Match filename text including letter case."), target: nil, action: nil)
    private let firstOnlyToggle = NSButton(checkboxWithTitle: String(localized: "First match only", comment: "Replace only the first match in each filename."), target: nil, action: nil)
    private let includeExtensionToggle = NSButton(checkboxWithTitle: String(localized: "Include extension", comment: "Include the file extension when matching names."), target: nil, action: nil)
    private let prefixField = NSTextField()
    private let nameMaskField = NSTextField()
    private let extensionMaskField = NSTextField()
    private let suffixField = NSTextField()
    private let basenameChoice = NSPopUpButton()
    private let extensionChoice = NSPopUpButton()
    private let counterToggle = NSButton(checkboxWithTitle: String(localized: "Append counter", comment: "Append a numeric counter to each new filename."), target: nil, action: nil)
    private let counterStartField = NSTextField(string: "1")
    private let counterStepField = NSTextField(string: "1")
    private let counterWidthField = NSTextField(string: "3")
    private let counterResetToggle = NSButton(checkboxWithTitle: String(localized: "Reset for each folder", comment: "Restart the rename counter for each folder."), target: nil, action: nil)
    private let previewOrderChoice = NSPopUpButton()
    private let editNamesButton = NSButton(title: String(localized: "Edit new names…", comment: "Edit the resulting filenames before applying the rename."), target: nil, action: nil)
    private let presetChoice = NSPopUpButton()
    private let presetNameField = NSTextField()
    private let savePresetButton = NSButton(title: String(localized: "Save Preset…", comment: "Save current batch rename settings as a preset."), target: nil, action: nil)
    private let deletePresetButton = NSButton(title: String(localized: "Delete Preset", comment: "Delete the selected batch rename preset."), target: nil, action: nil)
    private let presetStore: BatchRenamePresetStore
    private let lastSettingsStore: BatchRenameSettingsStore
    private var presets: [BatchRenamePreset] = []
    private let table = NSTableView()
    private let status = NSTextField(wrappingLabelWithString: String(localized: "Preview the selected names before applying any changes.", comment: "Initial multi-rename status."))
    private let progress = NSProgressIndicator()
    private let applyButton = NSButton(title: String(localized: "Apply", comment: "Apply the planned batch rename operations."), target: nil, action: nil)
    private let cancelButton = NSButton(title: String(localized: "Cancel", comment: "Cancel batch rename."), target: nil, action: nil)
    private let helpButton = NSButton()
    private var executor: BatchRenameExecutor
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
    var onDidApply: ((BatchRenameReport) -> Void)?
    var onOpenHelp: ((HelpSectionLink) -> Void)?

    init(selection: [URL], searchSources: SearchSourcePins = [:], undoDirectoryURL: URL? = nil, presetFileURL: URL? = nil, lastSettingsFileURL: URL? = nil) {
        self.executor = BatchRenameExecutor(searchSources: searchSources)
        self.selection = selection
        self.showsParentFolders = Self.hasMultipleParents(selection)
        let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let base = applicationSupport.appendingPathComponent("Wscommander", isDirectory: true)
        self.undoStore = RenameUndoStore(directoryURL: undoDirectoryURL ?? base.appendingPathComponent("rename-undo", isDirectory: true))
        self.presetStore = BatchRenamePresetStore(fileURL: presetFileURL ?? base.appendingPathComponent("rename-presets.json"))
        self.lastSettingsStore = BatchRenameSettingsStore(fileURL: lastSettingsFileURL ?? base.appendingPathComponent("rename-settings.json"))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 700), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = String(localized: "Batch Rename", comment: "Batch rename window title.")
        window.minSize = NSSize(width: 1000, height: 600)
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
            status.stringValue = String(localized: "Could not load saved rename settings: \(error.localizedDescription)", comment: "Error status when saved batch rename settings cannot be loaded.")
        }
    }

    private func reloadPresets() {
        do {
            presets = try presetStore.load()
            presetChoice.removeAllItems()
            presetChoice.addItems(withTitles: presets.map(\.name))
            if presets.isEmpty { presetChoice.addItem(withTitle: String(localized: "No presets", comment: "Placeholder option when no rename presets have been saved.")) }
            deletePresetButton.isEnabled = !presets.isEmpty
        } catch {
            status.stringValue = String(localized: "Could not load rename presets: \(error.localizedDescription)", comment: "Error status when saved rename presets cannot be loaded.")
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
        guard !name.isEmpty else { status.stringValue = String(localized: "Preset name cannot be empty.", comment: "Validation error for an empty rename preset name."); return }
        let (rules, issues) = selectedRules()
        guard issues.isEmpty else { status.stringValue = issues.map(\.message).joined(separator: "  "); return }
        do {
            try presetStore.save(BatchRenamePreset(name: name, rules: rules))
            reloadPresets()
            if let index = presets.firstIndex(where: { $0.name == name }) { presetChoice.selectItem(at: index) }
        } catch {
            status.stringValue = String(localized: "Could not save rename preset: \(error.localizedDescription)", comment: "Error status when a batch rename preset cannot be saved.")
        }
    }

    @objc private func deletePreset(_ sender: Any?) {
        guard presets.indices.contains(presetChoice.indexOfSelectedItem) else { return }
        let name = presets[presetChoice.indexOfSelectedItem].name
        do {
            try presetStore.delete(named: name)
            reloadPresets()
        } catch {
            status.stringValue = String(localized: "Could not delete rename preset: \(error.localizedDescription)", comment: "Error status when a batch rename preset cannot be deleted.")
        }
    }
    func updateSelection(_ selection: [URL], searchSources: SearchSourcePins = [:]) {
        guard !isRunning else { return }
        validationTask?.cancel()
        editedNames = nil
        self.executor = BatchRenameExecutor(searchSources: searchSources)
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
        case "old":
            cell.textField?.stringValue = showsParentFolders ? preview.pair.source.path : preview.pair.oldName
            cell.toolTip = preview.pair.source.path
        case "new": cell.textField?.stringValue = preview.pair.newName
        default: cell.textField?.stringValue = preview.resultText
        }
        let highlighted = validationIssues.contains { $0.pairIndices.isEmpty || $0.pairIndices.contains(row) }
        cell.textField?.textColor = highlighted ? .systemRed : .labelColor
        let columnTitle = tableColumn?.title ?? String(localized: "Rename result", comment: "Fallback rename preview column title.")
        cell.setAccessibilityLabel(String(localized: "\(columnTitle): \(cell.textField?.stringValue ?? "")", comment: "Rename preview cell label combining column and value."))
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
        findField.placeholderString = String(localized: "Search terms, multiple pairs separated by |", comment: "Placeholder for filename text to search; alternatives can be separated by vertical bars.")
        replaceField.placeholderString = String(localized: "Replacement terms, multiple pairs separated by |", comment: "Placeholder for replacement text; alternatives can be separated by vertical bars.")
        findField.setAccessibilityIdentifier("batch-rename-find")
        replaceField.setAccessibilityIdentifier("batch-rename-replace")
        prefixField.setAccessibilityIdentifier("batch-rename-prefix")
        prefixField.placeholderString = String(localized: "Prefix", comment: "Placeholder for text to prepend to each filename.")
        suffixField.placeholderString = String(localized: "Suffix", comment: "Placeholder for text to append to each filename.")
        suffixField.setAccessibilityIdentifier("batch-rename-suffix")
        nameMaskField.placeholderString = String(localized: "Name mask ([N]_[C])", comment: "Filename mask placeholder; [N] and [C] are mask syntax tokens.")
        extensionMaskField.placeholderString = String(localized: "Extension mask ([E])", comment: "Extension mask placeholder; [E] is a mask syntax token.")
        nameMaskField.setAccessibilityIdentifier("batch-rename-name-mask")
        extensionMaskField.setAccessibilityIdentifier("batch-rename-extension-mask")
        counterStartField.setAccessibilityIdentifier("batch-rename-counter-start")
        counterStepField.placeholderString = String(localized: "Step", comment: "Placeholder for the counter increment.")
        counterWidthField.placeholderString = String(localized: "Width", comment: "Placeholder for the counter's zero-padding width.")
        counterWidthField.setAccessibilityIdentifier("batch-rename-counter-width")

        for choice in [basenameChoice, extensionChoice] {
            choice.addItems(withTitles: [
                String(localized: "Keep", comment: "Filename transform that leaves text unchanged."),
                String(localized: "Uppercase", comment: "Filename transform to uppercase text."),
                String(localized: "Lowercase", comment: "Filename transform to lowercase text."),
                String(localized: "First letter uppercase", comment: "Filename transform to uppercase the first letter."),
                String(localized: "First of each word", comment: "Filename transform to uppercase the first letter of each word.")
            ])
            choice.target = self
            choice.action = #selector(ruleChanged(_:))
        }
        basenameChoice.setAccessibilityIdentifier("batch-rename-basename-transform")
        extensionChoice.setAccessibilityIdentifier("batch-rename-extension-transform")
        counterToggle.target = self
        counterToggle.action = #selector(ruleChanged(_:))
        counterResetToggle.target = self
        counterResetToggle.action = #selector(ruleChanged(_:))
        previewOrderChoice.addItems(withTitles: [
            String(localized: "Pane order", comment: "Batch rename preview sorting order."),
            String(localized: "Name", comment: "Batch rename preview sorting order."),
            String(localized: "Date", comment: "Batch rename preview sorting order."),
            String(localized: "Size", comment: "Batch rename preview sorting order.")
        ])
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
        presetNameField.placeholderString = String(localized: "Preset name", comment: "Placeholder for the new rename preset name.")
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

        addColumn(String(localized: "Original name", comment: "Original filename column heading in the rename preview."), identifier: "old", width: 260)
        addColumn(String(localized: "New name", comment: "Proposed filename column heading in the rename preview."), identifier: "new", width: 300)
        addColumn(String(localized: "Validation / result", comment: "Validation and operation result column heading in the rename preview."), identifier: "result", width: 300)
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityIdentifier("batch-rename-preview-table")
        table.setAccessibilityLabel(String(localized: "Rename preview", comment: "Accessibility label for the batch rename preview table."))

        let findGroup = fieldGroup(String(localized: "Find", comment: "Find-text control label in batch rename."), findField)
        let replaceGroup = fieldGroup(String(localized: "Replace", comment: "Replacement-text control label in batch rename."), replaceField)
        let findRow = NSStackView(views: [findGroup, replaceGroup])
        let replaceOptionsRow = NSStackView(views: [regexToggle, caseSensitiveToggle, firstOnlyToggle, includeExtensionToggle])
        let nameMaskGroup = fieldGroup(String(localized: "Name mask", comment: "Filename mask control label."), nameMaskField)
        let extensionMaskGroup = fieldGroup(String(localized: "Extension mask", comment: "Extension mask control label."), extensionMaskField)
        let maskRow = NSStackView(views: [nameMaskGroup, extensionMaskGroup])
        let prefixGroup = fieldGroup(String(localized: "Prefix", comment: "Prefix control label."), prefixField)
        let suffixGroup = fieldGroup(String(localized: "Suffix", comment: "Suffix control label."), suffixField)
        let affixRow = NSStackView(views: [prefixGroup, suffixGroup])
        let pairedGroups = [(findGroup, replaceGroup), (nameMaskGroup, extensionMaskGroup), (prefixGroup, suffixGroup)]
        let pairedLabels = pairedGroups.flatMap { pair in
            [pair.0.arrangedSubviews.first, pair.1.arrangedSubviews.first].compactMap { $0 as? NSTextField }
        }
        let pairedLabelWidth = pairedLabels.map(\.fittingSize.width).max() ?? 0
        let pairedLabelWidthConstraints = pairedLabels.map {
            $0.widthAnchor.constraint(equalToConstant: pairedLabelWidth)
        }
        let transformRow = NSStackView(views: [fieldGroup(String(localized: "Basename", comment: "Filename basename transform control label."), basenameChoice), fieldGroup(String(localized: "Extension", comment: "File extension transform control label."), extensionChoice)])
        let presetRow = NSStackView(views: [fieldGroup(String(localized: "Preset", comment: "Saved rename preset selector label."), presetChoice), fieldGroup(String(localized: "Preset name", comment: "Rename preset name label."), presetNameField), savePresetButton, deletePresetButton])
        let counterRow = NSStackView(views: [counterToggle, fieldGroup(String(localized: "Start", comment: "Counter start value label."), counterStartField), fieldGroup(String(localized: "Step", comment: "Counter increment label."), counterStepField), fieldGroup(String(localized: "Zero-pad width", comment: "Counter zero-padding width label."), counterWidthField), counterResetToggle])
        let previewRow = NSStackView(views: [fieldGroup(String(localized: "Preview order", comment: "Rename preview ordering label."), previewOrderChoice), editNamesButton])
        for row in [presetRow, findRow, replaceOptionsRow, maskRow, affixRow, transformRow, counterRow, previewRow] {
            row.orientation = .horizontal
            row.distribution = .fill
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
        status.setAccessibilityLabel(String(localized: "Rename status", comment: "Accessibility label for batch rename status and preview results."))
        status.maximumNumberOfLines = 2
        applyButton.target = self
        applyButton.action = #selector(applyRename(_:))
        applyButton.setAccessibilityIdentifier("batch-rename-apply")
        applyButton.isEnabled = false
        cancelButton.target = self
        cancelButton.action = #selector(cancelRename(_:))
        cancelButton.isEnabled = false
        helpButton.bezelStyle = .helpButton
        helpButton.title = ""
        helpButton.target = self
        helpButton.action = #selector(openHelp(_:))
        helpButton.setAccessibilityIdentifier("batch-rename-help-button")
        helpButton.setAccessibilityLabel(String(localized: "Batch Rename help", comment: "Accessibility label for Batch Rename contextual help button."))
        helpButton.toolTip = String(localized: "Open Help for Batch Rename", comment: "Tooltip for Batch Rename contextual help button.")

        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let statusRow = NSStackView(views: [progress, status])
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = 10
        let buttonSpacer = NSView()
        buttonSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttonRow = NSStackView(views: [helpButton, buttonSpacer, cancelButton, applyButton])
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.spacing = 10
        let stack = NSStackView(views: [presetRow, findRow, replaceOptionsRow, maskRow, affixRow, transformRow, counterRow, previewRow, scroll, statusRow, buttonRow])
        stack.orientation = .vertical
        stack.spacing = 9
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        window?.contentView?.addSubview(stack)
        window?.initialFirstResponder = findField
        window?.defaultButtonCell = applyButton.cell as? NSButtonCell
        cancelButton.keyEquivalent = "\u{1b}"
        findField.nextKeyView = replaceField
        replaceField.nextKeyView = regexToggle
        regexToggle.nextKeyView = caseSensitiveToggle
        caseSensitiveToggle.nextKeyView = firstOnlyToggle
        firstOnlyToggle.nextKeyView = includeExtensionToggle
        includeExtensionToggle.nextKeyView = nameMaskField
        nameMaskField.nextKeyView = extensionMaskField
        extensionMaskField.nextKeyView = prefixField
        prefixField.nextKeyView = suffixField
        suffixField.nextKeyView = basenameChoice
        basenameChoice.nextKeyView = extensionChoice
        extensionChoice.nextKeyView = presetChoice
        presetChoice.nextKeyView = presetNameField
        presetNameField.nextKeyView = savePresetButton
        savePresetButton.nextKeyView = deletePresetButton
        deletePresetButton.nextKeyView = counterToggle
        counterToggle.nextKeyView = counterStartField
        counterStartField.nextKeyView = counterStepField
        counterStepField.nextKeyView = counterWidthField
        counterWidthField.nextKeyView = counterResetToggle
        counterResetToggle.nextKeyView = previewOrderChoice
        previewOrderChoice.nextKeyView = editNamesButton
        editNamesButton.nextKeyView = table
        table.nextKeyView = helpButton
        helpButton.nextKeyView = cancelButton
        cancelButton.nextKeyView = applyButton
        applyButton.nextKeyView = findField
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: window!.contentView!.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: window!.contentView!.trailingAnchor),
            stack.topAnchor.constraint(equalTo: window!.contentView!.topAnchor),
            stack.bottomAnchor.constraint(equalTo: window!.contentView!.bottomAnchor),
            findGroup.widthAnchor.constraint(equalTo: replaceGroup.widthAnchor),
            nameMaskGroup.widthAnchor.constraint(equalTo: extensionMaskGroup.widthAnchor),
            prefixGroup.widthAnchor.constraint(equalTo: suffixGroup.widthAnchor),
            findField.widthAnchor.constraint(equalTo: replaceField.widthAnchor),
            nameMaskField.widthAnchor.constraint(equalTo: extensionMaskField.widthAnchor),
            prefixField.widthAnchor.constraint(equalTo: suffixField.widthAnchor),
            findRow.heightAnchor.constraint(equalToConstant: 36),
            presetRow.heightAnchor.constraint(equalToConstant: 36),
            replaceOptionsRow.heightAnchor.constraint(equalToConstant: 30),
            affixRow.heightAnchor.constraint(equalToConstant: 36),
            transformRow.heightAnchor.constraint(equalToConstant: 36),
            counterRow.heightAnchor.constraint(equalToConstant: 36),
            previewRow.heightAnchor.constraint(equalToConstant: 36),
            statusRow.heightAnchor.constraint(equalToConstant: 38),
            status.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
            buttonRow.heightAnchor.constraint(equalToConstant: 38),
            progress.widthAnchor.constraint(equalToConstant: 100),
            cancelButton.widthAnchor.constraint(equalToConstant: 110),
            applyButton.widthAnchor.constraint(equalToConstant: 110),
            counterStartField.widthAnchor.constraint(equalToConstant: 64),
            counterStepField.widthAnchor.constraint(equalToConstant: 64),
            counterWidthField.widthAnchor.constraint(equalToConstant: 64),
            findField.widthAnchor.constraint(greaterThanOrEqualToConstant: 200),
            replaceField.widthAnchor.constraint(greaterThanOrEqualToConstant: 200),
            presetNameField.widthAnchor.constraint(greaterThanOrEqualToConstant: 180),
            nameMaskField.widthAnchor.constraint(greaterThanOrEqualToConstant: 200),
            extensionMaskField.widthAnchor.constraint(greaterThanOrEqualToConstant: 200),
            prefixField.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
            suffixField.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
            basenameChoice.widthAnchor.constraint(equalToConstant: 180),
            extensionChoice.widthAnchor.constraint(equalToConstant: 180),
            presetChoice.widthAnchor.constraint(equalToConstant: 180),
            savePresetButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 160),
            deletePresetButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 160),
            previewOrderChoice.widthAnchor.constraint(equalToConstant: 160),
            editNamesButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 160)
        ] + pairedLabelWidthConstraints)
    }

    private func fieldGroup(_ title: String, _ control: NSView) -> NSStackView {
        control.setAccessibilityLabel(title)
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11)
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        let group = NSStackView(views: [label, control])
        group.orientation = .horizontal
        group.spacing = 8
        group.alignment = .firstBaseline
        group.distribution = .fill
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
        alert.messageText = String(localized: "Edit new names", comment: "Alert title for manually editing the batch rename results.")
        alert.informativeText = String(localized: "Enter exactly one valid filename per line, in preview order.", comment: "Instructions for editing proposed names in order.")
        alert.accessoryView = scroll
        alert.addButton(withTitle: String(localized: "Use Names", comment: "Apply the manually edited filenames to the preview."))
        alert.addButton(withTitle: String(localized: "Cancel", comment: "Cancel editing batch rename results."))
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
                issues.append(BatchRenameIssue(kind: .invalidRules, pairIndices: Array(selection.indices), message: String(localized: "Counter start, step, and width must be whole numbers.", comment: "Validation error for invalid counter settings.")))
            }
        }
        let searchValues = findField.stringValue.components(separatedBy: "|")
        let replacementValues = replaceField.stringValue.components(separatedBy: "|")
        var replacementPairs: [BatchRenameReplacementPair] = []
        if !findField.stringValue.isEmpty || !replaceField.stringValue.isEmpty {
            guard searchValues.count == replacementValues.count, searchValues.allSatisfy({ !$0.isEmpty }) else {
                issues.append(BatchRenameIssue(kind: .invalidRules, pairIndices: Array(selection.indices), message: String(localized: "Search and replacement must contain the same number of non-empty | separated pairs.", comment: "Validation error when search and replacement pair counts differ.")))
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
                settingsWarning = String(localized: " Could not remember these settings: \(error.localizedDescription)", comment: "Notice that current batch rename settings could not be saved.")
            }
        } else {
            settingsWarning = ""
        }
        var plan = BatchRenamePlanner.makePlan(selection: orderedSelection(), rules: rules)
        if let editedNames { plan = BatchRenameEditedNames.applying(editedNames, to: plan) }
        currentPlan = plan
        executionResults = []
        validationIssues = ruleIssues + plan.issues
        rows = plan.pairs.map { PreviewRow(pair: $0, resultText: String(localized: "Checking…", comment: "Rename preview state while validating the target name.")) }
        table.reloadData()
        applyButton.isEnabled = false

        guard validationIssues.isEmpty else {
            refreshRows()
            status.stringValue = validationIssues.map(\.message).joined(separator: "  ") + settingsWarning
            return
        }
        status.stringValue = String(localized: "Checking target names and filesystem collisions…", comment: "Status while validating rename destinations.") + settingsWarning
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
                ? String.localizedStringWithFormat(String(localized: "%1$lld preview item(s) ready. No changes made. Apply stages siblings; rollback is best-effort and not atomic.", comment: "Batch rename preview status with item count and rollback limitations."), plan.pairs.count)
                : issues.map(\.message).joined(separator: "  ")) + settingsWarning
            NSAccessibility.post(element: self.status, notification: .announcementRequested, userInfo: [.announcement: self.status.stringValue, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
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
                result = messages.isEmpty ? String(localized: "Ready", comment: "Rename preview row status when the proposed name is valid.") : messages.joined(separator: "; ")
            }
            return PreviewRow(pair: pair, resultText: result)
        } ?? []
        table.reloadData()
    }

    private func outcomeText(_ outcome: FileOperationOutcome) -> String {
        switch outcome {
        case .completed: return String(localized: "Renamed", comment: "Batch rename result for a successfully renamed file.")
        case .skipped: return String(localized: "Skipped", comment: "Batch rename result for an item that was skipped.")
        case .cancelled: return String(localized: "Cancelled", comment: "Batch rename result for a cancelled item.")
        case .failed(let message): return String(localized: "Not applied: \(message)", comment: "Batch rename result for an item that failed.")
        case .partialOutput(let url, let message): return String(localized: "Partial at \(url?.lastPathComponent ?? "unknown"): \(message)", comment: "Batch rename result for partially completed output.")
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
        status.stringValue = String(localized: "Preparing batch rename…", comment: "Status while preparing the batch rename operation.")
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
        status.stringValue = String(localized: "Cancelling; restoring original names where possible…", comment: "Status while cancelling and attempting to restore original filenames.")
        cancelButton.isEnabled = false
    }

    @objc private func openHelp(_ sender: Any?) {
        onOpenHelp?(.batchRename)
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
            return String(localized: " Undo log could not be saved: \(error.localizedDescription)", comment: "Notice appended when the undo log cannot be saved.")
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
        let summary = String(localized: "Batch rename finished: \(completed) completed, \(failed) failed, \(partial) partial, \(cancelled) cancelled. Atomicity is not guaranteed; see each row for rollback results.", comment: "Batch rename completion summary with outcome counts and rollback warning.")
        let undoStatus = persistUndoLog(from: report) ?? ""
        status.stringValue = (report.validationIssues.isEmpty ? summary : summary + "  " + report.validationIssues.map(\.message).joined(separator: "  ")) + undoStatus
        NSAccessibility.post(element: status, notification: .announcementRequested, userInfo: [.announcement: status.stringValue, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        setRuleControlsEnabled(true)
        applyButton.isEnabled = false
        onDidApply?(report)
    }

    private func progressText(_ update: BatchRenameProgress) -> String {
        let phase: String
        switch update.phase {
        case .validating: phase = String(localized: "Validating", comment: "Batch rename progress phase.")
        case .staging: phase = String(localized: "Staging", comment: "Batch rename progress phase.")
        case .committing: phase = String(localized: "Renaming", comment: "Batch rename progress phase.")
        case .rollingBack: phase = String(localized: "Rolling back", comment: "Batch rename progress phase.")
        }
        return String(localized: "\(phase) · \(update.completedItems) of \(update.totalItems)", comment: "Batch rename progress status with completed and total item counts.")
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
