import AppKit
import WscommanderCore

@MainActor
final class KeyboardSettingsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private let settings: SettingsCoordinator
    private let registry: CommandRegistry
    private let presetChoice = NSPopUpButton()
    private let filterField = NSSearchField()
    private let table = NSTableView()
    private let status = NSTextField(wrappingLabelWithString: "Changes are saved immediately.")
    private var commands: [CommandDefinition] = []

    init(settings: SettingsCoordinator, registry: CommandRegistry) {
        self.settings = settings
        self.registry = registry
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Keyboard Settings"
        window.minSize = NSSize(width: 620, height: 420)
        super.init(window: window)
        buildInterface()
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func windowDidBecomeKey(_ notification: Notification) { refresh() }

    private func buildInterface() {
        presetChoice.addItems(withTitles: ["Total Commander", "macOS Standard"])
        presetChoice.target = self
        presetChoice.action = #selector(presetChanged(_:))
        presetChoice.setAccessibilityLabel("Keyboard preset")
        presetChoice.setAccessibilityIdentifier("keyboard-preset-choice")
        filterField.placeholderString = "Filter commands"
        filterField.target = self
        filterField.action = #selector(filterChanged(_:))
        filterField.setAccessibilityIdentifier("keyboard-command-filter")

        let commandColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("command"))
        commandColumn.title = "Command"
        commandColumn.width = 280
        let bindingColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("binding"))
        bindingColumn.title = "Shortcut"
        bindingColumn.width = 320
        let categoryColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("category"))
        categoryColumn.title = "Category"
        categoryColumn.width = 120
        table.addTableColumn(commandColumn)
        table.addTableColumn(bindingColumn)
        table.addTableColumn(categoryColumn)
        table.headerView = NSTableHeaderView()
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 34
        table.setAccessibilityIdentifier("keyboard-command-bindings")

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
        scroll.translatesAutoresizingMaskIntoConstraints = false
        status.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        root.addSubview(controls)
        root.addSubview(scroll)
        root.addSubview(status)
        NSLayoutConstraint.activate([
            controls.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            controls.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            controls.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            presetChoice.widthAnchor.constraint(equalToConstant: 180),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            scroll.topAnchor.constraint(equalTo: controls.bottomAnchor, constant: 12),
            status.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            status.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            status.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 8),
            status.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12)
        ])
        window?.contentView = root
        window?.delegate = self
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

    private func refresh() {
        presetChoice.selectItem(at: settings.settings.keyboard.preset == .totalCommander ? 0 : 1)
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
                            text: String(localized: String.LocalizationValue(definition.titleKey)))
        case "category":
            return textCell(identifier: "keyboard-category-cell", text: definition.category.rawValue.capitalized)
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
            recorder.setAccessibilityLabel("Shortcut for \(String(localized: String.LocalizationValue(definition.titleKey)))")
            recorder.onCapture = { [weak self] binding in self?.setBinding(binding, for: definition.id) }
            recorder.scope = captureScope(for: definition)
            recorder.stringValue = bindingText(for: definition)
            recorder.setAccessibilityIdentifier("keyboard-binding-\(definition.id.rawValue)")
            let clear = NSButton(title: "Clear", target: self, action: #selector(clearBinding(_:)))
            clear.identifier = NSUserInterfaceItemIdentifier(definition.id.rawValue)
            clear.setAccessibilityLabel("Clear shortcut for \(definition.id.rawValue)")
            let reset = NSButton(title: "Reset", target: self, action: #selector(resetBinding(_:)))
            reset.identifier = NSUserInterfaceItemIdentifier(definition.id.rawValue)
            reset.setAccessibilityLabel("Reset shortcut for \(definition.id.rawValue)")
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

    private func textCell(identifier: String, text: String) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = NSUserInterfaceItemIdentifier(identifier)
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
        return bindings.isEmpty ? "Unassigned — click to record" : bindings.map(bindingTitle).joined(separator: ", ")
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
        case .keypadDigit(let number): title += "Keypad \(number)"
        case .keypadPlus: title += "Keypad +"
        case .keypadMinus: title += "Keypad −"
        case .keypadMultiply: title += "Keypad ×"
        case .insert: title += "Insert"
        case .help: title += "Help"
        case .returnKey: title += "Return"
        case .keypadEnter: title += "Keypad Enter"
        case .deleteBackward: title += "Delete"
        case .forwardDelete: title += "Forward Delete"
        case .space: title += "Space"
        case .tab: title += "Tab"
        case .escape: title += "Escape"
        case .arrow(.left): title += "←"
        case .arrow(.right): title += "→"
        case .arrow(.up): title += "↑"
        case .arrow(.down): title += "↓"
        case .pageUp: title += "Page Up"
        case .pageDown: title += "Page Down"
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
            ? "Changes are saved immediately."
            : "\(conflicts.count) shortcut conflict(s) detected. Conflicts are resolved by registry order; choose distinct shortcuts."
    }

    private func present(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "Keyboard settings could not be saved"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window!)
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
        stringValue = "Press shortcut…"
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
