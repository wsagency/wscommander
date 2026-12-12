import AppKit
import WscommanderCore

/// Settings > Automation: the three permission switches, the endpoint state, connected clients,
/// and the audit log of API calls.
@MainActor
final class AutomationSettingsViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let settings: SettingsCoordinator
    private weak var automation: AutomationController?
    private let enableBox = NSButton(checkboxWithTitle: String(localized: "Enable local automation API (read and navigate)", comment: "Automation settings switch."), target: nil, action: nil)
    private let mutationsBox = NSButton(checkboxWithTitle: String(localized: "Allow file changes (copy, move, rename, new folders, archives, Trash and delete)", comment: "Automation settings switch."), target: nil, action: nil)
    private let unattendedBox = NSButton(checkboxWithTitle: String(localized: "Allow destructive operations without confirmation", comment: "Automation settings switch."), target: nil, action: nil)
    private let explanation = NSTextField(wrappingLabelWithString: String(localized: "Scripts and AI agents running as you on this Mac can then read folders and drive WS Commander through a private socket; nothing listens on the network. They get the file access WS Commander has, including Full Disk Access if you granted it. Trash, delete and overwrite ask you first unless the last option is on.", comment: "Automation settings explanation."))
    private let endpointStatus = NSTextField(wrappingLabelWithString: String(localized: "The automation API is off.", comment: "Automation endpoint status."))
    private let clientStatus = NSTextField(wrappingLabelWithString: String(localized: "No automation client is connected.", comment: "Automation client status."))
    private let table = NSTableView()
    private let configurationButton = NSButton(title: String(localized: "View MCP Configuration…", comment: "Button that opens the MCP configuration preview."), target: nil, action: nil)
    private let clearButton = NSButton(title: String(localized: "Clear Log", comment: "Button that clears the automation audit log."), target: nil, action: nil)
    private var entries: [AutomationAuditEntry] = []
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .medium
        return formatter
    }()

    init(settings: SettingsCoordinator, automation: AutomationController?) {
        self.settings = settings
        self.automation = automation
        super.init(nibName: nil, bundle: nil)
        buildInterface()
        refresh()
        NotificationCenter.default.addObserver(self, selector: #selector(automationStateDidChange(_:)),
                                               name: AutomationController.stateDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    deinit { NotificationCenter.default.removeObserver(self) }

    private func buildInterface() {
        for (box, identifier) in [(enableBox, "settings-automation-enabled"),
                                  (mutationsBox, "settings-automation-allowMutations"),
                                  (unattendedBox, "settings-automation-allowUnattendedDestructive")] {
            box.target = self
            box.action = #selector(switchChanged(_:))
            box.setAccessibilityIdentifier(identifier)
        }
        explanation.textColor = .secondaryLabelColor
        explanation.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        endpointStatus.setAccessibilityIdentifier("settings-automation-endpoint-status")
        endpointStatus.isSelectable = true
        clientStatus.setAccessibilityIdentifier("settings-automation-clients")

        let columns: [(String, String, CGFloat)] = [
            ("time", String(localized: "Time", comment: "Automation audit log column."), 130),
            ("client", String(localized: "Client", comment: "Automation audit log column."), 120),
            ("method", String(localized: "Method", comment: "Automation audit log column."), 130),
            ("outcome", String(localized: "Result", comment: "Automation audit log column."), 110),
            ("target", String(localized: "Target", comment: "Automation audit log column."), 260)
        ]
        for (identifier, title, width) in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
            column.title = title
            column.width = width
            table.addTableColumn(column)
        }
        table.headerView = NSTableHeaderView()
        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        table.setAccessibilityIdentifier("settings-automation-audit-log")
        table.setAccessibilityLabel(String(localized: "Automation audit log", comment: "Accessibility label for the automation audit log table."))
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        configurationButton.target = self
        configurationButton.action = #selector(showConfiguration(_:))
        configurationButton.setAccessibilityIdentifier("settings-automation-view-configuration")
        clearButton.target = self
        clearButton.action = #selector(clearLog(_:))
        clearButton.setAccessibilityIdentifier("settings-automation-clear-log")
        let buttons = NSStackView(views: [configurationButton, clearButton])
        buttons.orientation = .horizontal
        buttons.spacing = 12

        let stack = NSStackView(views: [enableBox, mutationsBox, unattendedBox, explanation, endpointStatus, clientStatus, scroll, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(4, after: enableBox)
        stack.setCustomSpacing(4, after: mutationsBox)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
            explanation.widthAnchor.constraint(equalTo: stack.widthAnchor),
            endpointStatus.widthAnchor.constraint(equalTo: stack.widthAnchor),
            clientStatus.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        view = root
        enableBox.nextKeyView = mutationsBox
        mutationsBox.nextKeyView = unattendedBox
        unattendedBox.nextKeyView = table
        table.nextKeyView = configurationButton
        configurationButton.nextKeyView = clearButton
        clearButton.nextKeyView = enableBox
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        refresh()
    }

    @objc private func automationStateDidChange(_ notification: Notification) { refresh() }

    func refresh() {
        let value = settings.settings.automation
        enableBox.state = value.enabled ? .on : .off
        mutationsBox.state = value.allowMutations ? .on : .off
        unattendedBox.state = value.allowUnattendedDestructive ? .on : .off
        mutationsBox.isEnabled = value.enabled
        unattendedBox.isEnabled = value.enabled && value.allowMutations

        if !value.enabled {
            endpointStatus.stringValue = String(localized: "The automation API is off.", comment: "Automation endpoint status.")
        } else if automation?.sessionsStopped == true {
            endpointStatus.stringValue = String(localized: "Automation stopped. Restart it in the main window.")
        } else if automation?.writesPaused == true && automation?.isListening == true {
            endpointStatus.stringValue = String(localized: "Automation writes paused. Reading and navigation remain available.")
        } else if let automation, automation.isListening {
            endpointStatus.stringValue = String.localizedStringWithFormat(
                String(localized: "Listening on %1$@", comment: "Automation endpoint status with the socket path."), automation.socketURL.path)
        } else if let error = automation?.startError {
            endpointStatus.stringValue = String.localizedStringWithFormat(
                String(localized: "The automation API could not start: %1$@", comment: "Automation endpoint status with an error."), error)
        } else {
            endpointStatus.stringValue = String(localized: "The automation API starts with the main window.", comment: "Automation endpoint status.")
        }
        let clients = automation?.clients ?? []
        clientStatus.stringValue = clients.isEmpty
            ? String(localized: "No automation client is connected.", comment: "Automation client status.")
            : String.localizedStringWithFormat(
                String(localized: "Connected clients: %1$@", comment: "Automation client status with client names."),
                clients.map { automation?.clientLabel($0) ?? "" }.joined(separator: ", "))
        entries = Array((automation?.auditLog.entries ?? []).suffix(200).reversed())
        table.reloadData()
        clearButton.isEnabled = !entries.isEmpty
    }

    @objc private func switchChanged(_ sender: NSButton) {
        var updated = settings.settings
        let isOn = sender.state == .on
        if sender === enableBox {
            updated.automation.enabled = isOn
        } else if sender === mutationsBox {
            updated.automation.allowMutations = isOn
        } else {
            if isOn, !confirmUnattendedDestructive() {
                refresh()
                return
            }
            updated.automation.allowUnattendedDestructive = isOn
        }
        do {
            _ = try settings.replace(with: updated, changedKeys: [.automation])
        } catch {
            endpointStatus.stringValue = String.localizedStringWithFormat(
                String(localized: "Could not save settings: %1$@", comment: "Automation settings save error."), error.localizedDescription)
        }
        refresh()
    }

    private func confirmUnattendedDestructive() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = String(localized: "Let automation clients delete and overwrite without asking?", comment: "Confirmation before allowing unattended destructive automation.")
        alert.informativeText = String(localized: "Any script or agent running as you will be able to move items to the Trash, delete them permanently, and overwrite files without a confirmation in WS Commander.", comment: "Explanation before allowing unattended destructive automation.")
        alert.addButton(withTitle: String(localized: "Cancel", comment: "Cancel allowing unattended destructive automation."))
        alert.addButton(withTitle: String(localized: "Allow", comment: "Confirm allowing unattended destructive automation.")).hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    @objc private func showConfiguration(_ sender: NSButton) {
        guard let window = view.window, window.attachedSheet == nil else { return }
        MCPConfigurationPreview().present(in: window)
    }

    @objc private func clearLog(_ sender: Any?) {
        automation?.auditLog.clear()
        refresh()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard entries.indices.contains(row), let identifier = tableColumn?.identifier.rawValue else { return nil }
        let entry = entries[row]
        let text = NSTextField(labelWithString: "")
        text.lineBreakMode = .byTruncatingMiddle
        text.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        switch identifier {
        case "time": text.stringValue = Self.timeFormatter.string(from: entry.date)
        case "client": text.stringValue = entry.client
        case "method": text.stringValue = entry.method
        case "outcome": text.stringValue = entry.outcome
        default: text.stringValue = entry.target
        }
        text.toolTip = text.stringValue
        return text
    }
}

@MainActor
final class MCPConfigurationPreview: NSObject {
    private let command: String
    private let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 560, height: 168))

    init(bundleURL: URL = Bundle.main.bundleURL) {
        command = bundleURL.appendingPathComponent("Contents/Resources/bin/wsc").path
    }

    func present(in window: NSWindow, pasteboard: NSPasteboard = .general) {
        let format = NSPopUpButton()
        format.addItems(withTitles: ["JSON", "Codex (TOML)"])
        format.target = self
        format.action = #selector(updateFormat(_:))
        format.setAccessibilityIdentifier("mcp-configuration-format")
        format.setAccessibilityLabel(String(localized: "Configuration format"))

        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = .width
        textView.textContainer?.widthTracksTextView = true
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.setAccessibilityIdentifier("mcp-configuration-text")
        textView.setAccessibilityLabel(String(localized: "MCP Configuration"))
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.documentView = textView

        let stack = NSStackView(views: [format, scroll])
        stack.frame = NSRect(x: 0, y: 0, width: 560, height: 202)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalToConstant: 560),
            scroll.heightAnchor.constraint(equalToConstant: 168)
        ])
        updateFormat(format)

        let alert = NSAlert()
        alert.messageText = String(localized: "MCP Configuration")
        alert.informativeText = String(localized: "Run WS Commander with the local API enabled on the same Mac and user account as your MCP client.")
        alert.accessoryView = stack
        alert.addButton(withTitle: String(localized: "Copy")).setAccessibilityIdentifier("mcp-configuration-copy")
        let close = alert.addButton(withTitle: String(localized: "Close"))
        close.keyEquivalent = "\u{1b}"
        close.setAccessibilityIdentifier("mcp-configuration-close")
        alert.beginSheetModal(for: window) { [self] response in
            guard response == .alertFirstButtonReturn else { return }
            pasteboard.clearContents()
            pasteboard.setString(textView.string, forType: .string)
        }
    }

    @objc private func updateFormat(_ sender: NSPopUpButton) {
        if sender.indexOfSelectedItem == 1 {
            // JSON string escapes are also valid in TOML basic strings. TOML also requires DEL to be escaped.
            let quotedPath = JSONValue.string(command).serializedString.replacingOccurrences(of: "\u{7f}", with: "\\u007F")
            textView.string = """
            [mcp_servers.ws-commander]
            command = \(quotedPath)
            args = ["mcp"]
            """
        } else {
            let configuration: JSONValue = ["mcpServers": ["ws-commander": ["command": .string(command), "args": ["mcp"]]]]
            let options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let object = try? JSONSerialization.jsonObject(with: configuration.serialized)
            textView.string = object.flatMap { try? JSONSerialization.data(withJSONObject: $0, options: options) }
                .map { String(decoding: $0, as: UTF8.self) } ?? configuration.serializedString
        }
        textView.scrollRangeToVisible(NSRange(location: 0, length: 0))
    }
}
