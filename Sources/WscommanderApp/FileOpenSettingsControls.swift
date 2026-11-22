import AppKit
import WscommanderCore

@MainActor
final class FileOpenSettingsControls: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private let settings: SettingsCoordinator
    private let showError: (String) -> Void
    private let viewer = FileApplicationPicker(builtInTitle: String(localized: "Internal Lister"))
    private let editor = FileApplicationPicker(builtInTitle: String(localized: "Built-in editor"))
    private let viewerFallbackApp = FileApplicationPicker(emptyTitle: String(localized: "None"), offersPreview: true)
    private let viewerFallbackMode = NSPopUpButton()
    private let editorFallbackMode = NSPopUpButton()
    private let overrides = NSTableView()
    private let editButton = NSButton()
    private let removeButton = NSButton()
    private var extensions: [String] = []

    init(settings: SettingsCoordinator, showError: @escaping (String) -> Void) {
        self.settings = settings
        self.showError = showError
        super.init()
    }

    func makeRows() -> [NSView] {
        viewer.onChange = { [weak self] choice in
            guard let choice else { return }
            self?.update { $0.defaultViewer = choice }
        }
        editor.onChange = { [weak self] choice in
            guard let choice else { return }
            self?.update { $0.defaultEditor = choice }
        }
        viewerFallbackApp.onChange = { [weak self] choice in
            self?.update {
                if case .application(let app) = choice { $0.externalViewerFallback = app }
                else { $0.externalViewerFallback = nil }
            }
        }
        let text = String(localized: "Text (Read-Only)", comment: "Text in the built-in viewer as a fallback.")
        let hex = String(localized: "Hex (Read-Only)", comment: "Hex in the built-in viewer as a fallback.")
        viewerFallbackMode.addItems(withTitles: [String(localized: "Automatic Lister", comment: "Fallback to the Lister's automatic mode."), text, hex])
        editorFallbackMode.addItems(withTitles: [String(localized: "Built-in editor and dialogs", comment: "Use the normal editor and its existing failure dialogs."), text, hex])
        for popup in [viewerFallbackMode, editorFallbackMode] {
            popup.target = self
            popup.action = #selector(changeFallbackMode(_:))
        }
        let extensionControls = makeOverrideTable()
        refresh()
        return [
            row(String(localized: "Default viewer (F3)"), viewer, id: "settings-viewer-default"),
            row(String(localized: "Viewer fallback app"), viewerFallbackApp, id: "settings-viewer-fallback-app"),
            row(String(localized: "Viewer read-only fallback"), viewerFallbackMode, id: "settings-viewer-fallback-mode"),
            row(String(localized: "Default editor (F4)"), editor, id: "settings-editor-default"),
            row(String(localized: "Editor fallback"), editorFallbackMode, id: "settings-editor-fallback-mode"),
            extensionControls
        ]
    }

    func refresh(selecting ext: String? = nil) {
        let current = settings.settings.viewerEditorTerminal
        viewer.choice = current.defaultViewer
        viewer.rememberedApplication = current.configuredViewerApplication
        editor.choice = current.defaultEditor
        editor.rememberedApplication = current.configuredEditorApplication
        viewerFallbackApp.choice = current.externalViewerFallback.map(FileOpenChoice.application)
        viewerFallbackMode.selectItem(at: index(for: current.viewerReadOnlyFallback))
        editorFallbackMode.selectItem(at: index(for: current.editorReadOnlyFallback))
        let selected = ext ?? selectedExtension
        extensions = current.extensionOverrides.keys.sorted()
        overrides.reloadData()
        if let selected, let index = extensions.firstIndex(of: selected) {
            overrides.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        } else {
            overrides.deselectAll(nil)
        }
        updateButtons()
    }

    private func makeOverrideTable() -> NSView {
        let title = String(localized: "File Extension Overrides")
        let heading = NSTextField(labelWithString: title)
        heading.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        overrides.setAccessibilityLabel(title)
        overrides.setAccessibilityIdentifier("settings-extension-overrides")
        let columns = [
            ("extension", String(localized: "Extension"), 100.0),
            ("viewer", String(localized: "Viewer (F3)"), 236.0),
            ("editor", String(localized: "Editor (F4)"), 236.0)
        ]
        for (id, title, width) in columns {
            let column = NSTableColumn(identifier: .init(id))
            column.title = title
            column.width = width
            overrides.addTableColumn(column)
        }
        overrides.usesAlternatingRowBackgroundColors = true
        overrides.dataSource = self
        overrides.delegate = self
        overrides.target = self
        overrides.doubleAction = #selector(editOverride(_:))
        let scroll = NSScrollView()
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = overrides
        scroll.widthAnchor.constraint(equalToConstant: 580).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: 116).isActive = true

        let add = NSButton(title: String(localized: "Add…"), target: self, action: #selector(addOverride(_:)))
        add.setAccessibilityIdentifier("settings-extension-add")
        editButton.title = String(localized: "Edit…")
        editButton.bezelStyle = .rounded
        editButton.target = self
        editButton.action = #selector(editOverride(_:))
        editButton.setAccessibilityIdentifier("settings-extension-edit")
        removeButton.title = String(localized: "Remove")
        removeButton.bezelStyle = .rounded
        removeButton.target = self
        removeButton.action = #selector(removeOverride(_:))
        removeButton.setAccessibilityIdentifier("settings-extension-remove")
        let buttons = NSStackView(views: [add, editButton, removeButton])
        let group = NSStackView(views: [heading, scroll, buttons])
        group.orientation = .vertical
        group.alignment = .leading
        group.spacing = 6
        return group
    }

    func numberOfRows(in tableView: NSTableView) -> Int { extensions.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let ext = extensions[row]
        guard let rule = settings.settings.viewerEditorTerminal.extensionOverrides[ext] else { return nil }
        let inherit = String(localized: "Use default", comment: "Extension override inherits the default application.")
        let title: String
        switch tableColumn?.identifier.rawValue {
        case "viewer": title = rule.viewer.map { viewer.title(for: $0) } ?? inherit
        case "editor": title = rule.editor.map { editor.title(for: $0) } ?? inherit
        default: title = ".\(ext)"
        }
        let cell = NSTextField(labelWithString: title)
        cell.lineBreakMode = .byTruncatingMiddle
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateButtons() }

    private var selectedExtension: String? {
        let index = overrides.selectedRow
        return extensions.indices.contains(index) ? extensions[index] : nil
    }

    private func updateButtons() {
        let enabled = selectedExtension != nil
        editButton.isEnabled = enabled
        removeButton.isEnabled = enabled
    }

    @objc private func addOverride(_ sender: Any?) { editRule(for: nil) }

    @objc private func editOverride(_ sender: Any?) {
        if let ext = selectedExtension { editRule(for: ext) }
    }

    @objc private func removeOverride(_ sender: Any?) {
        guard let ext = selectedExtension else { return }
        update { $0.setOverride(nil, forExtension: ext) }
    }

    private func editRule(for originalExtension: String?) {
        let current = originalExtension.flatMap { settings.settings.viewerEditorTerminal.extensionOverrides[$0] }
        let field = NSTextField(string: originalExtension ?? "")
        field.placeholderString = "pdf"
        let inherit = String(localized: "Use default", comment: "Extension override inherits the default application.")
        let viewer = FileApplicationPicker(builtInTitle: self.viewer.title(for: .builtIn), emptyTitle: inherit)
        let editor = FileApplicationPicker(builtInTitle: self.editor.title(for: .builtIn), emptyTitle: inherit)
        viewer.choice = current?.viewer
        editor.choice = current?.editor
        let accessory = NSStackView(views: [
            row(String(localized: "Extension"), field, id: "settings-extension-name", labelWidth: 100, controlWidth: 270),
            row(String(localized: "Viewer (F3)"), viewer, id: "settings-extension-viewer", labelWidth: 100, controlWidth: 270),
            row(String(localized: "Editor (F4)"), editor, id: "settings-extension-editor", labelWidth: 100, controlWidth: 270)
        ])
        accessory.orientation = .vertical
        accessory.alignment = .leading
        accessory.spacing = 8
        accessory.frame.size = accessory.fittingSize
        let alert = NSAlert()
        alert.messageText = originalExtension == nil ? String(localized: "Add Extension Override") : String(localized: "Edit Extension Override")
        alert.accessoryView = accessory
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        while alert.runModal() == .alertFirstButtonReturn {
            guard let ext = ViewerEditorTerminalSettings.normalizedExtension(field.stringValue) else {
                alert.informativeText = String(localized: "Enter one file extension, such as .pdf.")
                continue
            }
            if ext != originalExtension, settings.settings.viewerEditorTerminal.extensionOverrides[ext] != nil {
                alert.informativeText = String(localized: "An override for .\(ext) already exists.")
                continue
            }
            if originalExtension == nil, viewer.choice == nil, editor.choice == nil {
                alert.informativeText = String(localized: "Choose a viewer or editor for this extension.")
                continue
            }
            update(selecting: ext) { settings in
                if let originalExtension, originalExtension != ext { settings.setOverride(nil, forExtension: originalExtension) }
                settings.setOverride(.init(viewer: viewer.choice, editor: editor.choice), forExtension: ext)
            }
            return
        }
    }

    private func row(_ label: String, _ control: NSControl, id: String,
                     labelWidth: CGFloat = 220, controlWidth: CGFloat = 350) -> NSView {
        let title = NSTextField(labelWithString: label)
        title.widthAnchor.constraint(equalToConstant: labelWidth).isActive = true
        control.widthAnchor.constraint(equalToConstant: controlWidth).isActive = true
        control.setAccessibilityLabel(label)
        control.setAccessibilityIdentifier(id)
        let row = NSStackView(views: [title, control])
        row.alignment = .centerY
        row.spacing = 10
        return row
    }

    @objc private func changeFallbackMode(_ sender: NSPopUpButton) {
        let modes: [ReadOnlyFileView?] = [nil, .text, .hex]
        guard modes.indices.contains(sender.indexOfSelectedItem) else { return }
        let mode = modes[sender.indexOfSelectedItem]
        update {
            if sender === viewerFallbackMode { $0.viewerReadOnlyFallback = mode }
            else { $0.editorReadOnlyFallback = mode }
        }
    }

    private func index(for mode: ReadOnlyFileView?) -> Int {
        switch mode { case nil: 0; case .text: 1; case .hex: 2 }
    }

    private func update(selecting ext: String? = nil, _ apply: (inout ViewerEditorTerminalSettings) -> Void) {
        var current = settings.settings
        apply(&current.viewerEditorTerminal)
        do {
            _ = try settings.replace(with: current, changedKeys: [.viewerEditorTerminal])
            if let ext { refresh(selecting: ext) }
        } catch {
            refresh()
            showError(error.localizedDescription)
        }
    }
}
