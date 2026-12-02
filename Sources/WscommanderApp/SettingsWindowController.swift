import AppKit
import WscommanderCore

private final class SettingsDocumentView: NSView {
    override var isFlipped: Bool { true }
}
@MainActor
final class SettingsWindowController: NSWindowController, NSTextFieldDelegate {
    private let settings: SettingsCoordinator
    private let registry: CommandRegistry
    private let tabs = NSTabView()
    private let searchField = NSSearchField()
    private var controls: [String: NSControl] = [:]
    private let newThemeButton = NSButton()
    private let editThemeButton = NSButton()
    private let removeThemeButton = NSButton()
    private let status = NSTextField(wrappingLabelWithString: String(localized: "Changes are saved immediately.", comment: "Settings saved status."))
    private let keyboardController: KeyboardSettingsWindowController
    private let automationController: AutomationSettingsViewController
    private lazy var fileOpenSettings = FileOpenSettingsControls(settings: settings) { [weak self] message in
        self?.showError(message)
    }

    init(settings: SettingsCoordinator, registry: CommandRegistry, automation: AutomationController? = nil) {
        self.settings = settings
        self.registry = registry
        keyboardController = KeyboardSettingsWindowController(settings: settings, registry: registry)
        automationController = AutomationSettingsViewController(settings: settings, automation: automation)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 600),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = String(localized: "Settings", comment: "Settings window title.")
        window.minSize = NSSize(width: 700, height: 500)
        super.init(window: window)
        buildInterface()
        NotificationCenter.default.addObserver(self, selector: #selector(settingsDidChange(_:)),
                                               name: SettingsCoordinator.didChangeNotification, object: settings)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    deinit { NotificationCenter.default.removeObserver(self) }

    var columnLocation: (String) -> PaneLocation? = { _ in nil }

    private func buildInterface() {
        tabs.setAccessibilityIdentifier("settings-tabs")
        tabs.setAccessibilityLabel(String(localized: "Settings panes", comment: "Accessibility label for the settings tabs."))
        tabs.translatesAutoresizingMaskIntoConstraints = false
        addTab(String(localized: "General", comment: "Settings tab title."), id: "general", controls: [
            textRow(String(localized: "Startup left location", comment: "Settings label for the initial left pane location."), id: "general.startupLeft", value: locationString(settings.settings.general.startupLeft), placeholder: String(localized: "Path, archive:/path.zip!/inner, or remote:<profile-id>:/path", comment: "Placeholder describing supported startup location formats.")),
            textRow(String(localized: "Startup right location", comment: "Settings label for the initial right pane location."), id: "general.startupRight", value: locationString(settings.settings.general.startupRight), placeholder: String(localized: "Path, archive:/path.zip!/inner, or remote:<profile-id>:/path", comment: "Placeholder describing supported startup location formats.")),
            checkbox(String(localized: "Show hidden files", comment: "Settings option to show hidden files."), id: "general.showHiddenFiles", value: settings.settings.general.showHiddenFiles),
            checkbox(String(localized: "Confirm destructive operations", comment: "Settings option to confirm destructive file operations."), id: "general.confirmDestructiveOperations", value: settings.settings.general.confirmDestructiveOperations),
            choiceRow(String(localized: "Quick search", comment: "Settings label for quick-search behavior."), id: "general.quickSearchMode", titles: [String(localized: "Type to filter", comment: "Quick-search mode."), String(localized: "Type to select", comment: "Quick-search mode.")], selected: settings.settings.general.quickSearchMode == .typeToFilter ? 0 : 1)
        ])
        let panels = settings.settings.panels
        addTab(String(localized: "Panels", comment: "Settings tab title."), id: "panels", controls: [
            workspaceThemeRow(),
            workspaceThemeButtons(),
            choiceRow(String(localized: "App icon", comment: "Settings label for choosing the application icon finish."), id: "panels.appIcon", titles: [String(localized: "Brushed Metal (Default)", comment: "App icon finish option."), String(localized: "Glass (Auto Light/Dark)", comment: "App icon finish option matching light or dark appearance."), String(localized: "Glass White", comment: "App icon finish option."), String(localized: "Glass Dark", comment: "App icon finish option."), String(localized: "Glass Red", comment: "App icon finish option."), String(localized: "Glass Blue", comment: "App icon finish option.")], selected: appIconIndex(panels.appIcon)),
            textRow(String(localized: "Font family (system or installed PostScript name)", comment: "Settings label for pane font family."), id: "panels.fontName", value: panels.selectedCustomTheme?.fontName ?? panels.fontName, placeholder: "system"),
            numberRow(String(localized: "Font size", comment: "Settings label for pane font size."), id: "panels.fontSize", value: panels.selectedCustomTheme?.fontSize ?? panels.fontSize, min: 8, max: 32),
            choiceRow(String(localized: "Row density", comment: "Settings label for pane row density."), id: "panels.rowDensity", titles: [String(localized: "Compact", comment: "Pane row density."), String(localized: "Regular", comment: "Pane row density."), String(localized: "Comfortable", comment: "Pane row density.")], selected: densityIndex(settings.settings.panels.rowDensity)),
            choiceRow(String(localized: "Date format", comment: "Settings label for date formatting."), id: "panels.dateFormat", titles: [String(localized: "Locale", comment: "Date format option."), String(localized: "ISO 8601", comment: "International date and time format.")], selected: settings.settings.panels.dateFormat == .locale ? 0 : 1),
            choiceRow(String(localized: "File-size format", comment: "Settings label for file size formatting."), id: "panels.sizeFormat", titles: [String(localized: "Bytes", comment: "File-size unit."), String(localized: "Kilobytes", comment: "File-size unit."), String(localized: "Megabytes", comment: "File-size unit."), String(localized: "Dynamic", comment: "File size format option using suitable units.")], selected: sizeIndex(settings.settings.panels.sizeFormat)),
            checkbox(String(localized: "Show file icons", comment: "Settings option to display file icons."), id: "panels.iconsEnabled", value: settings.settings.panels.iconsEnabled),
            checkbox(String(localized: "Directories first", comment: "Settings option to sort directories before files."), id: "panels.directoriesFirst", value: settings.settings.panels.directoriesFirst),
            checkbox(String(localized: "Case-sensitive sorting", comment: "Settings option for case-sensitive sorting."), id: "panels.sortCaseSensitive", value: settings.settings.panels.sortCaseSensitive),
            buttonRow(String(localized: "Choose left-pane columns…", comment: "Button to configure columns in the left pane."), action: #selector(chooseLeftColumns(_:)), identifier: "settings-left-columns"),
            buttonRow(String(localized: "Choose right-pane columns…", comment: "Button to configure columns in the right pane."), action: #selector(chooseRightColumns(_:)), identifier: "settings-right-columns")
        ])
        refreshWorkspaceThemeControls()
        addTab(String(localized: "Operations", comment: "Settings tab title."), id: "operations", controls: [
            checkbox(String(localized: "Verify copied files with SHA-256", comment: "Settings option to verify copies using a SHA-256 checksum."), id: "operations.verifyCopiesWithChecksum", value: settings.settings.operations.verifyCopiesWithChecksum),
            checkbox(String(localized: "Use APFS clone optimization", comment: "Settings option to use APFS file cloning when copying."), id: "operations.cloneEnabled", value: settings.settings.operations.cloneEnabled),
            choiceRow(String(localized: "Delete behavior", comment: "Settings label for deletion behavior."), id: "operations.deleteBehavior", titles: [String(localized: "Move to Trash", comment: "Deletion behavior option."), String(localized: "Permanently delete", comment: "Deletion behavior option.")], selected: settings.settings.operations.deleteBehavior == .trash ? 0 : 1),
            checkbox(String(localized: "Confirm permanent deletion", comment: "Settings option to confirm permanent deletion."), id: "operations.confirmPermanentDelete", value: settings.settings.operations.confirmPermanentDelete),
            choiceRow(String(localized: "Delete confirmation default", comment: "Settings label for the default button in delete confirmation dialogs."), id: "operations.deleteConfirmationDefault", titles: [String(localized: "Delete", comment: "Delete confirmation default button option."), String(localized: "Cancel", comment: "Delete confirmation default button option.")], selected: settings.settings.operations.deleteConfirmationDefault == .delete ? 0 : 1),
            checkbox(String(localized: "Confirm copy/move destination", comment: "Settings option to show the editable F5/F6 destination before transferring."), id: "operations.confirmTransferDestination", value: settings.settings.operations.confirmTransferDestination)
        ])
        addTab(String(localized: "Viewer, Editor & Terminal", comment: "Settings tab title for viewer, editor, and terminal preferences."), id: "viewer-editor-terminal", controls: fileOpenSettings.makeRows() + [
            textRow(String(localized: "Terminal bundle ID", comment: "Settings label for the terminal bundle identifier."), id: "viewer.terminalBundleIdentifier", value: settings.settings.viewerEditorTerminal.terminalBundleIdentifier, placeholder: "com.apple.Terminal"),
            checkbox(String(localized: "Syntax highlighting in viewer and editor", comment: "Settings option to enable syntax highlighting in the Lister and built-in editor."), id: "viewer.syntaxHighlightingEnabled", value: settings.settings.viewerEditorTerminal.syntaxHighlightingEnabled),
            checkbox(String(localized: "Load local images in Markdown preview", comment: "Settings option to load local raster images referenced by Markdown files."), id: "viewer.markdownLoadLocalImages", value: settings.settings.viewerEditorTerminal.markdownLoadLocalImages),
            checkbox(String(localized: "Load external images in Markdown preview", comment: "Settings option to load remote HTTP/HTTPS raster images referenced by Markdown files."), id: "viewer.markdownLoadRemoteImages", value: settings.settings.viewerEditorTerminal.markdownLoadRemoteImages)
        ])
        addTab(String(localized: "Keyboard", comment: "Settings tab title."), id: "keyboard", controller: keyboardController)
        addTab(String(localized: "Remote", comment: "Settings tab title for remote connection preferences."), id: "remote", controls: [
            choiceRow(String(localized: "New FTP connection default", comment: "Settings label for the default security mode of new FTP connections."), id: "remote.tlsDefault", titles: [String(localized: "Explicit TLS", comment: "FTP security mode."), String(localized: "Plain FTP", comment: "FTP security mode without encryption.")], selected: settings.settings.remote.tlsDefault == .tls ? 0 : 1),
            numberRow(String(localized: "Connect timeout (seconds)", comment: "Settings label for remote connection timeout."), id: "remote.connectTimeout", value: settings.settings.remote.connectTimeout, min: 1, max: 600),
            numberRow(String(localized: "Read timeout (seconds)", comment: "Settings label for remote read timeout."), id: "remote.readTimeout", value: settings.settings.remote.readTimeout, min: 1, max: 3600),
            numberRow(String(localized: "Write timeout (seconds)", comment: "Settings label for remote write timeout."), id: "remote.writeTimeout", value: settings.settings.remote.writeTimeout, min: 1, max: 3600)
        ])
        addTab(String(localized: "Automation", comment: "Settings tab title for the local automation API."), id: "automation", controller: automationController)
        addTab(String(localized: "Advanced", comment: "Settings tab title."), id: "advanced", controls: [
            choiceRow(String(localized: "Logging level", comment: "Settings label for logging verbosity."), id: "advanced.logLevel", titles: [String(localized: "Errors", comment: "Logging level."), String(localized: "Warnings", comment: "Logging level."), String(localized: "Information", comment: "Logging level."), String(localized: "Debug", comment: "Logging level.")], selected: logIndex(settings.settings.advanced.logLevel)),
            buttonRow(String(localized: "Reset all settings…", comment: "Button to reset all application settings."), action: #selector(confirmResetAll(_:)), identifier: "settings-reset-all")
        ])
        for tabControl in tabs.subviews.compactMap({ $0 as? NSSegmentedControl }) {
            tabControl.setAccessibilityLabel(String(localized: "Settings panes", comment: "Accessibility label for the settings tabs."))
        }
        searchField.placeholderString = String(localized: "Search settings", comment: "Placeholder for filtering settings tabs.")
        searchField.sendsSearchStringImmediately = true
        searchField.target = self
        searchField.action = #selector(searchSettings(_:))
        searchField.setAccessibilityIdentifier("settings-search")
        searchField.setAccessibilityLabel(String(localized: "Search settings", comment: "Accessibility label for settings search."))
        searchField.translatesAutoresizingMaskIntoConstraints = false
        tabs.setAccessibilityIdentifier("settings-tabs")
        tabs.translatesAutoresizingMaskIntoConstraints = false
        status.maximumNumberOfLines = 2
        status.setAccessibilityIdentifier("settings-status")
        status.setAccessibilityLabel(String(localized: "Settings status", comment: "Accessibility label for settings save and search status."))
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
        window?.initialFirstResponder = searchField
        let tabStrips = tabs.subviews.compactMap { $0 as? NSSegmentedControl }
        let focusOrder: [NSView] = [searchField] + tabStrips + controls.keys.sorted().flatMap { id -> [NSView] in
            guard let control = controls[id] else { return [] }
            if id == "panels.theme" { return [control, newThemeButton, editThemeButton, removeThemeButton] }
            return [control]
        }
        for (current, next) in zip(focusOrder, focusOrder.dropFirst()) { current.nextKeyView = next }
        focusOrder.last?.nextKeyView = searchField
    }

    private func addTab(_ title: String, id: String, controls rows: [NSView]) {
        let document = SettingsDocumentView()
        document.translatesAutoresizingMaskIntoConstraints = false
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor)
        ])
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.documentView = document
        document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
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
            status.stringValue = String(localized: "Changes are saved immediately.", comment: "Settings saved status.")
            return
        }
        let terms: [String: String] = [
            "general": String(localized: "startup locations hidden files confirmations destructive quick search filter select", comment: "Hidden search keywords for a settings pane; translate as space-separated search terms."),
            "panels": String(localized: "theme appearance colors font size density date icons directories sorting case sensitivity custom columns metadata Finder tags iCloud permissions", comment: "Hidden search keywords for a settings pane; translate as space-separated search terms."),
            "operations": String(localized: "verify checksum clone trash permanent delete confirmation", comment: "Hidden search keywords for a settings pane; translate as space-separated search terms."),
            "viewer-editor-terminal": String(localized: "viewer editor terminal bundle application F3 F4 extension override fallback Preview text hex markdown images syntax highlighting", comment: "Hidden search keywords for a settings pane; translate as space-separated search terms."),
            "keyboard": String(localized: "shortcut key binding preset command conflict", comment: "Hidden search keywords for a settings pane; translate as space-separated search terms."),
            "remote": String(localized: "TLS FTP SFTP connect read write timeout", comment: "Hidden search keywords for a settings pane; translate as space-separated search terms."),
            "automation": String(localized: "automation API MCP agent script socket audit log permissions", comment: "Hidden search keywords for a settings pane; translate as space-separated search terms."),
            "advanced": String(localized: "logging level reset", comment: "Hidden search keywords for a settings pane; translate as space-separated search terms.")
        ]
        if let item = tabs.tabViewItems.first(where: {
            let id = $0.identifier as? String ?? ""
            return $0.label.localizedCaseInsensitiveContains(query)
                || (terms[id]?.localizedCaseInsensitiveContains(query) ?? false)
        }) {
            tabs.selectTabViewItem(item)
            status.stringValue = String(localized: "Changes are saved immediately.", comment: "Settings saved status.")
        } else {
            status.stringValue = String(localized: "No settings pane matches “\(query)”.", comment: "Settings search status when no tab matches the query.")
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

    private func workspaceThemeRow() -> NSView {
        let choice = NSPopUpButton()
        choice.setAccessibilityIdentifier("settings-panels-theme")
        choice.target = self
        choice.action = #selector(chooseWorkspaceTheme(_:))
        controls["panels.theme"] = choice
        return row(String(localized: "Theme"), control: choice)
    }

    private func workspaceThemeButtons() -> NSView {
        newThemeButton.title = String(localized: "New Theme…")
        editThemeButton.title = String(localized: "Edit Theme…")
        removeThemeButton.title = String(localized: "Remove Theme…")
        let actions: [(NSButton, String, Selector)] = [
            (newThemeButton, "settings-theme-new", #selector(newWorkspaceTheme(_:))),
            (editThemeButton, "settings-theme-edit", #selector(editWorkspaceTheme(_:))),
            (removeThemeButton, "settings-theme-remove", #selector(removeWorkspaceTheme(_:)))
        ]
        for (button, id, action) in actions {
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
            button.setAccessibilityIdentifier(id)
        }
        let buttons = NSStackView(views: [newThemeButton, editThemeButton, removeThemeButton])
        buttons.spacing = 8
        return buttons
    }

    private func refreshWorkspaceThemeControls() {
        let panels = settings.settings.panels
        if let choice = controls["panels.theme"] as? NSPopUpButton {
            choice.menu?.items = panels.workspaceThemeMenuItems()
            if let selected = choice.itemArray.first(where: {
                $0.representedObject as? WorkspaceThemeSelection == panels.themeSelection
            }) { choice.select(selected) }
        }
        let isCustom = panels.selectedCustomTheme != nil
        editThemeButton.isEnabled = isCustom
        removeThemeButton.isEnabled = isCustom
        controls["panels.fontName"]?.isEnabled = !isCustom
        controls["panels.fontSize"]?.isEnabled = !isCustom
    }

    @objc private func chooseWorkspaceTheme(_ choice: NSPopUpButton) {
        guard let selection = choice.selectedItem?.representedObject as? WorkspaceThemeSelection else { return }
        do { try settings.updateWorkspaceThemes { $0.selectTheme(selection) } }
        catch {
            refreshWorkspaceThemeControls()
            showError(error.localizedDescription)
        }
    }

    @objc private func newWorkspaceTheme(_ sender: NSButton) {
        let panels = settings.settings.panels
        let current = panels.selectedCustomTheme
        let draft = CustomWorkspaceTheme(name: "", base: panels.theme, colors: current?.colors ?? .init(),
                                         fontName: current?.fontName ?? panels.fontName, fontSize: current?.fontSize ?? panels.fontSize)
        openWorkspaceThemeEditor(draft, title: String(localized: "New Theme"))
    }

    @objc private func editWorkspaceTheme(_ sender: NSButton) {
        guard let preset = settings.settings.panels.selectedCustomTheme else { return }
        openWorkspaceThemeEditor(preset, title: String(localized: "Edit Theme"))
    }

    private func openWorkspaceThemeEditor(_ draft: CustomWorkspaceTheme, title: String) {
        guard let window, window.attachedSheet == nil else { return }
        let editor = WorkspaceThemeEditor(preset: draft, title: title) { [settings] preset in
            if WorkspaceTheme.allCases.contains(where: { $0.title.caseInsensitiveCompare(preset.name) == .orderedSame }) ||
                settings.settings.panels.customThemes.contains(where: {
                $0.id != preset.id && $0.name.caseInsensitiveCompare(preset.name) == .orderedSame
            }) {
                return String(localized: "A theme with this name already exists.")
            }
            do {
                try settings.updateWorkspaceThemes {
                    $0.saveCustomTheme(preset)
                    $0.selectTheme(.custom(preset.id))
                }
                return nil
            } catch { return error.localizedDescription }
        }
        editor.present(on: window)
    }

    @objc private func removeWorkspaceTheme(_ sender: NSButton) {
        guard let window, window.attachedSheet == nil, let preset = settings.settings.panels.selectedCustomTheme else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Remove the theme “\(preset.name)”?", comment: "Confirmation before removing a custom workspace theme.")
        alert.addButton(withTitle: String(localized: "Cancel"))
        let remove = alert.addButton(withTitle: String(localized: "Remove"))
        remove.hasDestructiveAction = true
        remove.setAccessibilityIdentifier("settings-theme-confirm-remove")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertSecondButtonReturn, let self else { return }
            do { try self.settings.updateWorkspaceThemes { $0.removeCustomTheme(id: preset.id) } }
            catch { self.showError(error.localizedDescription) }
        }
    }

    private func buttonRow(_ title: String, action: Selector, identifier: String) -> NSView {
        let button = NSButton(title: title, target: self, action: action)
        button.setAccessibilityIdentifier(identifier)
        return button
    }
    @objc private func chooseLeftColumns(_ sender: NSButton) { chooseColumns(forPaneID: "left") }

    @objc private func chooseRightColumns(_ sender: NSButton) { chooseColumns(forPaneID: "right") }

    private func chooseColumns(forPaneID paneID: String) {
        guard let location = columnLocation(paneID) else { return }
        let current = settings.settings
        let layout = current.paneColumnLayouts.layout(for: location, migrationColumns: current.panels.columns(forPaneID: paneID))
        let (accessory, choices) = makeColumnsAccessory(for: location, layout: layout)
        let alert = NSAlert()
        alert.messageText = String(localized: "Columns for \(location.displayString)", comment: "Settings dialog title with the folder or archive location.")
        alert.informativeText = String(localized: "Name is always shown. Column order can be changed by dragging headers.", comment: "Instructions for configuring pane columns.")
        alert.accessoryView = accessory
        alert.addButton(withTitle: String(localized: "Save", comment: "Save selected pane columns."))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.layout()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let visible = Set(choices.filter { $0.1.state == .on }.map(\.0))
        guard visible != Set(layout.visibleColumns) else { return }
        let latest = settings.settings
        var updated = latest.paneColumnLayouts.layout(for: location, migrationColumns: latest.panels.columns(forPaneID: paneID))
        updated.setVisibleColumns(visible)
        do {
            try settings.update(.setPaneColumnLayout(location, updated))
            status.stringValue = String(localized: "Changes are saved immediately.", comment: "Settings saved status.")
        } catch { showError(error.localizedDescription) }
    }

    private func makeColumnsAccessory(for location: PaneLocation,
                                      layout: PaneColumnLayout) -> (NSView, [(PaneColumn, NSButton)]) {
        let available = PaneColumn.available(in: location)
        let availableColumns = PaneColumn.allCases.filter { available.contains($0) }
        var choices: [(PaneColumn, NSButton)] = []
        let checkboxes = availableColumns.map { column -> NSButton in
            let button = NSButton(checkboxWithTitle: column.title, target: nil, action: nil)
            button.state = layout.visibleColumns.contains(column) ? .on : .off
            button.isEnabled = column != .name
            choices.append((column, button))
            return button
        }

        let contentStack: NSStackView
        if checkboxes.count > 6 {
            let split = (checkboxes.count + 1) / 2
            let leftColumn = NSStackView(views: Array(checkboxes[..<split]))
            leftColumn.orientation = .vertical
            leftColumn.alignment = .leading
            leftColumn.spacing = 6
            let rightColumn = NSStackView(views: Array(checkboxes[split...]))
            rightColumn.orientation = .vertical
            rightColumn.alignment = .leading
            rightColumn.spacing = 6
            let row = NSStackView(views: [leftColumn, rightColumn])
            row.orientation = .horizontal
            row.alignment = .top
            row.spacing = 24
            contentStack = row
        } else {
            let stack = NSStackView(views: checkboxes)
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 6
            contentStack = stack
        }

        contentStack.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView()
        container.addSubview(contentStack)
        NSLayoutConstraint.activate([
            contentStack.topAnchor.constraint(equalTo: container.topAnchor, constant: 4),
            contentStack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -4),
            contentStack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: container.trailingAnchor)
        ])
        container.layoutSubtreeIfNeeded()
        let fit = contentStack.fittingSize
        container.frame = NSRect(x: 0, y: 0, width: max(300, ceil(fit.width)), height: ceil(fit.height) + 8)
        container.layoutSubtreeIfNeeded()
        container.setAccessibilityIdentifier("settings-columns-accessory")
        return (container, choices)
    }

    private func row(_ title: String, control: NSControl) -> NSView {
        let label = NSTextField(labelWithString: title)
        control.setAccessibilityLabel(title)
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.widthAnchor.constraint(equalToConstant: 300).isActive = true
        control.widthAnchor.constraint(equalToConstant: 380).isActive = true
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
                showError(String(localized: "Enter a local path, archive:/path.zip!/inner, or remote:<profile-id>:/path.", comment: "Validation error for an invalid startup location."))
                return
            }
            updated.general.startupLeft = paneLocation(raw)
            changed = [.startupLocations]
        case "general.startupRight":
            let raw = (sender as? NSTextField)?.stringValue ?? ""
            guard raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || paneLocation(raw) != nil else {
                showError(String(localized: "Enter a local path, archive:/path.zip!/inner, or remote:<profile-id>:/path.", comment: "Validation error for an invalid startup location."))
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
                showError(String(localized: "Enter an installed font's PostScript name or “system”.", comment: "Validation error for an unavailable pane font."))
                return
            }
            updated.panels.fontName = fontName
            changed = [.panels]
        case "panels.fontSize":
            guard let value = (sender.objectValue as? NSNumber)?.doubleValue, (8...32).contains(value) else { showError(String(localized: "Font size must be between 8 and 32 points.", comment: "Settings validation error.")); return }
            updated.panels.fontSize = value
            changed = [.panels]
        case "panels.rowDensity":
            updated.panels.rowDensity = [.compact, .regular, .comfortable][safeIndex(selectedIndex, count: 3)]
            changed = [.panels]
        case "panels.appIcon":
            updated.panels.appIcon = AppIconStyle.allCases[safeIndex(selectedIndex, count: AppIconStyle.allCases.count)]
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
        case "operations.deleteConfirmationDefault":
            updated.operations.deleteConfirmationDefault = selectedIndex == 0 ? .delete : .cancel
            changed = [.operations]
        case "operations.confirmTransferDestination":
            updated.operations.confirmTransferDestination = isOn
            changed = [.operations]
        case "viewer.terminalBundleIdentifier":
            let value = (sender as? NSTextField)?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !value.isEmpty else { showError(String(localized: "Terminal bundle ID cannot be empty.", comment: "Validation error for an empty terminal bundle identifier.")); return }
            updated.viewerEditorTerminal.terminalBundleIdentifier = value
            changed = [.viewerEditorTerminal]
        case "viewer.syntaxHighlightingEnabled":
            updated.viewerEditorTerminal.syntaxHighlightingEnabled = isOn
            changed = [.viewerEditorTerminal]
        case "viewer.markdownLoadLocalImages":
            updated.viewerEditorTerminal.markdownLoadLocalImages = isOn
            changed = [.viewerEditorTerminal]
        case "viewer.markdownLoadRemoteImages":
            updated.viewerEditorTerminal.markdownLoadRemoteImages = isOn
            changed = [.viewerEditorTerminal]
        case "remote.tlsDefault":
            updated.remote.tlsDefault = selectedIndex == 0 ? .tls : .plainFTP
            changed = [.remote]
        case "remote.connectTimeout", "remote.readTimeout", "remote.writeTimeout":
            let range: ClosedRange<Double> = id == "remote.connectTimeout" ? 1...600 : 1...3600
            guard let value = doubleValue(sender), range.contains(value) else {
                showError(String(localized: "Remote timeout is outside the supported range.", comment: "Validation error for remote timeout values."))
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
            status.stringValue = String(localized: "Changes are saved immediately.", comment: "Settings saved status.")
        } catch { showError(error.localizedDescription) }
    }

    @objc private func settingsDidChange(_ notification: Notification) {
        if let changed = notification.userInfo?["changedKeys"] as? Set<SettingsChangedKey>, changed.contains(.workspaceTheme) {
            refreshWorkspaceThemeControls()
        }
        refreshControls()
        if (notification.userInfo?["changedKeys"] as? Set<SettingsChangedKey>)?.contains(.viewerEditorTerminal) == true {
            fileOpenSettings.refresh()
        }
        keyboardController.refresh()
        automationController.refresh()
        status.stringValue = String(localized: "Changes are saved immediately.", comment: "Settings saved status.")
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
            case "panels.fontName": (control as? NSTextField)?.stringValue = value.panels.selectedCustomTheme?.fontName ?? value.panels.fontName
            case "panels.fontSize": (control as? NSTextField)?.doubleValue = value.panels.selectedCustomTheme?.fontSize ?? value.panels.fontSize
            case "panels.rowDensity": (control as? NSPopUpButton)?.selectItem(at: densityIndex(value.panels.rowDensity))
            case "panels.appIcon": (control as? NSPopUpButton)?.selectItem(at: appIconIndex(value.panels.appIcon))
            case "panels.dateFormat": (control as? NSPopUpButton)?.selectItem(at: value.panels.dateFormat == .locale ? 0 : 1)
            case "panels.sizeFormat": (control as? NSPopUpButton)?.selectItem(at: sizeIndex(value.panels.sizeFormat))
            case "panels.iconsEnabled": (control as? NSButton)?.state = value.panels.iconsEnabled ? .on : .off
            case "panels.directoriesFirst": (control as? NSButton)?.state = value.panels.directoriesFirst ? .on : .off
            case "panels.sortCaseSensitive": (control as? NSButton)?.state = value.panels.sortCaseSensitive ? .on : .off
            case "operations.verifyCopiesWithChecksum": (control as? NSButton)?.state = value.operations.verifyCopiesWithChecksum ? .on : .off
            case "operations.cloneEnabled": (control as? NSButton)?.state = value.operations.cloneEnabled ? .on : .off
            case "operations.deleteBehavior": (control as? NSPopUpButton)?.selectItem(at: value.operations.deleteBehavior == .trash ? 0 : 1)
            case "operations.confirmPermanentDelete": (control as? NSButton)?.state = value.operations.confirmPermanentDelete ? .on : .off
            case "operations.deleteConfirmationDefault": (control as? NSPopUpButton)?.selectItem(at: value.operations.deleteConfirmationDefault == .delete ? 0 : 1)
            case "operations.confirmTransferDestination": (control as? NSButton)?.state = value.operations.confirmTransferDestination ? .on : .off
            case "viewer.terminalBundleIdentifier": (control as? NSTextField)?.stringValue = value.viewerEditorTerminal.terminalBundleIdentifier
            case "viewer.syntaxHighlightingEnabled": (control as? NSButton)?.state = value.viewerEditorTerminal.syntaxHighlightingEnabled ? .on : .off
            case "viewer.markdownLoadLocalImages": (control as? NSButton)?.state = value.viewerEditorTerminal.markdownLoadLocalImages ? .on : .off
            case "viewer.markdownLoadRemoteImages": (control as? NSButton)?.state = value.viewerEditorTerminal.markdownLoadRemoteImages ? .on : .off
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
        alert.messageText = String(localized: "Reset all application settings?", comment: "Confirmation alert title for resetting all settings.")
        alert.informativeText = String(localized: "This restores application preferences and keyboard bindings to their defaults. Workspace locations, the hotlist, and user-command buttons are not changed.", comment: "Explanation of which preferences are affected by reset.")
        alert.addButton(withTitle: String(localized: "Reset Settings", comment: "Confirm resetting application settings."))
        alert.addButton(withTitle: String(localized: "Cancel", comment: "Cancel resetting application settings."))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            _ = try settings.resetToDefaults()
            status.stringValue = String(localized: "Settings were reset to defaults.", comment: "Status after resetting application settings.")
            window?.close()
        } catch { showError(error.localizedDescription) }
    }

    private func showError(_ message: String) {
        status.stringValue = String(localized: "Could not save settings: \(message)", comment: "Settings error status with localized reason.")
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

    private func normalizedFontName(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? "system" : value
    }

    private func safeIndex(_ index: Int, count: Int) -> Int { min(max(index, 0), count - 1) }
    private func appIconIndex(_ value: AppIconStyle) -> Int { AppIconStyle.allCases.firstIndex(of: value) ?? 0 }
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
