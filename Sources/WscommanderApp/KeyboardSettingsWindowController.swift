import AppKit
import WscommanderCore

@MainActor
final class KeyboardSettingsWindowController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let settings: SettingsCoordinator
    private let registry: CommandRegistry
    private let presetChoice = NSPopUpButton()
    private let filterField = NSSearchField()
    private let automaticFunctionKeysCheckbox = NSButton(checkboxWithTitle: String(localized: "Use F1–F12 as standard function keys while active", comment: "Keyboard setting to temporarily enable standard F1-F12 function keys while WS Commander is focused."), target: nil, action: nil)
    private let table = NSTableView()
    private let status = NSTextField(wrappingLabelWithString: String(localized: "Changes are saved immediately.", comment: "Keyboard settings saved status."))
    private var commands: [CommandDefinition] = []

    init(settings: SettingsCoordinator, registry: CommandRegistry) {
        self.settings = settings
        self.registry = registry
        super.init(nibName: nil, bundle: nil)
        buildInterface()
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func viewDidAppear() {
        super.viewDidAppear()
        refresh()
    }

    private func buildInterface() {
        presetChoice.addItems(withTitles: [
            String(localized: "Total Commander", comment: "Keyboard shortcut preset name."),
            String(localized: "macOS Standard", comment: "Keyboard shortcut preset name.")
        ])
        presetChoice.target = self
        presetChoice.action = #selector(presetChanged(_:))
        presetChoice.setAccessibilityLabel(String(localized: "Keyboard preset", comment: "Accessibility label for keyboard shortcut preset selector."))
        presetChoice.setAccessibilityIdentifier("keyboard-preset-choice")
        filterField.placeholderString = String(localized: "Filter commands", comment: "Placeholder for filtering keyboard commands.")
        filterField.target = self
        filterField.action = #selector(filterChanged(_:))
        filterField.setAccessibilityIdentifier("keyboard-command-filter")
        filterField.setAccessibilityLabel(String(localized: "Filter commands", comment: "Accessibility label for filtering keyboard commands."))

        let commandColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("command"))
        commandColumn.title = String(localized: "Command", comment: "Keyboard settings command column heading.")
        commandColumn.width = 280
        let bindingColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("binding"))
        bindingColumn.title = String(localized: "Shortcut", comment: "Keyboard settings shortcut column heading.")
        bindingColumn.width = 320
        let categoryColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("category"))
        categoryColumn.title = String(localized: "Category", comment: "Keyboard settings category column heading.")
        categoryColumn.width = 120
        table.addTableColumn(commandColumn)
        table.addTableColumn(bindingColumn)
        table.addTableColumn(categoryColumn)
        table.headerView = NSTableHeaderView()
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 34
        table.setAccessibilityIdentifier("keyboard-command-bindings")
        table.setAccessibilityLabel(String(localized: "Keyboard shortcuts", comment: "Accessibility label for the keyboard shortcuts table."))

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        status.maximumNumberOfLines = 3
        status.setAccessibilityIdentifier("keyboard-settings-status")

        let controls = NSStackView(views: [presetChoice, filterField])
        controls.orientation = .horizontal
        controls.spacing = 12
        controls.translatesAutoresizingMaskIntoConstraints = false
        automaticFunctionKeysCheckbox.target = self
        automaticFunctionKeysCheckbox.action = #selector(automaticFunctionKeysChanged(_:))
        automaticFunctionKeysCheckbox.setAccessibilityIdentifier("keyboard-automatic-function-keys")
        automaticFunctionKeysCheckbox.setAccessibilityLabel(String(localized: "Use F1–F12 as standard function keys while active", comment: "Keyboard setting to temporarily enable standard F1-F12 function keys while WS Commander is focused."))
        automaticFunctionKeysCheckbox.setAccessibilityHelp(String(localized: "Temporarily switches the top row to standard F1–F12 keys when WS Commander is active, and restores your macOS setting when switching away. Has no effect if standard function keys are already enabled in macOS.", comment: "Help text explaining automatic per-app standard function keys."))
        automaticFunctionKeysCheckbox.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        status.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        root.addSubview(controls)
        root.addSubview(automaticFunctionKeysCheckbox)
        root.addSubview(scroll)
        root.addSubview(status)
        NSLayoutConstraint.activate([
            controls.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            controls.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            controls.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            presetChoice.widthAnchor.constraint(equalToConstant: 180),
            automaticFunctionKeysCheckbox.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            automaticFunctionKeysCheckbox.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -14),
            automaticFunctionKeysCheckbox.topAnchor.constraint(equalTo: controls.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            scroll.topAnchor.constraint(equalTo: automaticFunctionKeysCheckbox.bottomAnchor, constant: 10),
            status.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            status.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            status.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 8),
            status.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12)
        ])
        view = root
        presetChoice.nextKeyView = filterField
        filterField.nextKeyView = automaticFunctionKeysCheckbox
        automaticFunctionKeysCheckbox.nextKeyView = table
        table.nextKeyView = presetChoice
    }

    private var filteredCommands: [CommandDefinition] {
        let query = filterField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return commands }
        return commands.filter {
            String(localized: String.LocalizationValue($0.titleKey)).localizedCaseInsensitiveContains(query)
                || $0.category.rawValue.localizedCaseInsensitiveContains(query)
                || $0.id.rawValue.localizedCaseInsensitiveContains(query)
        }
    }

    func refresh() {
        presetChoice.selectItem(at: settings.settings.keyboard.preset == .totalCommander ? 0 : 1)
        automaticFunctionKeysCheckbox.state = settings.settings.keyboard.automaticStandardFunctionKeys ? .on : .off
        commands = registry.commands.filter { !$0.surfaces.isEmpty && !$0.isMenuGroup && !$0.isDynamicMenuEntry }
        table.reloadData()
        updateStatus()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { filteredCommands.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard filteredCommands.indices.contains(row), let column = tableColumn else { return nil }
        let definition = filteredCommands[row]
        switch column.identifier.rawValue {
        case "command":
            return textCell(identifier: "keyboard-command-cell",
                            text: String(localized: String.LocalizationValue(definition.titleKey), comment: "Built-in command title shown in keyboard settings."))
        case "category":
            return textCell(identifier: "keyboard-category-cell", text: localizedCategoryTitle(definition.category))
        case "binding":
            let cell = NSTableCellView()
            cell.identifier = NSUserInterfaceItemIdentifier("keyboard-binding-cell")
            let stack = NSStackView()
            stack.orientation = .horizontal
            stack.spacing = 6
            stack.translatesAutoresizingMaskIntoConstraints = false
            let recorder = KeyBindingRecorderField()
            recorder.isEditable = false
            recorder.isSelectable = false
            recorder.setAccessibilityLabel(String(localized: "Shortcut for \(String(localized: String.LocalizationValue(definition.titleKey)))", comment: "Accessibility label for recording the shortcut for a command."))
            recorder.onCapture = { [weak self] binding in self?.setBinding(binding, for: definition.id) }
            recorder.scope = captureScope(for: definition)
            recorder.stringValue = bindingText(for: definition)
            recorder.setAccessibilityIdentifier("keyboard-binding-\(definition.id.rawValue)")
            let clear = NSButton(title: String(localized: "Clear", comment: "Clear a command's custom keyboard shortcut."), target: self, action: #selector(clearBinding(_:)))
            clear.identifier = NSUserInterfaceItemIdentifier(definition.id.rawValue)
            clear.setAccessibilityLabel(String(localized: "Clear shortcut for \(definition.id.rawValue)", comment: "Accessibility label for clearing a command's keyboard shortcut."))
            let reset = NSButton(title: String(localized: "Reset", comment: "Reset a command's keyboard shortcut to the selected preset."), target: self, action: #selector(resetBinding(_:)))
            reset.identifier = NSUserInterfaceItemIdentifier(definition.id.rawValue)
            reset.setAccessibilityLabel(String(localized: "Reset shortcut for \(definition.id.rawValue)", comment: "Accessibility label for resetting a command's keyboard shortcut."))
            stack.addArrangedSubview(recorder)
            stack.addArrangedSubview(clear)
            stack.addArrangedSubview(reset)
            cell.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                stack.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
                stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                recorder.widthAnchor.constraint(greaterThanOrEqualToConstant: 132)
            ])
            return cell
        default:
            return nil
        }
    }

    private func localizedCategoryTitle(_ category: CommandCategory) -> String {
        switch category {
        case .file: String(localized: "Files", comment: "Keyboard command category.")
        case .edit: String(localized: "Edit", comment: "Keyboard command category.")
        case .navigation: String(localized: "Navigation", comment: "Keyboard command category.")
        case .pane: String(localized: "Panes", comment: "Keyboard command category.")
        case .view: String(localized: "View", comment: "Keyboard command category.")
        case .mark: String(localized: "Mark", comment: "Keyboard command category.")
        case .search: String(localized: "Search", comment: "Keyboard command category.")
        case .remote: String(localized: "Remote", comment: "Keyboard command category.")
        case .operations: String(localized: "Operations", comment: "Keyboard command category.")
        case .utilities: String(localized: "Utilities", comment: "Keyboard command category.")
        case .settings: String(localized: "Settings", comment: "Keyboard command category.")
        case .window: String(localized: "Window", comment: "Keyboard command category.")
        case .lister: String(localized: "Lister", comment: "Keyboard command category.")
        }
    }

    private func textCell(identifier: String, text: String) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = NSUserInterfaceItemIdentifier(identifier)
        cell.setAccessibilityLabel(text)
        let label = NSTextField(labelWithString: text)
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        cell.textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    private func captureScope(for definition: CommandDefinition) -> BindingScope {
        settings.settings.keyboard.bindings[definition.id]?.first?.scope
            ?? definition.bindings(for: settings.settings.keyboard.preset).first?.scope
            ?? .pane
    }

    private func effectiveBindings(for definition: CommandDefinition) -> [KeyBinding] {
        settings.settings.keyboard.bindings[definition.id]
            ?? definition.bindings(for: settings.settings.keyboard.preset)
    }

    private func bindingText(for definition: CommandDefinition) -> String {
        let bindings = effectiveBindings(for: definition)
        return bindings.isEmpty ? String(localized: "Unassigned — click to record", comment: "Keyboard settings shortcut placeholder.") : bindings.map(bindingTitle).joined(separator: ", ")
    }

    private func bindingTitle(_ binding: KeyBinding) -> String {
        var title = ""
        if binding.modifiers.contains(.control) { title += "⌃" }
        if binding.modifiers.contains(.option) { title += "⌥" }
        if binding.modifiers.contains(.shift) { title += "⇧" }
        if binding.modifiers.contains(.command) { title += "⌘" }
        if binding.modifiers.contains(.function) { title += "fn " }
        switch binding.key {
        case .character(let value): title += value.uppercased()
        case .function(let number): title += "F\(number)"
        case .keypadDigit(let number): title += String(localized: "Keypad \(number)", comment: "Key name in a keyboard shortcut.")
        case .keypadPlus: title += String(localized: "Keypad +", comment: "Key name in a keyboard shortcut.")
        case .keypadMinus: title += String(localized: "Keypad −", comment: "Key name in a keyboard shortcut.")
        case .keypadMultiply: title += String(localized: "Keypad ×", comment: "Key name in a keyboard shortcut.")
        case .insert: title += String(localized: "Insert", comment: "Key name in a keyboard shortcut.")
        case .help: title += String(localized: "Help", comment: "Key name in a keyboard shortcut.")
        case .returnKey: title += String(localized: "Return", comment: "Key name in a keyboard shortcut.")
        case .keypadEnter: title += String(localized: "Keypad Enter", comment: "Key name in a keyboard shortcut.")
        case .deleteBackward: title += String(localized: "Delete", comment: "Key name in a keyboard shortcut.")
        case .forwardDelete: title += String(localized: "Forward Delete", comment: "Key name in a keyboard shortcut.")
        case .space: title += String(localized: "Space", comment: "Key name in a keyboard shortcut.")
        case .tab: title += String(localized: "Tab", comment: "Key name in a keyboard shortcut.")
        case .escape: title += String(localized: "Escape", comment: "Key name in a keyboard shortcut.")
        case .arrow(.left): title += "←"
        case .arrow(.right): title += "→"
        case .arrow(.up): title += "↑"
        case .arrow(.down): title += "↓"
        case .pageUp: title += String(localized: "Page Up", comment: "Key name in a keyboard shortcut.")
        case .pageDown: title += String(localized: "Page Down", comment: "Key name in a keyboard shortcut.")
        }
        return title
    }

    private func setBinding(_ binding: KeyBinding, for id: CommandID) {
        var values = settings.settings.keyboard.bindings
        values[id] = [binding]
        do {
            _ = try settings.update(.setBindings(values))
            table.reloadData()
            updateStatus()
        } catch { present(error) }
    }

    @objc private func presetChanged(_ sender: Any?) {
        let preset: KeyBindingPreset = presetChoice.indexOfSelectedItem == 0 ? .totalCommander : .macOSStandard
        do {
            _ = try settings.update(.setKeyboardPreset(preset))
            refresh()
        } catch { present(error); refresh() }
    }

    @objc private func automaticFunctionKeysChanged(_ sender: Any?) {
        do {
            _ = try settings.update(.setAutomaticStandardFunctionKeys(automaticFunctionKeysCheckbox.state == .on))
            updateStatus()
        } catch {
            present(error)
            refresh()
        }
    }

    @objc private func filterChanged(_ sender: Any?) { table.reloadData() }

    @objc private func clearBinding(_ sender: NSButton) {
        guard let rawID = sender.identifier?.rawValue else { return }
        var values = settings.settings.keyboard.bindings
        values[CommandID(rawID)] = []
        do {
            _ = try settings.update(.setBindings(values))
            table.reloadData()
            updateStatus()
        } catch { present(error) }
    }

    @objc private func resetBinding(_ sender: NSButton) {
        guard let rawID = sender.identifier?.rawValue else { return }
        var values = settings.settings.keyboard.bindings
        values.removeValue(forKey: CommandID(rawID))
        do {
            _ = try settings.update(.setBindings(values))
            table.reloadData()
            updateStatus()
        } catch { present(error) }
    }

    private func updateStatus() {
        var effective: [CommandID: [KeyBinding]] = [:]
        for command in registry.commands where !command.isMenuGroup && !command.isDynamicMenuEntry {
            effective[command.id] = effectiveBindings(for: command)
        }
        let conflicts = KeyBindingAnalyzer.conflicts(in: effective)
        status.stringValue = conflicts.isEmpty
            ? String(localized: "Changes are saved immediately.", comment: "Keyboard settings saved status.")
            : String(localized: "\(conflicts.count) shortcut conflict(s) detected. Conflicts are resolved by registry order; choose distinct shortcuts.", comment: "Keyboard settings status describing the number of conflicting shortcuts.")
    }

    private func present(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Keyboard settings could not be saved", comment: "Alert title when shortcut settings cannot be persisted.")
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: String(localized: "OK", comment: "Dismiss an alert."))
        guard let window = view.window else { return }
        alert.beginSheetModal(for: window)
    }
}

@MainActor
private final class KeyBindingRecorderField: NSTextField {
    var scope: BindingScope = .pane
    var onCapture: ((KeyBinding) -> Void)?
    private var isRecording = false
    private var eventMonitor: Any?

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
        isRecording = true
        stringValue = String(localized: "Press shortcut…", comment: "Keyboard shortcut recorder prompt.")
        window?.makeFirstResponder(self)
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isRecording, event.window === self.window else { return event }
            self.capture(event)
            return nil
        }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else { super.keyDown(with: event); return }
        capture(event)
    }

    private func capture(_ event: NSEvent) {
        guard let binding = AppKitKeyBindingAdapter.binding(for: event, scope: scope) else {
            NSSound.beep()
            return
        }
        isRecording = false
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
        onCapture?(binding)
    }

    deinit {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
    }
}
