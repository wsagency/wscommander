import AppKit
import WscommanderCore

private final class SettingsDocumentView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate, NSSearchFieldDelegate, NSTabViewDelegate {
    private struct SearchEntry {
        enum ActionKind {
            case checkbox(id: String)
            case choice(id: String, titles: [String])
            case jump(tabID: String, controlID: String?, commandFilter: String?)

            var jumpControlID: String? {
                if case .jump(_, let controlID, _) = self { return controlID }
                return nil
            }

            var jumpCommandFilter: String? {
                if case .jump(_, _, let commandFilter) = self { return commandFilter }
                return nil
            }
        }

        let title: String
        let tabID: String
        let tabTitle: String
        let keywords: String
        let actionKind: ActionKind
    }

    private let settings: SettingsCoordinator
    private let registry: CommandRegistry
    private let tabs = NSTabView()
    private let searchField = NSSearchField()
    private let searchResultsScrollView = NSScrollView()
    private let searchResultsDocument = SettingsDocumentView()
    private let searchResultsStack = NSStackView()
    private var controls: [String: NSControl] = [:]
    private var fontPickers: [String: FontPickerControl] = [:]
    private var fontSizeControls: [String: FontSizeControl] = [:]
    private var focusTargets: [String: NSView] = [:]
    private var searchEntries: [SearchEntry] = []
    private var inlineBindings: [(searchControl: NSControl, targetID: String)] = []
    private var actionButtons: [NSButton] = []
    private var datePreviewLabel: NSTextField?
    private let newThemeButton = NSButton()
    private let editThemeButton = NSButton()
    private let removeThemeButton = NSButton()
    private let status = NSTextField(wrappingLabelWithString: String(localized: "Changes are saved immediately.", comment: "Settings saved status."))
    private let helpButton = NSButton()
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
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 840, height: 620),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = String(localized: "Settings", comment: "Settings window title.")
        window.minSize = NSSize(width: 700, height: 500)
        super.init(window: window)
        window.delegate = self
        buildInterface()
        NotificationCenter.default.addObserver(self, selector: #selector(settingsDidChange(_:)),
                                               name: SettingsCoordinator.didChangeNotification, object: settings)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    deinit { NotificationCenter.default.removeObserver(self) }

    var columnLocation: (String) -> PaneLocation? = { _ in nil }
    var onCheckForUpdates: (() -> Void)?
    var onOpenHelp: ((HelpTopicID) -> Void)?

    private func buildInterface() {
        tabs.delegate = self
        tabs.setAccessibilityIdentifier("settings-tabs")
        tabs.setAccessibilityLabel(String(localized: "Settings panes", comment: "Accessibility label for the settings tabs."))
        tabs.translatesAutoresizingMaskIntoConstraints = false

        let generalTitle = String(localized: "General", comment: "Settings tab title.")
        addTab(generalTitle, id: "general", controls: [
            textRow(String(localized: "Startup left location", comment: "Settings label for the initial left pane location."), id: "general.startupLeft", tabID: "general", tabTitle: generalTitle, keywords: "startup path folder location left", value: locationString(settings.settings.general.startupLeft), placeholder: String(localized: "Path, archive:/path.zip!/inner, or remote:<profile-id>:/path", comment: "Placeholder describing supported startup location formats.")),
            textRow(String(localized: "Startup right location", comment: "Settings label for the initial right pane location."), id: "general.startupRight", tabID: "general", tabTitle: generalTitle, keywords: "startup path folder location right", value: locationString(settings.settings.general.startupRight), placeholder: String(localized: "Path, archive:/path.zip!/inner, or remote:<profile-id>:/path", comment: "Placeholder describing supported startup location formats.")),
            checkbox(String(localized: "Show hidden files", comment: "Settings option to show hidden files."), id: "general.showHiddenFiles", tabID: "general", tabTitle: generalTitle, keywords: "hidden dotfiles visibility", value: settings.settings.general.showHiddenFiles),
            checkbox(String(localized: "Confirm destructive operations", comment: "Settings option to confirm destructive file operations."), id: "general.confirmDestructiveOperations", tabID: "general", tabTitle: generalTitle, keywords: "confirm delete trash overwrite warning", value: settings.settings.general.confirmDestructiveOperations),
            choiceRow(String(localized: "Quick search", comment: "Settings label for quick-search behavior."), id: "general.quickSearchMode", tabID: "general", tabTitle: generalTitle, keywords: "filter type search jump", titles: [String(localized: "Type to filter", comment: "Quick-search mode."), String(localized: "Type to select", comment: "Quick-search mode.")], selected: settings.settings.general.quickSearchMode == .typeToFilter ? 0 : 1),
            checkbox(String(localized: "Record analytics on this Mac only"), id: "general.analyticsEnabled",
                     tabID: "general", tabTitle: generalTitle, keywords: "analytics privacy", value: settings.settings.general.analyticsEnabled),
            choiceRow(String(localized: "Keep analytics data"), id: "general.analyticsRetention", tabID: "general",
                      tabTitle: generalTitle, keywords: "analytics retention privacy",
                      titles: [String(localized: "30 Days"), String(localized: "90 Days"), String(localized: "365 Days"), String(localized: "Forever")],
                      selected: AnalyticsRetention.allCases.firstIndex(of: settings.settings.general.analyticsRetention) ?? 1),
            checkbox(String(localized: "Automatically check for updates", comment: "Settings option to automatically check for new releases once per day."), id: "general.automaticallyCheckForUpdates", tabID: "general", tabTitle: generalTitle, keywords: "update release version check", value: settings.settings.general.automaticallyCheckForUpdates),
            buttonRow(String(localized: "Check for Updates…", comment: "Button in General settings to check for application updates."), action: #selector(checkForUpdates(_:)), identifier: "settings-check-for-updates", tabID: "general", tabTitle: generalTitle, keywords: "update release version")
        ])

        let panels = settings.effectivePanels
        let panelsTitle = String(localized: "Panels", comment: "Settings tab title.")
        addTab(panelsTitle, id: "panels", controls: [
            fontPickerRow(String(localized: "Panel font", comment: "Settings label for file-list panel font family."), id: "panels.fontName", tabID: "panels", tabTitle: panelsTitle, keywords: "font typeface family panels", value: activePanelFontName(from: panels)),
            fontSizeRow(String(localized: "Panel font size", comment: "Settings label for file-list panel font size."), id: "panels.fontSize", tabID: "panels", tabTitle: panelsTitle, keywords: "font size text points panels", value: activePanelFontSize(from: panels), min: 8, max: 32),
            choiceRow(String(localized: "Panel font weight", comment: "Settings label for file-list panel font weight."), id: "panels.fontWeight", tabID: "panels", tabTitle: panelsTitle, keywords: "font weight bold regular light medium semibold", titles: FontWeightOption.allCases.map(\.title), selected: weightIndex(activePanelFontWeight(from: panels))),
            checkbox(String(localized: "Italic panel font", comment: "Settings option to render pane file names in italic."), id: "panels.fontItalic", tabID: "panels", tabTitle: panelsTitle, keywords: "italic oblique font style", value: activePanelFontItalic(from: panels)),
            choiceRow(String(localized: "Row density", comment: "Settings label for pane row density."), id: "panels.rowDensity", tabID: "panels", tabTitle: panelsTitle, keywords: "density spacing row height compact regular comfortable", titles: [String(localized: "Compact", comment: "Pane row density."), String(localized: "Regular", comment: "Pane row density."), String(localized: "Comfortable", comment: "Pane row density.")], selected: densityIndex(panels.rowDensity)),
            choiceRow(String(localized: "Date format", comment: "Settings label for date formatting."), id: "panels.dateFormat", tabID: "panels", tabTitle: panelsTitle, keywords: "date time modified format iso european us relative custom", titles: dateFormatTitles(for: panels), selected: dateFormatIndex(panels.dateFormat)),
            customDateFormatRow(for: panels, tabID: "panels", tabTitle: panelsTitle),
            choiceRow(String(localized: "File-size format", comment: "Settings label for file size formatting."), id: "panels.sizeFormat", tabID: "panels", tabTitle: panelsTitle, keywords: "size bytes kilobytes megabytes dynamic", titles: [String(localized: "Bytes", comment: "File-size unit."), String(localized: "Kilobytes", comment: "File-size unit."), String(localized: "Megabytes", comment: "File-size unit."), String(localized: "Dynamic", comment: "File size format option using suitable units.")], selected: sizeIndex(panels.sizeFormat)),
            checkbox(String(localized: "Show file icons", comment: "Settings option to display file icons."), id: "panels.iconsEnabled", tabID: "panels", tabTitle: panelsTitle, keywords: "icons thumbnails files", value: panels.iconsEnabled),
            checkbox(String(localized: "Directories first", comment: "Settings option to sort directories before files."), id: "panels.directoriesFirst", tabID: "panels", tabTitle: panelsTitle, keywords: "folders directories sort top", value: panels.directoriesFirst),
            checkbox(String(localized: "Case-sensitive sorting", comment: "Settings option for case-sensitive sorting."), id: "panels.sortCaseSensitive", tabID: "panels", tabTitle: panelsTitle, keywords: "sort case sensitive alphabetical", value: panels.sortCaseSensitive),
            buttonRow(String(localized: "Choose left-pane columns…", comment: "Button to configure columns in the left pane."), action: #selector(chooseLeftColumns(_:)), identifier: "settings-left-columns", tabID: "panels", tabTitle: panelsTitle, keywords: "columns metadata Finder tags permissions left"),
            buttonRow(String(localized: "Choose right-pane columns…", comment: "Button to configure columns in the right pane."), action: #selector(chooseRightColumns(_:)), identifier: "settings-right-columns", tabID: "panels", tabTitle: panelsTitle, keywords: "columns metadata Finder tags permissions right")
        ])

        let themeTitle = String(localized: "Theme", comment: "Settings tab title for workspace colors, chrome fonts, and toolbars.")
        addTab(themeTitle, id: "theme", controls: [
            workspaceThemeRow(tabID: "theme", tabTitle: themeTitle),
            workspaceThemeButtons(),
            fontPickerRow(String(localized: "App & chrome font", comment: "Settings label for workspace chrome font family."), id: "panels.uiFontName", tabID: "theme", tabTitle: themeTitle, keywords: "ui chrome font app interface", value: panels.uiFontName),
            fontSizeRow(String(localized: "App & chrome font size", comment: "Settings label for workspace chrome font size."), id: "panels.uiFontSize", tabID: "theme", tabTitle: themeTitle, keywords: "ui chrome font size interface", value: panels.uiFontSize, min: 9, max: 24),
            choiceRow(String(localized: "App & chrome font weight", comment: "Settings label for workspace chrome font weight."), id: "panels.uiFontWeight", tabID: "theme", tabTitle: themeTitle, keywords: "ui chrome font weight", titles: FontWeightOption.allCases.map(\.title), selected: weightIndex(panels.uiFontWeight)),
            checkbox(String(localized: "Italic app & chrome font", comment: "Settings option to render workspace chrome text in italic."), id: "panels.uiFontItalic", tabID: "theme", tabTitle: themeTitle, keywords: "ui chrome italic", value: panels.uiFontItalic),
            captionRow(String(localized: "Applies to workspace chrome (path bars, tabs, function bar, command line, status bars). The top macOS menu bar font is controlled by macOS.", comment: "Informational caption explaining the scope of the App & chrome font setting.")),
            choiceRow(String(localized: "App icon", comment: "Settings label for choosing the application icon finish."), id: "panels.appIcon", tabID: "theme", tabTitle: themeTitle, keywords: "icon dock finish glass metal", titles: [String(localized: "Brushed Metal (Default)", comment: "App icon finish option."), String(localized: "Glass (Auto Light/Dark)", comment: "App icon finish option matching light or dark appearance."), String(localized: "Glass White", comment: "App icon finish option."), String(localized: "Glass Dark", comment: "App icon finish option."), String(localized: "Glass Red", comment: "App icon finish option."), String(localized: "Glass Blue", comment: "App icon finish option.")], selected: appIconIndex(panels.appIcon)),
            choiceRow(String(localized: "Toolbar display mode", comment: "Settings label for toolbar visibility and labels."), id: "panels.toolbarDisplayMode", tabID: "theme", tabTitle: themeTitle, keywords: "toolbar display icon label hidden hide", titles: [String(localized: "Icons and Labels", comment: "Toolbar display option."), String(localized: "Icons Only", comment: "Toolbar display option."), String(localized: "Hidden", comment: "Toolbar display option.")], selected: toolbarDisplayIndex(panels.toolbarDisplayMode)),
            choiceRow(String(localized: "Toolbar size", comment: "Settings label for toolbar icon size."), id: "panels.toolbarSize", tabID: "theme", tabTitle: themeTitle, keywords: "toolbar size icons compact regular large", titles: [String(localized: "Compact", comment: "Toolbar size option."), String(localized: "Regular", comment: "Toolbar size option."), String(localized: "Large", comment: "Toolbar size option.")], selected: toolbarSizeIndex(panels.toolbarSize)),
            checkbox(String(localized: "Show function key bar (F3–F8)", comment: "Settings option to show or hide the bottom function key bar."), id: "panels.showFunctionBar", tabID: "theme", tabTitle: themeTitle, keywords: "function bar f1 f3 f4 f5 f6 f7 f8 bottom hide show", value: panels.showFunctionBar),
            choiceRow(String(localized: "Function key bar size", comment: "Settings label for bottom function key bar height."), id: "panels.functionBarSize", tabID: "theme", tabTitle: themeTitle, keywords: "function bar size height buttons", titles: [String(localized: "Compact", comment: "Function key bar size option."), String(localized: "Regular", comment: "Function key bar size option."), String(localized: "Large", comment: "Function key bar size option.")], selected: functionBarSizeIndex(panels.functionBarSize)),
            checkbox(String(localized: "Show command line bar", comment: "Settings option to keep the bottom command line visible (⌃L temporarily reveals it when hidden)."), id: "panels.showCommandLine", tabID: "theme", tabTitle: themeTitle, keywords: "command line terminal bottom hide show ctrl-l", value: panels.showCommandLine)
        ])
        refreshWorkspaceThemeControls()

        let operationsTitle = String(localized: "Operations", comment: "Settings tab title.")
        addTab(operationsTitle, id: "operations", controls: [
            checkbox(String(localized: "Verify copied files with SHA-256", comment: "Settings option to verify copies using a SHA-256 checksum."), id: "operations.verifyCopiesWithChecksum", tabID: "operations", tabTitle: operationsTitle, keywords: "checksum verify sha256 copy", value: settings.settings.operations.verifyCopiesWithChecksum),
            checkbox(String(localized: "Use APFS clone optimization", comment: "Settings option to use APFS file cloning when copying."), id: "operations.cloneEnabled", tabID: "operations", tabTitle: operationsTitle, keywords: "apfs clone copy optimization", value: settings.settings.operations.cloneEnabled),
            choiceRow(String(localized: "Delete behavior", comment: "Settings label for deletion behavior."), id: "operations.deleteBehavior", tabID: "operations", tabTitle: operationsTitle, keywords: "delete trash permanent remove", titles: [String(localized: "Move to Trash", comment: "Deletion behavior option."), String(localized: "Permanently delete", comment: "Deletion behavior option.")], selected: settings.settings.operations.deleteBehavior == .trash ? 0 : 1),
            checkbox(String(localized: "Confirm permanent deletion", comment: "Settings option to confirm permanent deletion."), id: "operations.confirmPermanentDelete", tabID: "operations", tabTitle: operationsTitle, keywords: "confirm permanent delete warning", value: settings.settings.operations.confirmPermanentDelete),
            choiceRow(String(localized: "Delete confirmation default", comment: "Settings label for the default button in delete confirmation dialogs."), id: "operations.deleteConfirmationDefault", tabID: "operations", tabTitle: operationsTitle, keywords: "delete confirmation default cancel", titles: [String(localized: "Delete", comment: "Delete confirmation default button option."), String(localized: "Cancel", comment: "Delete confirmation default button option.")], selected: settings.settings.operations.deleteConfirmationDefault == .delete ? 0 : 1),
            checkbox(String(localized: "Confirm copy/move destination", comment: "Settings option to show the editable F5/F6 destination before transferring."), id: "operations.confirmTransferDestination", tabID: "operations", tabTitle: operationsTitle, keywords: "copy move f5 f6 destination dialog confirm", value: settings.settings.operations.confirmTransferDestination)
        ])

        let viewerTitle = String(localized: "Viewer, Editor & Terminal", comment: "Settings tab title for viewer, editor, and terminal preferences.")
        addTab(viewerTitle, id: "viewer-editor-terminal", controls: fileOpenSettings.makeRows() + [
            textRow(String(localized: "Terminal bundle ID", comment: "Settings label for the terminal bundle identifier."), id: "viewer.terminalBundleIdentifier", tabID: "viewer-editor-terminal", tabTitle: viewerTitle, keywords: "terminal app bundle id iterm ghostty", value: settings.settings.viewerEditorTerminal.terminalBundleIdentifier, placeholder: "com.apple.Terminal"),
            checkbox(String(localized: "Syntax highlighting in viewer and editor", comment: "Settings option to enable syntax highlighting in the Lister and built-in editor."), id: "viewer.syntaxHighlightingEnabled", tabID: "viewer-editor-terminal", tabTitle: viewerTitle, keywords: "syntax highlight code editor lister", value: settings.settings.viewerEditorTerminal.syntaxHighlightingEnabled),
            checkbox(String(localized: "Load local images in Markdown preview", comment: "Settings option to load local raster images referenced by Markdown files."), id: "viewer.markdownLoadLocalImages", tabID: "viewer-editor-terminal", tabTitle: viewerTitle, keywords: "markdown local images preview", value: settings.settings.viewerEditorTerminal.markdownLoadLocalImages),
            checkbox(String(localized: "Load external images in Markdown preview", comment: "Settings option to load remote HTTP/HTTPS raster images referenced by Markdown files."), id: "viewer.markdownLoadRemoteImages", tabID: "viewer-editor-terminal", tabTitle: viewerTitle, keywords: "markdown external remote http images preview", value: settings.settings.viewerEditorTerminal.markdownLoadRemoteImages)
        ])
        registerSupplementalSearchEntries(tabID: "viewer-editor-terminal", tabTitle: viewerTitle, titles: [
            (String(localized: "Default F3 viewer mode"), "viewer f3 lister external preview text hex"),
            (String(localized: "Default F4 editor mode"), "editor f4 external application"),
            (String(localized: "Per-extension overrides"), "extension open application viewer editor override")
        ])

        let keyboardTitle = String(localized: "Keyboard", comment: "Settings tab title.")
        addTab(keyboardTitle, id: "keyboard", controller: keyboardController)
        registerSupplementalSearchEntries(tabID: "keyboard", tabTitle: keyboardTitle, titles: [
            (String(localized: "Keyboard shortcut preset"), "preset total commander macOS shortcut"),
            (String(localized: "Use F1–F12 as standard function keys while active"), "function keys f1 f12 keyboard fn"),
            (String(localized: "Keyboard shortcuts"), "shortcut key binding command filter")
        ])

        let remoteTitle = String(localized: "Remote", comment: "Settings tab title for remote connection preferences.")
        addTab(remoteTitle, id: "remote", controls: [
            choiceRow(String(localized: "New FTP connection default", comment: "Settings label for the default security mode of new FTP connections."), id: "remote.tlsDefault", tabID: "remote", tabTitle: remoteTitle, keywords: "ftp tls explicit plain security", titles: [String(localized: "Explicit TLS", comment: "FTP security mode."), String(localized: "Plain FTP", comment: "FTP security mode without encryption.")], selected: settings.settings.remote.tlsDefault == .tls ? 0 : 1),
            numberRow(String(localized: "Connect timeout (seconds)", comment: "Settings label for remote connection timeout."), id: "remote.connectTimeout", tabID: "remote", tabTitle: remoteTitle, keywords: "remote ftp sftp connect timeout", value: settings.settings.remote.connectTimeout, min: 1, max: 600),
            numberRow(String(localized: "Read timeout (seconds)", comment: "Settings label for remote read timeout."), id: "remote.readTimeout", tabID: "remote", tabTitle: remoteTitle, keywords: "remote ftp sftp read timeout", value: settings.settings.remote.readTimeout, min: 1, max: 3600),
            numberRow(String(localized: "Write timeout (seconds)", comment: "Settings label for remote write timeout."), id: "remote.writeTimeout", tabID: "remote", tabTitle: remoteTitle, keywords: "remote ftp sftp write timeout", value: settings.settings.remote.writeTimeout, min: 1, max: 3600)
        ])

        let automationTitle = String(localized: "Automation", comment: "Settings tab title for the local automation API.")
        addTab(automationTitle, id: "automation", controller: automationController)
        registerSupplementalSearchEntries(tabID: "automation", tabTitle: automationTitle, titles: [
            (String(localized: "Local automation API & MCP server"), "automation api mcp agent socket permissions cli wsc guard")
        ])

        let advancedTitle = String(localized: "Advanced", comment: "Settings tab title.")
        addTab(advancedTitle, id: "advanced", controls: [
            choiceRow(String(localized: "Logging level", comment: "Settings label for logging verbosity."), id: "advanced.logLevel", tabID: "advanced", tabTitle: advancedTitle, keywords: "logging log verbosity debug errors warnings", titles: [String(localized: "Errors", comment: "Logging level."), String(localized: "Warnings", comment: "Logging level."), String(localized: "Information", comment: "Logging level."), String(localized: "Debug", comment: "Logging level.")], selected: logIndex(settings.settings.advanced.logLevel)),
            buttonRow(String(localized: "Reset all settings…", comment: "Button to reset all application settings."), action: #selector(confirmResetAll(_:)), identifier: "settings-reset-all", tabID: "advanced", tabTitle: advancedTitle, keywords: "reset restore defaults clear settings")
        ])

        for command in registry.commands where !command.surfaces.isEmpty && !command.isMenuGroup && !command.isDynamicMenuEntry {
            let localizedCommand = String(localized: String.LocalizationValue(command.titleKey), comment: "Built-in command title shown in settings search.")
            searchEntries.append(SearchEntry(
                title: localizedCommand,
                tabID: "keyboard",
                tabTitle: keyboardTitle,
                keywords: "\(command.id.rawValue) \(command.category.rawValue) shortcut key binding",
                actionKind: .jump(tabID: "keyboard", controlID: nil, commandFilter: localizedCommand)
            ))
        }

        for tabControl in tabs.subviews.compactMap({ $0 as? NSSegmentedControl }) {
            tabControl.setAccessibilityLabel(String(localized: "Settings panes", comment: "Accessibility label for the settings tabs."))
        }

        searchField.placeholderString = String(localized: "Search settings", comment: "Placeholder for filtering settings tabs.")
        searchField.sendsSearchStringImmediately = true
        searchField.target = self
        searchField.action = #selector(searchSettings(_:))
        searchField.delegate = self
        searchField.setAccessibilityIdentifier("settings-search")
        searchField.setAccessibilityLabel(String(localized: "Search settings", comment: "Accessibility label for settings search."))
        searchField.translatesAutoresizingMaskIntoConstraints = false

        searchResultsStack.orientation = .vertical
        searchResultsStack.alignment = .leading
        searchResultsStack.spacing = 10
        searchResultsStack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        searchResultsStack.translatesAutoresizingMaskIntoConstraints = false
        searchResultsDocument.translatesAutoresizingMaskIntoConstraints = false
        searchResultsDocument.addSubview(searchResultsStack)
        NSLayoutConstraint.activate([
            searchResultsStack.leadingAnchor.constraint(equalTo: searchResultsDocument.leadingAnchor),
            searchResultsStack.trailingAnchor.constraint(equalTo: searchResultsDocument.trailingAnchor),
            searchResultsStack.topAnchor.constraint(equalTo: searchResultsDocument.topAnchor),
            searchResultsStack.bottomAnchor.constraint(equalTo: searchResultsDocument.bottomAnchor)
        ])
        searchResultsScrollView.hasVerticalScroller = true
        searchResultsScrollView.hasHorizontalScroller = false
        searchResultsScrollView.borderType = .bezelBorder
        searchResultsScrollView.documentView = searchResultsDocument
        searchResultsDocument.widthAnchor.constraint(equalTo: searchResultsScrollView.contentView.widthAnchor).isActive = true
        searchResultsScrollView.translatesAutoresizingMaskIntoConstraints = false
        searchResultsScrollView.isHidden = true
        searchResultsScrollView.setAccessibilityIdentifier("settings-search-results")
        searchResultsScrollView.setAccessibilityLabel(String(localized: "Matching settings", comment: "Accessibility label for settings search results list."))

        status.maximumNumberOfLines = 2
        status.setAccessibilityIdentifier("settings-status")
        status.setAccessibilityLabel(String(localized: "Settings status", comment: "Accessibility label for settings save and search status."))
        status.translatesAutoresizingMaskIntoConstraints = false

        helpButton.bezelStyle = .helpButton
        helpButton.title = ""
        helpButton.target = self
        helpButton.action = #selector(openHelp(_:))
        helpButton.translatesAutoresizingMaskIntoConstraints = false
        helpButton.setAccessibilityIdentifier("settings-help-button")
        helpButton.setAccessibilityLabel(String(localized: "Settings help", comment: "Accessibility label for Settings contextual help button."))
        helpButton.toolTip = String(localized: "Open Help for this Settings tab", comment: "Tooltip for Settings contextual help button.")

        let root = NSView()
        root.addSubview(searchField)
        root.addSubview(tabs)
        root.addSubview(searchResultsScrollView)
        root.addSubview(status)
        root.addSubview(helpButton)
        NSLayoutConstraint.activate([
            searchField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            searchField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            searchField.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            tabs.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            tabs.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            tabs.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            tabs.bottomAnchor.constraint(equalTo: status.topAnchor, constant: -8),
            searchResultsScrollView.leadingAnchor.constraint(equalTo: tabs.leadingAnchor),
            searchResultsScrollView.trailingAnchor.constraint(equalTo: tabs.trailingAnchor),
            searchResultsScrollView.topAnchor.constraint(equalTo: tabs.topAnchor),
            searchResultsScrollView.bottomAnchor.constraint(equalTo: tabs.bottomAnchor),
            status.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            status.trailingAnchor.constraint(equalTo: helpButton.leadingAnchor, constant: -10),
            status.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
            helpButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            helpButton.centerYAnchor.constraint(equalTo: status.centerYAnchor)
        ])
        window?.contentView = root
        window?.initialFirstResponder = searchField
        configureKeyViewLoop()
    }

    private func registerSupplementalSearchEntries(tabID: String, tabTitle: String, titles: [(String, String)]) {
        for (title, keywords) in titles {
            searchEntries.append(SearchEntry(
                title: title,
                tabID: tabID,
                tabTitle: tabTitle,
                keywords: keywords,
                actionKind: .jump(tabID: tabID, controlID: nil, commandFilter: nil)
            ))
        }
    }

    private func configureKeyViewLoop() {
        guard let root = window?.contentView else { return }
        var focusable: [NSView] = []
        func collect(_ view: NSView) {
            guard !view.isHidden else { return }
            if let control = view as? NSControl, control.isEnabled, control.acceptsFirstResponder,
               !(control is NSScroller),
               !String(describing: type(of: control)).contains("NSOutlineViewDisclosureButton") {
                focusable.append(control)
            }
            for child in view.subviews {
                collect(child)
            }
        }
        collect(root)
        guard !focusable.isEmpty else { return }
        // Place searchField first in loop if present, preserving visual order for all other controls.
        var ordered: [NSView] = [searchField]
        for view in focusable where view !== searchField {
            ordered.append(view)
        }
        for (current, next) in zip(ordered, ordered.dropFirst()) {
            current.nextKeyView = next
        }
        ordered.last?.nextKeyView = ordered.first
    }

    func windowWillClose(_ notification: Notification) {
        WorkspaceThemeEditor.dismissSharedColorPanel()
    }

    func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        WorkspaceThemeEditor.dismissSharedColorPanel()
        if (tabViewItem?.identifier as? String) != "keyboard" {
            keyboardController.cancelRecording()
        }
        configureKeyViewLoop()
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
        WorkspaceThemeEditor.dismissSharedColorPanel()
        let query = sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            searchResultsScrollView.isHidden = true
            tabs.isHidden = false
            clearSearchResults()
            status.stringValue = String(localized: "Changes are saved immediately.", comment: "Settings saved status.")
            configureKeyViewLoop()
            return
        }
        rebuildSearchResults(matching: query)
        tabs.isHidden = true
        searchResultsScrollView.isHidden = false
        configureKeyViewLoop()
    }

    private func clearSearchResults() {
        inlineBindings.removeAll()
        for subview in searchResultsStack.arrangedSubviews {
            searchResultsStack.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }
    }

    private func rebuildSearchResults(matching query: String) {
        clearSearchResults()
        var settingMatches: [SearchEntry] = []
        var commandMatches: [SearchEntry] = []
        for entry in searchEntries {
            let matchesTitle = entry.title.localizedCaseInsensitiveContains(query)
            let matchesKeywords = entry.keywords.localizedCaseInsensitiveContains(query)
            let matchesTab = entry.tabTitle.localizedCaseInsensitiveContains(query)
            guard matchesTitle || matchesKeywords || matchesTab else { continue }
            if entry.tabID == "keyboard", case .jump(_, _, .some) = entry.actionKind {
                commandMatches.append(entry)
            } else {
                settingMatches.append(entry)
            }
        }
        let matches = settingMatches + Array(commandMatches.prefix(35))
        guard !matches.isEmpty else {
            let emptyLabel = NSTextField(wrappingLabelWithString: String(localized: "No matching settings or shortcuts.", comment: "Empty state text when settings search yields no matches."))
            emptyLabel.textColor = .secondaryLabelColor
            emptyLabel.setAccessibilityIdentifier("settings-search-empty")
            searchResultsStack.addArrangedSubview(emptyLabel)
            status.stringValue = String(localized: "No settings match “\(query)”.", comment: "Settings search status when nothing matches.")
            return
        }

        for (index, entry) in matches.enumerated() {
            searchResultsStack.addArrangedSubview(makeSearchResultRow(entry, index: index))
        }
        status.stringValue = String.localizedStringWithFormat(
            String(localized: "%1$lld matching settings", comment: "Settings search status with match count."),
            Int64(matches.count)
        )
    }

    private func makeSearchResultRow(_ entry: SearchEntry, index: Int) -> NSView {
        let badgeLabel = NSTextField(labelWithString: entry.tabTitle)
        badgeLabel.font = .systemFont(ofSize: 11, weight: .medium)
        badgeLabel.textColor = .secondaryLabelColor
        badgeLabel.setContentHuggingPriority(.required, for: .horizontal)
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false

        let badge = SettingsSearchBadgeView()
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(badgeLabel)
        NSLayoutConstraint.activate([
            badgeLabel.leadingAnchor.constraint(equalTo: badge.leadingAnchor, constant: 6),
            badgeLabel.trailingAnchor.constraint(equalTo: badge.trailingAnchor, constant: -6),
            badgeLabel.topAnchor.constraint(equalTo: badge.topAnchor, constant: 2),
            badgeLabel.bottomAnchor.constraint(equalTo: badge.bottomAnchor, constant: -2)
        ])

        let titleLabel = NSTextField(labelWithString: entry.title)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let leftStack = NSStackView(views: [badge, titleLabel])
        leftStack.orientation = .horizontal
        leftStack.alignment = .centerY
        leftStack.spacing = 8

        var trailingViews: [NSView] = []
        switch entry.actionKind {
        case .checkbox(let id):
            let toggle = NSButton(checkboxWithTitle: String(localized: "Enabled", comment: "Inline toggle label inside settings search results."), target: self, action: #selector(inlineCheckboxChanged(_:)))
            toggle.state = (controls[id] as? NSButton)?.state ?? .off
            toggle.identifier = NSUserInterfaceItemIdentifier(id)
            toggle.setAccessibilityIdentifier("settings-search-toggle-\(id)")
            toggle.setAccessibilityLabel(String.localizedStringWithFormat(
                String(localized: "%1$@: %2$@"), entry.tabTitle, entry.title
            ))
            inlineBindings.append((toggle, id))
            trailingViews.append(toggle)
        case .choice(let id, let titles):
            let popup = NSPopUpButton()
            popup.addItems(withTitles: titles)
            let selected = (controls[id] as? NSPopUpButton)?.indexOfSelectedItem ?? 0
            if selected >= 0, selected < popup.numberOfItems {
                popup.selectItem(at: selected)
            }
            popup.identifier = NSUserInterfaceItemIdentifier(id)
            popup.target = self
            popup.action = #selector(inlineChoiceChanged(_:))
            popup.setAccessibilityIdentifier("settings-search-choice-\(id)")
            popup.setAccessibilityLabel(String.localizedStringWithFormat(
                String(localized: "%1$@: %2$@"), entry.tabTitle, entry.title
            ))
            popup.widthAnchor.constraint(lessThanOrEqualToConstant: 210).isActive = true
            inlineBindings.append((popup, id))
            trailingViews.append(popup)
        case .jump:
            break
        }

        let openButton = NSButton(title: String(localized: "Open", comment: "Button in settings search result to jump to the setting's tab."), target: self, action: #selector(openSearchResult(_:)))
        openButton.controlSize = .small
        openButton.bezelStyle = .rounded
        openButton.setAccessibilityIdentifier("settings-search-open-\(index)")
        openButton.setAccessibilityLabel(String(localized: "Open \(entry.title) in \(entry.tabTitle)", comment: "Accessibility label for jumping to a searched setting."))
        let commandPayload = entry.actionKind.jumpCommandFilter ?? ""
        let targetIDPayload = entry.actionKind.jumpControlID ?? ""
        openButton.identifier = NSUserInterfaceItemIdentifier("\(entry.tabID)|\(targetIDPayload)|\(commandPayload)")
        trailingViews.append(openButton)

        let row = NSStackView(views: [leftStack, NSView()] + trailingViews)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(greaterThanOrEqualToConstant: 700).isActive = true
        return row
    }

    @objc private func inlineCheckboxChanged(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue,
              let target = controls[id] as? NSButton else { return }
        target.state = sender.state
        commit(target)
    }

    @objc private func inlineChoiceChanged(_ sender: NSPopUpButton) {
        guard let id = sender.identifier?.rawValue,
              let target = controls[id] as? NSPopUpButton else { return }
        target.selectItem(at: sender.indexOfSelectedItem)
        commit(target)
    }

    @objc private func openSearchResult(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue else { return }
        let parts = raw.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty else { return }
        let tabID = parts[0]
        let controlID = parts.count > 1 ? parts[1] : ""
        let commandFilter = parts.count > 2 ? parts[2] : ""

        searchField.stringValue = ""
        searchResultsScrollView.isHidden = true
        tabs.isHidden = false
        clearSearchResults()
        tabs.selectTabViewItem(withIdentifier: tabID)
        configureKeyViewLoop()

        if !commandFilter.isEmpty {
            keyboardController.focusCommandFilter(commandFilter)
        } else if !controlID.isEmpty, let targetView = focusTargets[controlID] ?? controls[controlID] {
            targetView.scrollToVisible(targetView.bounds)
            window?.makeFirstResponder(targetView)
        }
        status.stringValue = String(localized: "Changes are saved immediately.", comment: "Settings saved status.")
    }

    private func captionRow(_ text: String) -> NSView {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.widthAnchor.constraint(lessThanOrEqualToConstant: 690).isActive = true
        return label
    }

    private func fontPickerRow(_ title: String, id: String, tabID: String, tabTitle: String, keywords: String, value: String) -> NSView {
        let picker = FontPickerControl()
        picker.stringValue = value
        picker.setControlAccessibility(identifier: "settings-\(id.replacingOccurrences(of: ".", with: "-"))", label: title)
        picker.onChange = { [weak self] fontName in
            self?.commitFontName(fontName, forID: id)
        }
        fontPickers[id] = picker
        focusTargets[id] = picker.focusableControls.first ?? picker
        searchEntries.append(SearchEntry(title: title, tabID: tabID, tabTitle: tabTitle, keywords: keywords, actionKind: .jump(tabID: tabID, controlID: id, commandFilter: nil)))
        return row(title, view: picker)
    }

    private func fontSizeRow(_ title: String, id: String, tabID: String, tabTitle: String, keywords: String, value: Double, min: Double, max: Double) -> NSView {
        let control = FontSizeControl(value: value, min: min, max: max)
        control.setControlAccessibility(identifier: "settings-\(id.replacingOccurrences(of: ".", with: "-"))", label: title)
        control.onChange = { [weak self] size in
            self?.commitFontSize(size, forID: id)
        }
        fontSizeControls[id] = control
        focusTargets[id] = control.focusableControls.first ?? control
        searchEntries.append(SearchEntry(title: title, tabID: tabID, tabTitle: tabTitle, keywords: keywords, actionKind: .jump(tabID: tabID, controlID: id, commandFilter: nil)))
        return row(title, view: control)
    }

    private func customDateFormatRow(for panels: PanelSettings, tabID: String, tabTitle: String) -> NSView {
        let field = NSTextField(string: panels.customDateFormat)
        field.placeholderString = String(localized: "yyyy-MM-dd HH:mm:ss", comment: "Custom date format pattern placeholder.")
        field.identifier = NSUserInterfaceItemIdentifier("panels.customDateFormat")
        field.setAccessibilityIdentifier("settings-panels-customDateFormat")
        field.setAccessibilityLabel(String(localized: "Custom date pattern", comment: "Accessibility label for custom panel date format pattern field."))
        field.delegate = self
        field.target = self
        field.action = #selector(valueChanged(_:))
        field.widthAnchor.constraint(equalToConstant: 210).isActive = true
        controls["panels.customDateFormat"] = field
        focusTargets["panels.customDateFormat"] = field

        let preview = NSTextField(labelWithString: formattedDatePreviewText(for: panels))
        preview.textColor = .secondaryLabelColor
        preview.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        preview.lineBreakMode = .byTruncatingTail
        preview.setAccessibilityIdentifier("settings-panels-datePreview")
        datePreviewLabel = preview

        let container = NSStackView(views: [field, preview])
        container.orientation = .horizontal
        container.alignment = .centerY
        container.spacing = 10
        let title = String(localized: "Custom date pattern", comment: "Settings label for user-defined panel date pattern.")
        searchEntries.append(SearchEntry(title: title, tabID: tabID, tabTitle: tabTitle, keywords: "date format pattern custom preview yyyy MM dd", actionKind: .jump(tabID: tabID, controlID: "panels.customDateFormat", commandFilter: nil)))
        return row(title, view: container)
    }

    private func formattedDatePreviewText(for panels: PanelSettings, patternOverride: String? = nil) -> String {
        let sample = PanelDateFormatting.previewString(
            for: panels.dateFormat,
            customPattern: patternOverride ?? panels.customDateFormat
        )
        return String(localized: "Example: \(sample)", comment: "Live formatted date example shown beside date format setting.")
    }

    private func textRow(_ title: String, id: String, tabID: String, tabTitle: String, keywords: String, value: String, placeholder: String) -> NSView {
        let field = NSTextField(string: value)
        field.placeholderString = placeholder
        field.identifier = NSUserInterfaceItemIdentifier(id)
        field.setAccessibilityIdentifier("settings-\(id.replacingOccurrences(of: ".", with: "-"))")
        field.setAccessibilityLabel(title)
        field.delegate = self
        field.target = self
        field.action = #selector(valueChanged(_:))
        controls[id] = field
        focusTargets[id] = field
        searchEntries.append(SearchEntry(title: title, tabID: tabID, tabTitle: tabTitle, keywords: keywords, actionKind: .jump(tabID: tabID, controlID: id, commandFilter: nil)))
        return row(title, view: field)
    }

    private func numberRow(_ title: String, id: String, tabID: String, tabTitle: String, keywords: String, value: Double, min: Double, max: Double) -> NSView {
        let field = NSTextField()
        field.formatter = Self.numberFormatter
        field.doubleValue = value
        field.placeholderString = "\(Int(min))–\(Int(max))"
        field.identifier = NSUserInterfaceItemIdentifier(id)
        field.setAccessibilityIdentifier("settings-\(id.replacingOccurrences(of: ".", with: "-"))")
        field.setAccessibilityLabel(title)
        field.delegate = self
        field.target = self
        field.action = #selector(valueChanged(_:))
        controls[id] = field
        focusTargets[id] = field
        searchEntries.append(SearchEntry(title: title, tabID: tabID, tabTitle: tabTitle, keywords: keywords, actionKind: .jump(tabID: tabID, controlID: id, commandFilter: nil)))
        return row(title, view: field)
    }

    private func checkbox(_ title: String, id: String, tabID: String, tabTitle: String, keywords: String, value: Bool) -> NSView {
        let button = NSButton(checkboxWithTitle: title, target: self, action: #selector(valueChanged(_:)))
        button.state = value ? .on : .off
        button.identifier = NSUserInterfaceItemIdentifier(id)
        button.setAccessibilityIdentifier("settings-\(id.replacingOccurrences(of: ".", with: "-"))")
        controls[id] = button
        focusTargets[id] = button
        searchEntries.append(SearchEntry(title: title, tabID: tabID, tabTitle: tabTitle, keywords: keywords, actionKind: .checkbox(id: id)))
        return button
    }

    private func choiceRow(_ title: String, id: String, tabID: String, tabTitle: String, keywords: String, titles: [String], selected: Int) -> NSView {
        let choice = NSPopUpButton()
        choice.addItems(withTitles: titles)
        choice.selectItem(at: safeIndex(selected, count: max(1, titles.count)))
        choice.identifier = NSUserInterfaceItemIdentifier(id)
        choice.setAccessibilityIdentifier("settings-\(id.replacingOccurrences(of: ".", with: "-"))")
        choice.setAccessibilityLabel(title)
        choice.target = self
        choice.action = #selector(valueChanged(_:))
        controls[id] = choice
        focusTargets[id] = choice
        searchEntries.append(SearchEntry(title: title, tabID: tabID, tabTitle: tabTitle, keywords: keywords, actionKind: .choice(id: id, titles: titles)))
        return row(title, view: choice)
    }

    private func workspaceThemeRow(tabID: String, tabTitle: String) -> NSView {
        let choice = NSPopUpButton()
        let title = String(localized: "Theme")
        choice.setAccessibilityIdentifier("settings-panels-theme")
        choice.setAccessibilityLabel(title)
        choice.target = self
        choice.action = #selector(chooseWorkspaceTheme(_:))
        controls["panels.theme"] = choice
        focusTargets["panels.theme"] = choice
        searchEntries.append(SearchEntry(title: title, tabID: tabID, tabTitle: tabTitle, keywords: "theme colors dark light glass nord dracula solarized preset", actionKind: .jump(tabID: tabID, controlID: "panels.theme", commandFilter: nil)))
        return row(title, view: choice)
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
        let panels = settings.effectivePanels
        if let choice = controls["panels.theme"] as? NSPopUpButton {
            choice.menu?.items = panels.workspaceThemeMenuItems()
            if let selected = choice.itemArray.first(where: {
                $0.representedObject as? WorkspaceThemeSelection == panels.themeSelection
            }) { choice.select(selected) }
        }
        let isCustom = panels.selectedCustomTheme != nil
        editThemeButton.isEnabled = isCustom
        removeThemeButton.isEnabled = isCustom
    }

    @objc private func chooseWorkspaceTheme(_ choice: NSPopUpButton) {
        WorkspaceThemeEditor.dismissSharedColorPanel()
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
        let draft = CustomWorkspaceTheme(
            name: "",
            base: panels.theme,
            colors: current?.colors ?? .init(),
            fontName: current?.fontName ?? panels.fontName,
            fontSize: current?.fontSize ?? panels.fontSize,
            fontWeight: current?.fontWeight ?? panels.fontWeight,
            fontItalic: current?.fontItalic ?? panels.fontItalic
        )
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
        editor.onPreviewChange = { [weak self] previewDraft in
            guard let self else { return }
            var previewPanels = self.settings.settings.panels
            previewPanels.saveCustomTheme(previewDraft)
            previewPanels.selectTheme(.custom(previewDraft.id))
            self.settings.setPreviewPanels(previewPanels)
        }
        editor.onCancelPreview = { [weak self] in
            self?.settings.setPreviewPanels(nil)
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

    private func buttonRow(_ title: String, action: Selector, identifier: String, tabID: String, tabTitle: String, keywords: String) -> NSView {
        let button = NSButton(title: title, target: self, action: action)
        button.identifier = NSUserInterfaceItemIdentifier(identifier)
        button.setAccessibilityIdentifier(identifier)
        actionButtons.append(button)
        focusTargets[identifier] = button
        searchEntries.append(SearchEntry(title: title, tabID: tabID, tabTitle: tabTitle, keywords: keywords, actionKind: .jump(tabID: tabID, controlID: identifier, commandFilter: nil)))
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

    private func row(_ title: String, view: NSView) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.widthAnchor.constraint(equalToConstant: 280).isActive = true
        if !(view is FontPickerControl || view is FontSizeControl || view is NSStackView) {
            view.widthAnchor.constraint(equalToConstant: 380).isActive = true
        }
        let row = NSStackView(views: [label, view])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        return row
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        if field.identifier?.rawValue == "panels.customDateFormat" {
            var previewPanels = settings.effectivePanels
            previewPanels.dateFormat = .custom
            datePreviewLabel?.stringValue = formattedDatePreviewText(for: previewPanels, patternOverride: field.stringValue)
        }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        if field === searchField { return }
        commit(field)
    }

    @objc private func valueChanged(_ sender: NSControl) { commit(sender) }

    private func commitFontName(_ fontName: String, forID id: String) {
        WorkspaceThemeEditor.dismissSharedColorPanel()
        var updated = settings.settings
        switch id {
        case "panels.fontName":
            updated.panels.fontName = fontName
            if var preset = updated.panels.selectedCustomTheme {
                preset.fontName = fontName
                updated.panels.saveCustomTheme(preset)
            }
        case "panels.uiFontName":
            updated.panels.uiFontName = fontName
        default:
            return
        }
        persist(updated, changedKeys: [.panels])
    }

    private func commitFontSize(_ size: Double, forID id: String) {
        WorkspaceThemeEditor.dismissSharedColorPanel()
        var updated = settings.settings
        switch id {
        case "panels.fontSize":
            guard (8...32).contains(size) else { return }
            updated.panels.fontSize = size
            if var preset = updated.panels.selectedCustomTheme {
                preset.fontSize = size
                updated.panels.saveCustomTheme(preset)
            }
        case "panels.uiFontSize":
            guard (9...24).contains(size) else { return }
            updated.panels.uiFontSize = size
        default:
            return
        }
        persist(updated, changedKeys: [.panels])
    }

    private func persist(_ updated: ApplicationSettings, changedKeys: Set<SettingsChangedKey>) {
        do {
            _ = try settings.replace(with: updated, changedKeys: changedKeys)
            status.stringValue = String(localized: "Changes are saved immediately.", comment: "Settings saved status.")
        } catch {
            showError(error.localizedDescription)
        }
    }

    private func commit(_ sender: NSControl) {
        WorkspaceThemeEditor.dismissSharedColorPanel()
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
        case "general.analyticsEnabled":
            updated.general.analyticsEnabled = isOn
            changed = [.analytics]
        case "general.analyticsRetention":
            updated.general.analyticsRetention = AnalyticsRetention.allCases[safeIndex(selectedIndex, count: AnalyticsRetention.allCases.count)]
            changed = [.analytics]
        case "general.automaticallyCheckForUpdates":
            updated.general.automaticallyCheckForUpdates = isOn
            changed = [.updates]
        case "panels.fontWeight":
            let weight = FontWeightOption.allCases[safeIndex(selectedIndex, count: FontWeightOption.allCases.count)]
            updated.panels.fontWeight = weight
            if var preset = updated.panels.selectedCustomTheme {
                preset.fontWeight = weight
                updated.panels.saveCustomTheme(preset)
            }
            changed = [.panels]
        case "panels.fontItalic":
            updated.panels.fontItalic = isOn
            if var preset = updated.panels.selectedCustomTheme {
                preset.fontItalic = isOn
                updated.panels.saveCustomTheme(preset)
            }
            changed = [.panels]
        case "panels.uiFontWeight":
            updated.panels.uiFontWeight = FontWeightOption.allCases[safeIndex(selectedIndex, count: FontWeightOption.allCases.count)]
            changed = [.panels]
        case "panels.uiFontItalic":
            updated.panels.uiFontItalic = isOn
            changed = [.panels]
        case "panels.rowDensity":
            updated.panels.rowDensity = [.compact, .regular, .comfortable][safeIndex(selectedIndex, count: 3)]
            changed = [.panels]
        case "panels.appIcon":
            updated.panels.appIcon = AppIconStyle.allCases[safeIndex(selectedIndex, count: AppIconStyle.allCases.count)]
            changed = [.panels]
        case "panels.toolbarDisplayMode":
            updated.panels.toolbarDisplayMode = [ToolbarDisplayModeOption.iconAndLabel, .iconOnly, .hidden][safeIndex(selectedIndex, count: 3)]
            changed = [.panels]
        case "panels.toolbarSize":
            updated.panels.toolbarSize = ToolbarSizeOption.allCases[safeIndex(selectedIndex, count: ToolbarSizeOption.allCases.count)]
            changed = [.panels]
        case "panels.showFunctionBar":
            updated.panels.showFunctionBar = isOn
            changed = [.panels]
        case "panels.functionBarSize":
            updated.panels.functionBarSize = FunctionBarSizeOption.allCases[safeIndex(selectedIndex, count: FunctionBarSizeOption.allCases.count)]
            changed = [.panels]
        case "panels.showCommandLine":
            updated.panels.showCommandLine = isOn
            changed = [.panels]
        case "panels.dateFormat":
            updated.panels.dateFormat = PanelDateFormat.allCases[safeIndex(selectedIndex, count: PanelDateFormat.allCases.count)]
            changed = [.panels]
        case "panels.customDateFormat":
            let pattern = PanelDateFormatting.sanitizedCustomPattern((sender as? NSTextField)?.stringValue ?? "")
            updated.panels.customDateFormat = pattern
            updated.panels.dateFormat = .custom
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
        persist(updated, changedKeys: changed)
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
        let panels = settings.effectivePanels
        fontPickers["panels.fontName"]?.stringValue = activePanelFontName(from: panels)
        fontSizeControls["panels.fontSize"]?.doubleValue = activePanelFontSize(from: panels)
        fontPickers["panels.uiFontName"]?.stringValue = panels.uiFontName
        fontSizeControls["panels.uiFontSize"]?.doubleValue = panels.uiFontSize
        refreshDateFormatPopup(for: panels)
        datePreviewLabel?.stringValue = formattedDatePreviewText(for: panels)

        for (id, control) in controls {
            switch id {
            case "general.startupLeft": (control as? NSTextField)?.stringValue = locationString(value.general.startupLeft)
            case "general.startupRight": (control as? NSTextField)?.stringValue = locationString(value.general.startupRight)
            case "general.showHiddenFiles": (control as? NSButton)?.state = value.general.showHiddenFiles ? .on : .off
            case "general.confirmDestructiveOperations": (control as? NSButton)?.state = value.general.confirmDestructiveOperations ? .on : .off
            case "general.quickSearchMode": (control as? NSPopUpButton)?.selectItem(at: value.general.quickSearchMode == .typeToFilter ? 0 : 1)
            case "general.analyticsEnabled": (control as? NSButton)?.state = value.general.analyticsEnabled ? .on : .off
            case "general.analyticsRetention":
                (control as? NSPopUpButton)?.selectItem(at: AnalyticsRetention.allCases.firstIndex(of: value.general.analyticsRetention) ?? 1)
            case "general.automaticallyCheckForUpdates": (control as? NSButton)?.state = value.general.automaticallyCheckForUpdates ? .on : .off
            case "panels.fontWeight": (control as? NSPopUpButton)?.selectItem(at: weightIndex(activePanelFontWeight(from: panels)))
            case "panels.fontItalic": (control as? NSButton)?.state = activePanelFontItalic(from: panels) ? .on : .off
            case "panels.uiFontWeight": (control as? NSPopUpButton)?.selectItem(at: weightIndex(panels.uiFontWeight))
            case "panels.uiFontItalic": (control as? NSButton)?.state = panels.uiFontItalic ? .on : .off
            case "panels.rowDensity": (control as? NSPopUpButton)?.selectItem(at: densityIndex(panels.rowDensity))
            case "panels.appIcon": (control as? NSPopUpButton)?.selectItem(at: appIconIndex(panels.appIcon))
            case "panels.toolbarDisplayMode": (control as? NSPopUpButton)?.selectItem(at: toolbarDisplayIndex(panels.toolbarDisplayMode))
            case "panels.toolbarSize": (control as? NSPopUpButton)?.selectItem(at: toolbarSizeIndex(panels.toolbarSize))
            case "panels.showFunctionBar": (control as? NSButton)?.state = panels.showFunctionBar ? .on : .off
            case "panels.functionBarSize": (control as? NSPopUpButton)?.selectItem(at: functionBarSizeIndex(panels.functionBarSize))
            case "panels.showCommandLine": (control as? NSButton)?.state = panels.showCommandLine ? .on : .off
            case "panels.dateFormat": (control as? NSPopUpButton)?.selectItem(at: dateFormatIndex(panels.dateFormat))
            case "panels.customDateFormat":
                if let field = control as? NSTextField, field.currentEditor() == nil {
                    field.stringValue = panels.customDateFormat
                }
            case "panels.sizeFormat": (control as? NSPopUpButton)?.selectItem(at: sizeIndex(panels.sizeFormat))
            case "panels.iconsEnabled": (control as? NSButton)?.state = panels.iconsEnabled ? .on : .off
            case "panels.directoriesFirst": (control as? NSButton)?.state = panels.directoriesFirst ? .on : .off
            case "panels.sortCaseSensitive": (control as? NSButton)?.state = panels.sortCaseSensitive ? .on : .off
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
        syncInlineSearchControls()
    }

    private func syncInlineSearchControls() {
        for binding in inlineBindings {
            if let inlineCheck = binding.searchControl as? NSButton,
               let source = controls[binding.targetID] as? NSButton {
                inlineCheck.state = source.state
            } else if let inlineChoice = binding.searchControl as? NSPopUpButton,
                      let source = controls[binding.targetID] as? NSPopUpButton {
                inlineChoice.selectItem(at: source.indexOfSelectedItem)
            }
        }
    }

    private func refreshDateFormatPopup(for panels: PanelSettings) {
        guard let popup = controls["panels.dateFormat"] as? NSPopUpButton else { return }
        let titles = dateFormatTitles(for: panels)
        for (index, title) in titles.enumerated() where index < popup.numberOfItems {
            popup.item(at: index)?.title = title
        }
        popup.selectItem(at: dateFormatIndex(panels.dateFormat))
    }

    private func activePanelFontName(from panels: PanelSettings) -> String {
        panels.selectedCustomTheme?.fontName ?? panels.fontName
    }

    private func activePanelFontSize(from panels: PanelSettings) -> Double {
        panels.selectedCustomTheme?.fontSize ?? panels.fontSize
    }

    private func activePanelFontWeight(from panels: PanelSettings) -> FontWeightOption {
        panels.selectedCustomTheme?.fontWeight ?? panels.fontWeight
    }

    private func activePanelFontItalic(from panels: PanelSettings) -> Bool {
        panels.selectedCustomTheme?.fontItalic ?? panels.fontItalic
    }

    private func dateFormatTitles(for panels: PanelSettings) -> [String] {
        PanelDateFormat.allCases.map { format in
            let sample = PanelDateFormatting.previewString(for: format, customPattern: panels.customDateFormat)
            return switch format {
            case .locale: String(localized: "Locale Default (\(sample))", comment: "Panel date format option with live sample.")
            case .iso8601: String(localized: "ISO 8601 (\(sample))", comment: "Panel date format option with live sample.")
            case .european: String(localized: "European (\(sample))", comment: "Panel date format option with live sample.")
            case .us: String(localized: "US (\(sample))", comment: "Panel date format option with live sample.")
            case .shortDateOnly: String(localized: "Short Date (\(sample))", comment: "Panel date format option with live sample.")
            case .relative: String(localized: "Relative (\(sample))", comment: "Panel date format option with live sample.")
            case .custom: String(localized: "Custom (\(sample))", comment: "Panel date format option with live sample.")
            }
        }
    }

    @objc private func checkForUpdates(_ sender: Any?) {
        onCheckForUpdates?()
    }

    @objc private func openHelp(_ sender: Any?) {
        let activeTabID = tabs.selectedTabViewItem?.identifier as? String
        onOpenHelp?(HelpCatalog.topicForSettingsTab(activeTabID))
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

    private func safeIndex(_ index: Int, count: Int) -> Int { min(max(index, 0), count - 1) }
    private func appIconIndex(_ value: AppIconStyle) -> Int { AppIconStyle.allCases.firstIndex(of: value) ?? 0 }
    private func densityIndex(_ value: RowDensity) -> Int { [.compact, .regular, .comfortable].firstIndex(of: value) ?? 1 }
    private func sizeIndex(_ value: FileSizeFormat) -> Int { [.bytes, .kilobytes, .megabytes, .dynamic].firstIndex(of: value) ?? 3 }
    private func logIndex(_ value: ApplicationLogLevel) -> Int { [.errors, .warnings, .information, .debug].firstIndex(of: value) ?? 1 }
    private func weightIndex(_ value: FontWeightOption) -> Int { FontWeightOption.allCases.firstIndex(of: value) ?? 1 }
    private func dateFormatIndex(_ value: PanelDateFormat) -> Int { PanelDateFormat.allCases.firstIndex(of: value) ?? 0 }
    private func toolbarDisplayIndex(_ value: ToolbarDisplayModeOption) -> Int {
        [.iconAndLabel, .iconOnly, .hidden].firstIndex(of: value) ?? 1
    }
    private func toolbarSizeIndex(_ value: ToolbarSizeOption) -> Int { ToolbarSizeOption.allCases.firstIndex(of: value) ?? 1 }
    private func functionBarSizeIndex(_ value: FunctionBarSizeOption) -> Int { FunctionBarSizeOption.allCases.firstIndex(of: value) ?? 1 }

    private static let numberFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 2
        return formatter
    }()
}

@MainActor
private final class SettingsSearchBadgeView: NSView {
    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.cornerRadius = 4
            layer?.borderWidth = 0.5
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.11).cgColor
            layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor
        }
    }
}
