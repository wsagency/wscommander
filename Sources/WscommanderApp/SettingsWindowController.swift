import AppKit
import WscommanderCore

@MainActor
final class SettingsWindowController: NSWindowController, NSTextFieldDelegate {
    private let settings: SettingsCoordinator
    private let registry: CommandRegistry
    private let tabs = NSTabView()
    private let searchField = NSSearchField()
    private var controls: [String: NSControl] = [:]
    private let status = NSTextField(wrappingLabelWithString: "Changes are saved immediately.")
    private let keyboardController: KeyboardSettingsWindowController

    init(settings: SettingsCoordinator, registry: CommandRegistry) {
        self.settings = settings
        self.registry = registry
        keyboardController = KeyboardSettingsWindowController(settings: settings, registry: registry)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 600),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Settings"
        window.minSize = NSSize(width: 700, height: 500)
        super.init(window: window)
        buildInterface()
        NotificationCenter.default.addObserver(self, selector: #selector(settingsDidChange(_:)),
                                               name: SettingsCoordinator.didChangeNotification, object: settings)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    deinit { NotificationCenter.default.removeObserver(self) }

    private func buildInterface() {
        tabs.setAccessibilityIdentifier("settings-tabs")
        tabs.translatesAutoresizingMaskIntoConstraints = false
        addTab("General", id: "general", controls: [
            textRow("Startup left location", id: "general.startupLeft", value: locationString(settings.settings.general.startupLeft), placeholder: "Path, archive:/path.zip!/inner, or remote:<profile-id>:/path"),
            textRow("Startup right location", id: "general.startupRight", value: locationString(settings.settings.general.startupRight), placeholder: "Path, archive:/path.zip!/inner, or remote:<profile-id>:/path"),
            checkbox("Show hidden files", id: "general.showHiddenFiles", value: settings.settings.general.showHiddenFiles),
            checkbox("Confirm destructive operations", id: "general.confirmDestructiveOperations", value: settings.settings.general.confirmDestructiveOperations),
            choiceRow("Quick search", id: "general.quickSearchMode", titles: ["Type to filter", "Type to select"], selected: settings.settings.general.quickSearchMode == .typeToFilter ? 0 : 1)
        ])
        addTab("Panels", id: "panels", controls: [
            textRow("Font family (system or installed PostScript name)", id: "panels.fontName", value: settings.settings.panels.fontName, placeholder: "system"),
            numberRow("Font size", id: "panels.fontSize", value: settings.settings.panels.fontSize, min: 8, max: 32),
            choiceRow("Row density", id: "panels.rowDensity", titles: ["Compact", "Regular", "Comfortable"], selected: densityIndex(settings.settings.panels.rowDensity)),
            choiceRow("Date format", id: "panels.dateFormat", titles: ["Locale", "ISO 8601"], selected: settings.settings.panels.dateFormat == .locale ? 0 : 1),
            choiceRow("File-size format", id: "panels.sizeFormat", titles: ["Bytes", "Kilobytes", "Megabytes", "Dynamic"], selected: sizeIndex(settings.settings.panels.sizeFormat)),
            checkbox("Show file icons", id: "panels.iconsEnabled", value: settings.settings.panels.iconsEnabled),
            checkbox("Directories first", id: "panels.directoriesFirst", value: settings.settings.panels.directoriesFirst),
            checkbox("Case-sensitive sorting", id: "panels.sortCaseSensitive", value: settings.settings.panels.sortCaseSensitive),
            buttonRow("Choose left-pane columns…", action: #selector(chooseLeftColumns(_:)), identifier: "settings-left-columns"),
            buttonRow("Choose right-pane columns…", action: #selector(chooseRightColumns(_:)), identifier: "settings-right-columns")
        ])
        addTab("Operations", id: "operations", controls: [
            checkbox("Verify copied files with SHA-256", id: "operations.verifyCopiesWithChecksum", value: settings.settings.operations.verifyCopiesWithChecksum),
            checkbox("Use APFS clone optimization", id: "operations.cloneEnabled", value: settings.settings.operations.cloneEnabled),
            choiceRow("Delete behavior", id: "operations.deleteBehavior", titles: ["Move to Trash", "Permanently delete"], selected: settings.settings.operations.deleteBehavior == .trash ? 0 : 1),
            checkbox("Confirm permanent deletion", id: "operations.confirmPermanentDelete", value: settings.settings.operations.confirmPermanentDelete)
        ])
        addTab("Viewer, Editor & Terminal", id: "viewer-editor-terminal", controls: [
            choiceRow("F3 viewer", id: "viewer.inspectorBehavior", titles: ["Internal Lister", "External application"], selected: settings.settings.viewerEditorTerminal.inspectorBehavior == .internalLister ? 0 : 1),
            textRow("External viewer bundle ID", id: "viewer.externalViewerBundleIdentifier", value: settings.settings.viewerEditorTerminal.externalViewerBundleIdentifier ?? "", placeholder: "com.example.Viewer"),
            textRow("F4 editor bundle ID", id: "viewer.editorBundleIdentifier", value: settings.settings.viewerEditorTerminal.editorBundleIdentifier ?? "", placeholder: "Use the file's default application"),
            textRow("Terminal bundle ID", id: "viewer.terminalBundleIdentifier", value: settings.settings.viewerEditorTerminal.terminalBundleIdentifier, placeholder: "com.apple.Terminal")
        ])
        addTab("Keyboard", id: "keyboard", controller: keyboardController)
        addTab("Remote", id: "remote", controls: [
            choiceRow("New FTP connection default", id: "remote.tlsDefault", titles: ["Explicit TLS", "Plain FTP"], selected: settings.settings.remote.tlsDefault == .tls ? 0 : 1),
            numberRow("Connect timeout (seconds)", id: "remote.connectTimeout", value: settings.settings.remote.connectTimeout, min: 1, max: 600),
            numberRow("Read timeout (seconds)", id: "remote.readTimeout", value: settings.settings.remote.readTimeout, min: 1, max: 3600),
            numberRow("Write timeout (seconds)", id: "remote.writeTimeout", value: settings.settings.remote.writeTimeout, min: 1, max: 3600)
        ])
        addTab("Advanced", id: "advanced", controls: [
            choiceRow("Logging level", id: "advanced.logLevel", titles: ["Errors", "Warnings", "Information", "Debug"], selected: logIndex(settings.settings.advanced.logLevel)),
            buttonRow("Reset all settings…", action: #selector(confirmResetAll(_:)), identifier: "settings-reset-all")
        ])
        searchField.placeholderString = "Search settings"
        searchField.sendsSearchStringImmediately = true
        searchField.target = self
        searchField.action = #selector(searchSettings(_:))
        searchField.setAccessibilityIdentifier("settings-search")
        searchField.translatesAutoresizingMaskIntoConstraints = false
        tabs.setAccessibilityIdentifier("settings-tabs")
        tabs.translatesAutoresizingMaskIntoConstraints = false
        status.maximumNumberOfLines = 2
        status.setAccessibilityIdentifier("settings-status")
        status.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        root.addSubview(searchField)
        root.addSubview(tabs)
        root.addSubview(status)
        NSLayoutConstraint.activate([
            searchField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            searchField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            searchField.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            tabs.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            tabs.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            tabs.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            tabs.bottomAnchor.constraint(equalTo: status.topAnchor, constant: -8),
            status.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            status.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            status.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12)
        ])
        window?.contentView = root
    }

    private func addTab(_ title: String, id: String, controls rows: [NSView]) {
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = stack
        scroll.setAccessibilityIdentifier("settings-pane-\(id)")
        let item = NSTabViewItem(identifier: id)
        item.label = title
        item.view = scroll
        tabs.addTabViewItem(item)
    }

    private func addTab(_ title: String, id: String, controller: NSViewController) {
        let item = NSTabViewItem(identifier: id)
        item.label = title
        item.view = controller.view
        item.view?.setAccessibilityIdentifier("settings-pane-\(id)")
        tabs.addTabViewItem(item)
    }

    @objc private func searchSettings(_ sender: NSSearchField) {
        let query = sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            status.stringValue = "Changes are saved immediately."
            return
        }
        let terms: [String: String] = [
            "general": "startup locations hidden files confirmations destructive quick search filter select",
            "panels": "font size density date icons directories sorting case sensitivity custom columns metadata Finder tags iCloud permissions",
            "operations": "verify checksum clone trash permanent delete confirmation",
            "viewer-editor-terminal": "viewer editor terminal bundle application F3 F4",
            "keyboard": "shortcut key binding preset command conflict",
            "remote": "TLS FTP SFTP connect read write timeout",
            "advanced": "logging level reset"
        ]
        if let item = tabs.tabViewItems.first(where: {
            let id = $0.identifier as? String ?? ""
            return $0.label.localizedCaseInsensitiveContains(query)
                || (terms[id]?.localizedCaseInsensitiveContains(query) ?? false)
        }) {
            tabs.selectTabViewItem(item)
            status.stringValue = "Changes are saved immediately."
        } else {
            status.stringValue = "No settings pane matches “\(query)”."
        }
    }
    private func textRow(_ title: String, id: String, value: String, placeholder: String) -> NSView {
        let field = NSTextField(string: value)
        field.placeholderString = placeholder
        field.identifier = NSUserInterfaceItemIdentifier(id)
        field.setAccessibilityIdentifier("settings-\(id.replacingOccurrences(of: ".", with: "-"))")
        field.delegate = self
        field.target = self
        field.action = #selector(valueChanged(_:))
        controls[id] = field
        return row(title, control: field)
    }

    private func numberRow(_ title: String, id: String, value: Double, min: Double, max: Double) -> NSView {
        let field = NSTextField()
        field.formatter = Self.numberFormatter
        field.doubleValue = value
        field.placeholderString = "\(Int(min))–\(Int(max))"
        field.identifier = NSUserInterfaceItemIdentifier(id)
        field.setAccessibilityIdentifier("settings-\(id.replacingOccurrences(of: ".", with: "-"))")
        field.delegate = self
        field.target = self
        field.action = #selector(valueChanged(_:))
        controls[id] = field
        return row(title, control: field)
    }

    private func checkbox(_ title: String, id: String, value: Bool) -> NSView {
        let button = NSButton(checkboxWithTitle: title, target: self, action: #selector(valueChanged(_:)))
        button.state = value ? .on : .off
        button.identifier = NSUserInterfaceItemIdentifier(id)
        button.setAccessibilityIdentifier("settings-\(id.replacingOccurrences(of: ".", with: "-"))")
        controls[id] = button
        return button
    }

    private func choiceRow(_ title: String, id: String, titles: [String], selected: Int) -> NSView {
        let choice = NSPopUpButton()
        choice.addItems(withTitles: titles)
        choice.selectItem(at: selected)
        choice.identifier = NSUserInterfaceItemIdentifier(id)
        choice.setAccessibilityIdentifier("settings-\(id.replacingOccurrences(of: ".", with: "-"))")
        choice.target = self
        choice.action = #selector(valueChanged(_:))
        controls[id] = choice
        return row(title, control: choice)
    }

    private func buttonRow(_ title: String, action: Selector, identifier: String) -> NSView {
        let button = NSButton(title: title, target: self, action: action)
        button.setAccessibilityIdentifier(identifier)
        return button
    }
    @objc private func chooseLeftColumns(_ sender: NSButton) { chooseColumns(forPaneID: "left") }

    @objc private func chooseRightColumns(_ sender: NSButton) { chooseColumns(forPaneID: "right") }

    private func chooseColumns(forPaneID paneID: String) {
        let current = settings.settings.panels.columns(forPaneID: paneID)
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        var choices: [(PaneColumn, NSButton)] = []
        for column in PaneColumn.allCases {
            let button = NSButton(checkboxWithTitle: column.title, target: nil, action: nil)
            button.state = current.contains(column) ? .on : .off
            stack.addArrangedSubview(button)
            choices.append((column, button))
        }
        let alert = NSAlert()
        alert.messageText = "Choose \(paneID)-pane columns"
        alert.informativeText = "Name is always shown. Column order can be changed by dragging headers."
        alert.accessoryView = stack
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let columns = PanelSettings.normalized(choices.filter { $0.1.state == .on }.map(\.0))
        var updated = settings.settings
        if paneID == "left" { updated.panels.leftColumns = columns } else { updated.panels.rightColumns = columns }
        do {
            _ = try settings.replace(with: updated, changedKeys: [.panels])
            status.stringValue = "Changes are saved immediately."
        } catch { showError(error.localizedDescription) }
    }

    private func row(_ title: String, control: NSControl) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.widthAnchor.constraint(equalToConstant: 300).isActive = true
        control.widthAnchor.constraint(equalToConstant: 300).isActive = true
        let row = NSStackView(views: [label, control])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        return row
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        commit(field)
    }

    @objc private func valueChanged(_ sender: NSControl) { commit(sender) }

    private func commit(_ sender: NSControl) {
        guard let id = sender.identifier?.rawValue else { return }
        var updated = settings.settings
        var changed: Set<SettingsChangedKey> = []
        let isOn = (sender as? NSButton)?.state == .on
        let selectedIndex = (sender as? NSPopUpButton)?.indexOfSelectedItem ?? 0
        switch id {
        case "general.startupLeft":
            let raw = (sender as? NSTextField)?.stringValue ?? ""
            guard raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || paneLocation(raw) != nil else {
                showError("Enter a local path, archive:/path.zip!/inner, or remote:<profile-id>:/path.")
                return
            }
            updated.general.startupLeft = paneLocation(raw)
            changed = [.startupLocations]
        case "general.startupRight":
            let raw = (sender as? NSTextField)?.stringValue ?? ""
            guard raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || paneLocation(raw) != nil else {
                showError("Enter a local path, archive:/path.zip!/inner, or remote:<profile-id>:/path.")
                return
            }
            updated.general.startupRight = paneLocation(raw)
            changed = [.startupLocations]
        case "general.showHiddenFiles":
            updated.general.showHiddenFiles = isOn
            changed = [.showHiddenFiles]
        case "general.confirmDestructiveOperations":
            updated.general.confirmDestructiveOperations = isOn
            changed = [.confirmations]
        case "general.quickSearchMode":
            updated.general.quickSearchMode = selectedIndex == 0 ? .typeToFilter : .typeSelect
            changed = [.quickSearchMode]
        case "panels.fontName":
            let fontName = normalizedFontName((sender as? NSTextField)?.stringValue ?? "system")
            guard fontName == "system" || NSFont(name: fontName, size: CGFloat(updated.panels.fontSize)) != nil else {
                showError("Enter an installed font's PostScript name or “system”.")
                return
            }
            updated.panels.fontName = fontName
            changed = [.panels]
        case "panels.fontSize":
            guard let value = doubleValue(sender), (8...32).contains(value) else { showError("Font size must be between 8 and 32 points."); return }
            updated.panels.fontSize = value
            changed = [.panels]
        case "panels.rowDensity":
            updated.panels.rowDensity = [.compact, .regular, .comfortable][safeIndex(selectedIndex, count: 3)]
            changed = [.panels]
        case "panels.dateFormat":
            updated.panels.dateFormat = selectedIndex == 0 ? .locale : .iso8601
            changed = [.panels]
        case "panels.sizeFormat":
            updated.panels.sizeFormat = [.bytes, .kilobytes, .megabytes, .dynamic][safeIndex(selectedIndex, count: 4)]
            changed = [.panels]
        case "panels.iconsEnabled":
            updated.panels.iconsEnabled = isOn
            changed = [.panels]
        case "panels.directoriesFirst":
            updated.panels.directoriesFirst = isOn
            changed = [.panels]
        case "panels.sortCaseSensitive":
            updated.panels.sortCaseSensitive = isOn
            changed = [.panels]
        case "operations.verifyCopiesWithChecksum":
            updated.operations.verifyCopiesWithChecksum = isOn
            changed = [.operations]
        case "operations.cloneEnabled":
            updated.operations.cloneEnabled = isOn
            changed = [.operations]
        case "operations.deleteBehavior":
            updated.operations.deleteBehavior = selectedIndex == 0 ? .trash : .permanent
            changed = [.operations]
        case "operations.confirmPermanentDelete":
            updated.operations.confirmPermanentDelete = isOn
            changed = [.operations]
        case "viewer.inspectorBehavior":
            updated.viewerEditorTerminal.inspectorBehavior = selectedIndex == 0 ? .internalLister : .externalApplication
            changed = [.viewerEditorTerminal]
        case "viewer.externalViewerBundleIdentifier":
            updated.viewerEditorTerminal.externalViewerBundleIdentifier = optionalString((sender as? NSTextField)?.stringValue)
            changed = [.viewerEditorTerminal]
        case "viewer.editorBundleIdentifier":
            updated.viewerEditorTerminal.editorBundleIdentifier = optionalString((sender as? NSTextField)?.stringValue)
            changed = [.viewerEditorTerminal]
        case "viewer.terminalBundleIdentifier":
            let value = (sender as? NSTextField)?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !value.isEmpty else { showError("Terminal bundle ID cannot be empty."); return }
            updated.viewerEditorTerminal.terminalBundleIdentifier = value
            changed = [.viewerEditorTerminal]
        case "remote.tlsDefault":
            updated.remote.tlsDefault = selectedIndex == 0 ? .tls : .plainFTP
            changed = [.remote]
        case "remote.connectTimeout", "remote.readTimeout", "remote.writeTimeout":
            let range: ClosedRange<Double> = id == "remote.connectTimeout" ? 1...600 : 1...3600
            guard let value = doubleValue(sender), range.contains(value) else {
                showError("Remote timeout is outside the supported range.")
                return
            }
            switch id {
            case "remote.connectTimeout": updated.remote.connectTimeout = value
            case "remote.readTimeout": updated.remote.readTimeout = value
            default: updated.remote.writeTimeout = value
            }
            changed = [.remote]
        case "advanced.logLevel":
            updated.advanced.logLevel = [.errors, .warnings, .information, .debug][safeIndex(selectedIndex, count: 4)]
            changed = [.logging]
        default:
            return
        }
        do {
            _ = try settings.replace(with: updated, changedKeys: changed)
            status.stringValue = "Changes are saved immediately."
        } catch { showError(error.localizedDescription) }
    }

    @objc private func settingsDidChange(_ notification: Notification) {
        refreshControls()
        keyboardController.refresh()
        status.stringValue = "Changes are saved immediately."
    }

    private func refreshControls() {
        let value = settings.settings
        for (id, control) in controls {
            switch id {
            case "general.startupLeft": (control as? NSTextField)?.stringValue = locationString(value.general.startupLeft)
            case "general.startupRight": (control as? NSTextField)?.stringValue = locationString(value.general.startupRight)
            case "general.showHiddenFiles": (control as? NSButton)?.state = value.general.showHiddenFiles ? .on : .off
            case "general.confirmDestructiveOperations": (control as? NSButton)?.state = value.general.confirmDestructiveOperations ? .on : .off
            case "general.quickSearchMode": (control as? NSPopUpButton)?.selectItem(at: value.general.quickSearchMode == .typeToFilter ? 0 : 1)
            case "panels.fontName": (control as? NSTextField)?.stringValue = value.panels.fontName
            case "panels.fontSize": (control as? NSTextField)?.doubleValue = value.panels.fontSize
            case "panels.rowDensity": (control as? NSPopUpButton)?.selectItem(at: densityIndex(value.panels.rowDensity))
            case "panels.dateFormat": (control as? NSPopUpButton)?.selectItem(at: value.panels.dateFormat == .locale ? 0 : 1)
            case "panels.sizeFormat": (control as? NSPopUpButton)?.selectItem(at: sizeIndex(value.panels.sizeFormat))
            case "panels.iconsEnabled": (control as? NSButton)?.state = value.panels.iconsEnabled ? .on : .off
            case "panels.directoriesFirst": (control as? NSButton)?.state = value.panels.directoriesFirst ? .on : .off
            case "panels.sortCaseSensitive": (control as? NSButton)?.state = value.panels.sortCaseSensitive ? .on : .off
            case "operations.verifyCopiesWithChecksum": (control as? NSButton)?.state = value.operations.verifyCopiesWithChecksum ? .on : .off
            case "operations.cloneEnabled": (control as? NSButton)?.state = value.operations.cloneEnabled ? .on : .off
            case "operations.deleteBehavior": (control as? NSPopUpButton)?.selectItem(at: value.operations.deleteBehavior == .trash ? 0 : 1)
            case "operations.confirmPermanentDelete": (control as? NSButton)?.state = value.operations.confirmPermanentDelete ? .on : .off
            case "viewer.inspectorBehavior": (control as? NSPopUpButton)?.selectItem(at: value.viewerEditorTerminal.inspectorBehavior == .internalLister ? 0 : 1)
            case "viewer.externalViewerBundleIdentifier": (control as? NSTextField)?.stringValue = value.viewerEditorTerminal.externalViewerBundleIdentifier ?? ""
            case "viewer.editorBundleIdentifier": (control as? NSTextField)?.stringValue = value.viewerEditorTerminal.editorBundleIdentifier ?? ""
            case "viewer.terminalBundleIdentifier": (control as? NSTextField)?.stringValue = value.viewerEditorTerminal.terminalBundleIdentifier
            case "remote.tlsDefault": (control as? NSPopUpButton)?.selectItem(at: value.remote.tlsDefault == .tls ? 0 : 1)
            case "remote.connectTimeout": (control as? NSTextField)?.doubleValue = value.remote.connectTimeout
            case "remote.readTimeout": (control as? NSTextField)?.doubleValue = value.remote.readTimeout
            case "remote.writeTimeout": (control as? NSTextField)?.doubleValue = value.remote.writeTimeout
            case "advanced.logLevel": (control as? NSPopUpButton)?.selectItem(at: logIndex(value.advanced.logLevel))
            default: break
            }
        }
    }
    @objc private func confirmResetAll(_ sender: Any?) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Reset all application settings?"
        alert.informativeText = "This restores application preferences and keyboard bindings to their defaults. Workspace locations, the hotlist, and user-command buttons are not changed."
        alert.addButton(withTitle: "Reset Settings")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            _ = try settings.resetToDefaults()
            status.stringValue = "Settings were reset to defaults."
            window?.close()
        } catch { showError(error.localizedDescription) }
    }

    private func showError(_ message: String) {
        status.stringValue = "Could not save settings: \(message)"
    }

    private func paneLocation(_ rawLocation: String) -> PaneLocation? {
        let raw = rawLocation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if raw.hasPrefix("remote:") {
            let remote = String(raw.dropFirst("remote:".count))
            guard let separator = remote.firstIndex(of: ":") else { return nil }
            let profileID = String(remote[..<separator])
            let path = String(remote[remote.index(after: separator)...])
            guard !profileID.isEmpty, !path.isEmpty else { return nil }
            return .remote(profileID: profileID, path: path)
        }
        if raw.hasPrefix("archive:") {
            let archive = String(raw.dropFirst("archive:".count))
            let pieces = archive.components(separatedBy: "!/")
            guard let archivePath = pieces.first, !archivePath.isEmpty else { return nil }
            let innerPath = pieces.count > 1 ? pieces.dropFirst().joined(separator: "!/") : ""
            let expanded = (archivePath as NSString).expandingTildeInPath
            return .archive(archiveURL: URL(fileURLWithPath: expanded).standardizedFileURL, innerPath: innerPath)
        }
        let localPath = raw.hasPrefix("local:") ? String(raw.dropFirst("local:".count)) : raw
        guard !localPath.isEmpty else { return nil }
        let expanded = (localPath as NSString).expandingTildeInPath
        return .local(URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL)
    }

    private func locationString(_ location: PaneLocation?) -> String {
        guard let location else { return "" }
        switch location {
        case .local(let url): return url.path
        case .archive(let url, let inner): return "archive:\(url.path)!/\(inner)"
        case .remote(let profileID, let path): return "remote:\(profileID):\(path)"
        }
    }

    private func doubleValue(_ control: NSControl) -> Double? {
        guard let field = control as? NSTextField, let value = Double(field.stringValue), value.isFinite else { return nil }
        return value
    }

    private func optionalString(_ raw: String?) -> String? {
        let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? nil : value
    }

    private func normalizedFontName(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? "system" : value
    }

    private func safeIndex(_ index: Int, count: Int) -> Int { min(max(index, 0), count - 1) }
    private func densityIndex(_ value: RowDensity) -> Int { [.compact, .regular, .comfortable].firstIndex(of: value) ?? 1 }
    private func sizeIndex(_ value: FileSizeFormat) -> Int { [.bytes, .kilobytes, .megabytes, .dynamic].firstIndex(of: value) ?? 3 }
    private func logIndex(_ value: ApplicationLogLevel) -> Int { [.errors, .warnings, .information, .debug].firstIndex(of: value) ?? 1 }

    private static let numberFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 2
        return formatter
    }()
}
