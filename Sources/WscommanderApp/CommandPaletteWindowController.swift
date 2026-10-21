import AppKit
import WscommanderCore

@MainActor
final class CommandPaletteWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSWindowDelegate {
    private let registry: CommandRegistry
    private let dispatcher: CommandDispatcher
    private let settings: SettingsCoordinator
    private let searchField = NSSearchField()
    private let table = CommandPaletteTableView()
    private let status = NSTextField(labelWithString: "Type to filter commands")
    private var commands: [CommandDefinition] = []

    init(registry: CommandRegistry, dispatcher: CommandDispatcher, settings: SettingsCoordinator) {
        self.registry = registry
        self.dispatcher = dispatcher
        self.settings = settings
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 460),
                              styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = "Command Palette"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        buildInterface()
        refreshCommands()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func showPalette() {
        searchField.stringValue = ""
        refreshCommands()
        showWindow(self)
        window?.makeKeyAndOrderFront(self)
        if !filteredCommands.isEmpty {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
        window?.makeFirstResponder(searchField)
        searchField.selectText(nil)
        status.stringValue = "Type to filter commands"
    }

    func closePalette() { window?.close() }

    func runSelectedCommand() {
        guard filteredCommands.indices.contains(table.selectedRow) else { NSSound.beep(); return }
        let id = filteredCommands[table.selectedRow].id
        guard dispatcher.invoke(id) else { NSSound.beep(); return }
        closePalette()
    }

    func windowDidBecomeKey(_ notification: Notification) { refreshCommands() }

    private func buildInterface() {
        searchField.placeholderString = "Search commands"
        searchField.target = self
        searchField.action = #selector(searchChanged(_:))
        searchField.delegate = self
        searchField.setAccessibilityLabel("Search commands")
        searchField.setAccessibilityIdentifier("command-palette-search")

        let title = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("command"))
        title.title = "Command"
        title.width = 480
        let shortcut = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("shortcut"))
        shortcut.title = "Shortcut"
        shortcut.width = 120
        table.addTableColumn(title)
        table.addTableColumn(shortcut)
        table.headerView = nil
        table.rowHeight = 28
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(runSelected(_:))
        table.routeCommand = { [weak dispatcher = self.dispatcher] event in
            dispatcher?.route(event, scope: .palette) ?? false
        }
        table.setAccessibilityIdentifier("command-palette-results")

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let stack = NSStackView(views: [searchField, scroll, status])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 12, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            searchField.heightAnchor.constraint(equalToConstant: 28)
        ])
        window?.contentView = root
        window?.delegate = self
    }

    private var filteredCommands: [CommandDefinition] {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        var recentOrder: [CommandID: Int] = [:]
        for (index, id) in settings.settings.keyboard.recentCommands.enumerated() where recentOrder[id] == nil {
            recentOrder[id] = index
        }
        let matching = commands.filter { definition in
            guard !query.isEmpty else { return true }
            let title = String(localized: String.LocalizationValue(definition.titleKey))
            return title.localizedCaseInsensitiveContains(query)
                || definition.id.rawValue.localizedCaseInsensitiveContains(query)
                || definition.category.rawValue.localizedCaseInsensitiveContains(query)
        }
        return matching.sorted { lhs, rhs in
            let leftRecent = recentOrder[lhs.id] ?? Int.max
            let rightRecent = recentOrder[rhs.id] ?? Int.max
            if query.isEmpty, leftRecent != rightRecent { return leftRecent < rightRecent }
            let leftTitle = String(localized: String.LocalizationValue(lhs.titleKey))
            let rightTitle = String(localized: String.LocalizationValue(rhs.titleKey))
            let leftPrefix = leftTitle.range(of: query, options: [.caseInsensitive, .anchored]) != nil
            let rightPrefix = rightTitle.range(of: query, options: [.caseInsensitive, .anchored]) != nil
            if !query.isEmpty, leftPrefix != rightPrefix { return leftPrefix }
            if leftRecent != rightRecent { return leftRecent < rightRecent }
            return leftTitle.localizedStandardCompare(rightTitle) == .orderedAscending
        }
    }

    private func refreshCommands() {
        commands = registry.commands.filter {
            $0.surfaces.contains(.palette) && !$0.isMenuGroup && !$0.isDynamicMenuEntry
                && dispatcher.isAvailable($0.id)
        }
        table.reloadData()
        if !commands.isEmpty, table.selectedRow < 0 { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { filteredCommands.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard filteredCommands.indices.contains(row), let column = tableColumn else { return nil }
        let definition = filteredCommands[row]
        let value: String
        if column.identifier.rawValue == "command" {
            value = String(localized: String.LocalizationValue(definition.titleKey))
        } else {
            value = dispatcher.effectiveBindings(for: definition.id).first.map(bindingTitle) ?? ""
        }
        let cell = NSTableCellView()
        let label = NSTextField(labelWithString: value)
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        cell.textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 5),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -5),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard let event = NSApp.currentEvent else { return false }
        return dispatcher.route(event, scope: .palette)
    }

    private func bindingTitle(_ binding: KeyBinding) -> String {
        var result = ""
        if binding.modifiers.contains(.control) { result += "⌃" }
        if binding.modifiers.contains(.option) { result += "⌥" }
        if binding.modifiers.contains(.shift) { result += "⇧" }
        if binding.modifiers.contains(.command) { result += "⌘" }
        switch binding.key {
        case .character(let value): result += value.uppercased()
        case .function(let number): result += "F\(number)"
        case .keypadDigit(let number): result += "Keypad \(number)"
        case .keypadPlus: result += "Keypad +"
        case .keypadMinus: result += "Keypad −"
        case .keypadMultiply: result += "Keypad ×"
        case .insert: result += "Insert"
        case .help: result += "Help"
        case .returnKey: result += "Return"
        case .keypadEnter: result += "Keypad Enter"
        case .deleteBackward: result += "Delete"
        case .forwardDelete: result += "Forward Delete"
        case .space: result += "Space"
        case .tab: result += "Tab"
        case .escape: result += "Escape"
        case .arrow(.left): result += "←"
        case .arrow(.right): result += "→"
        case .arrow(.up): result += "↑"
        case .arrow(.down): result += "↓"
        case .pageUp: result += "Page Up"
        case .pageDown: result += "Page Down"
        }
        return result
    }

    @objc private func searchChanged(_ sender: Any?) {
        table.reloadData()
        if !filteredCommands.isEmpty { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
        status.stringValue = "\(filteredCommands.count) command(s)"
    }

    @objc private func runSelected(_ sender: Any?) { runSelectedCommand() }
}

@MainActor
private final class CommandPaletteTableView: NSTableView {
    var routeCommand: ((NSEvent) -> Bool)?
    override func keyDown(with event: NSEvent) {
        if routeCommand?(event) == true { return }
        super.keyDown(with: event)
    }
}
