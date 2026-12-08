import AppKit
import WscommanderCore

@MainActor
final class HelpWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private let commandRegistry: CommandRegistry
    private let bindingsProvider: (CommandID) -> [KeyBinding]
    private let onOpenURL: (URL) -> Void

    private var currentQuery = ""
    private var filteredResults: [HelpSearchResult] = []
    private var selectedID: HelpTopicID = .gettingStarted

    private let searchField = NSSearchField()
    private let onlineDocsButton = NSButton(title: "", target: nil, action: nil)
    private let reportIssueButton = NSButton(title: "", target: nil, action: nil)
    private let topicsTable = NSTableView()
    private let contentTextView = NSTextView()
    private let statusLabel = NSTextField(labelWithString: "")

    var selectedTopicID: HelpTopicID? {
        guard !filteredResults.isEmpty else { return nil }
        return selectedID
    }

    var visibleTopicIDs: [HelpTopicID] {
        filteredResults.map(\.topic.id)
    }

    var renderedPlainText: String {
        contentTextView.string
    }

    init(
        commandRegistry: CommandRegistry,
        bindingsProvider: @escaping (CommandID) -> [KeyBinding],
        onOpenURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }
    ) {
        self.commandRegistry = commandRegistry
        self.bindingsProvider = bindingsProvider
        self.onOpenURL = onOpenURL

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 580),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = String(localized: "WS Commander Help", comment: "Help window title.")
        window.minSize = NSSize(width: 640, height: 440)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self

        buildUI(in: window)
        applySearchQuery("")
        selectTopic(.gettingStarted)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func selectTopic(_ id: HelpTopicID) {
        if !filteredResults.contains(where: { $0.topic.id == id }) {
            currentQuery = ""
            searchField.stringValue = ""
            filteredResults = HelpCatalog.search(query: "")
            topicsTable.reloadData()
            updateStatusLabel()
        }
        selectedID = id
        if let row = filteredResults.firstIndex(where: { $0.topic.id == id }) {
            topicsTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            topicsTable.scrollRowToVisible(row)
        }
        renderCurrentTopic()
    }

    func applySearchQuery(_ query: String) {
        currentQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if searchField.stringValue != query {
            searchField.stringValue = query
        }
        var results = HelpCatalog.search(query: currentQuery)
        if !currentQuery.isEmpty,
           !results.contains(where: { $0.topic.id == .keyboardShortcuts }),
           !matchingShortcutEntries(for: currentQuery).isEmpty {
            results.append(HelpSearchResult(
                topic: HelpCatalog.topic(for: .keyboardShortcuts),
                score: 10,
                matchedSnippet: nil
            ))
        }
        filteredResults = results
        topicsTable.reloadData()
        updateStatusLabel()

        if let keepRow = filteredResults.firstIndex(where: { $0.topic.id == selectedID }) {
            topicsTable.selectRowIndexes(IndexSet(integer: keepRow), byExtendingSelection: false)
        } else if let first = filteredResults.first {
            selectedID = first.topic.id
            topicsTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
        renderCurrentTopic()
    }

    override func cancelOperation(_ sender: Any?) {
        if !currentQuery.isEmpty {
            applySearchQuery("")
        } else {
            close()
        }
    }

    @objc private func searchChanged(_ sender: NSSearchField) {
        applySearchQuery(sender.stringValue)
    }

    @objc private func openOnlineDocs(_ sender: Any?) {
        onOpenURL(HelpLinks.documentationURL)
    }

    @objc private func openReportIssue(_ sender: Any?) {
        onOpenURL(HelpLinks.reportIssueURL)
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        filteredResults.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard filteredResults.indices.contains(row) else { return nil }
        let topic = filteredResults[row].topic
        let identifier = NSUserInterfaceItemIdentifier("HelpTopicCell")
        let cell: NSTableCellView
        let iconView: NSImageView
        let label: NSTextField
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView,
           let existingIcon = reused.imageView,
           let existingLabel = reused.textField {
            cell = reused
            iconView = existingIcon
            label = existingLabel
        } else {
            cell = NSTableCellView()
            cell.identifier = identifier

            iconView = NSImageView()
            iconView.translatesAutoresizingMaskIntoConstraints = false
            iconView.imageScaling = .scaleProportionallyDown

            label = NSTextField(labelWithString: "")
            label.translatesAutoresizingMaskIntoConstraints = false
            label.lineBreakMode = .byTruncatingTail
            label.font = .systemFont(ofSize: 13)

            cell.addSubview(iconView)
            cell.addSubview(label)
            cell.imageView = iconView
            cell.textField = label

            NSLayoutConstraint.activate([
                iconView.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
                iconView.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                iconView.widthAnchor.constraint(equalToConstant: 16),
                iconView.heightAnchor.constraint(equalToConstant: 16),
                label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        iconView.image = NSImage(systemSymbolName: topic.symbolName, accessibilityDescription: nil)
        label.stringValue = Self.localizedTopicTitle(topic)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = topicsTable.selectedRow
        guard filteredResults.indices.contains(row) else { return }
        let chosen = filteredResults[row].topic.id
        guard chosen != selectedID else { return }
        selectedID = chosen
        renderCurrentTopic()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelOperation(nil)
            return true
        }
        return false
    }

    private func buildUI(in window: NSWindow) {
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false

        searchField.placeholderString = String(localized: "Search help topics and shortcuts", comment: "Placeholder in Help window search field.")
        searchField.sendsSearchStringImmediately = true
        searchField.target = self
        searchField.action = #selector(searchChanged(_:))
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.setAccessibilityIdentifier("help-search-field")
        searchField.setAccessibilityLabel(String(localized: "Search help", comment: "Accessibility label for Help window search field."))

        onlineDocsButton.title = String(localized: "Online Docs", comment: "Button opening online WS Commander documentation.")
        onlineDocsButton.bezelStyle = .rounded
        onlineDocsButton.target = self
        onlineDocsButton.action = #selector(openOnlineDocs(_:))
        onlineDocsButton.setAccessibilityIdentifier("help-online-docs-button")
        onlineDocsButton.setAccessibilityLabel(String(localized: "Online Docs", comment: "Button opening online WS Commander documentation."))

        reportIssueButton.title = String(localized: "Report Issue", comment: "Button opening GitHub Issues for reporting a bug.")
        reportIssueButton.bezelStyle = .rounded
        reportIssueButton.target = self
        reportIssueButton.action = #selector(openReportIssue(_:))
        reportIssueButton.setAccessibilityIdentifier("help-report-issue-button")
        reportIssueButton.setAccessibilityLabel(String(localized: "Report Issue", comment: "Button opening GitHub Issues for reporting a bug."))

        let headerBar = NSStackView(views: [searchField, onlineDocsButton, reportIssueButton])
        headerBar.orientation = .horizontal
        headerBar.alignment = .centerY
        headerBar.spacing = 8
        headerBar.translatesAutoresizingMaskIntoConstraints = false

        let topicColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("topic"))
        topicColumn.title = String(localized: "Help topics", comment: "Accessibility label for the Help window topic sidebar.")
        topicColumn.width = 220
        topicsTable.addTableColumn(topicColumn)
        topicsTable.headerView = nil
        topicsTable.rowHeight = 28
        topicsTable.style = .sourceList
        topicsTable.dataSource = self
        topicsTable.delegate = self
        topicsTable.setAccessibilityIdentifier("help-topics-table")
        topicsTable.setAccessibilityLabel(String(localized: "Help topics", comment: "Accessibility label for the Help window topic sidebar."))

        let sidebarScroll = NSScrollView()
        sidebarScroll.hasVerticalScroller = true
        sidebarScroll.hasHorizontalScroller = false
        sidebarScroll.drawsBackground = false
        sidebarScroll.documentView = topicsTable
        sidebarScroll.translatesAutoresizingMaskIntoConstraints = false

        contentTextView.isEditable = false
        contentTextView.isSelectable = true
        contentTextView.isRichText = true
        contentTextView.drawsBackground = true
        contentTextView.backgroundColor = .textBackgroundColor
        contentTextView.textContainerInset = NSSize(width: 24, height: 22)
        contentTextView.isVerticallyResizable = true
        contentTextView.isHorizontallyResizable = false
        contentTextView.autoresizingMask = [.width]
        contentTextView.textContainer?.widthTracksTextView = true
        contentTextView.setAccessibilityIdentifier("help-content-text")
        contentTextView.setAccessibilityLabel(String(localized: "Help topic content", comment: "Accessibility label for the Help detail text view."))

        let detailScroll = NSScrollView()
        detailScroll.hasVerticalScroller = true
        detailScroll.hasHorizontalScroller = false
        detailScroll.borderType = .bezelBorder
        detailScroll.documentView = contentTextView
        detailScroll.translatesAutoresizingMaskIntoConstraints = false

        let splitView = NSSplitView()
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.translatesAutoresizingMaskIntoConstraints = false
        splitView.addArrangedSubview(sidebarScroll)
        splitView.addArrangedSubview(detailScroll)
        splitView.setHoldingPriority(.defaultHigh, forSubviewAt: 0)
        splitView.setHoldingPriority(.defaultLow, forSubviewAt: 1)

        statusLabel.font = .systemFont(ofSize: 11.5)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.setAccessibilityIdentifier("help-status-label")

        root.addSubview(headerBar)
        root.addSubview(splitView)
        root.addSubview(statusLabel)

        NSLayoutConstraint.activate([
            headerBar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            headerBar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            headerBar.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),

            splitView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            splitView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            splitView.topAnchor.constraint(equalTo: headerBar.bottomAnchor, constant: 10),
            splitView.bottomAnchor.constraint(equalTo: statusLabel.topAnchor, constant: -8),

            sidebarScroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 200),
            sidebarScroll.widthAnchor.constraint(lessThanOrEqualToConstant: 300),
            sidebarScroll.widthAnchor.constraint(equalToConstant: 235),

            statusLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            statusLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            statusLabel.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
        ])

        window.contentView = root
        window.initialFirstResponder = searchField
        searchField.nextKeyView = topicsTable
        topicsTable.nextKeyView = onlineDocsButton
        onlineDocsButton.nextKeyView = reportIssueButton
        reportIssueButton.nextKeyView = searchField
    }

    private func updateStatusLabel() {
        let count = filteredResults.count
        if currentQuery.isEmpty {
            statusLabel.stringValue = String(localized: "Help topics: \(count)", comment: "Help window status showing total topics.")
        } else {
            statusLabel.stringValue = String(localized: "Matching help topics: \(count)", comment: "Help window status showing matching search topics.")
        }
    }

    private func renderCurrentTopic() {
        guard let storage = contentTextView.textStorage else { return }
        guard !filteredResults.isEmpty else {
            let empty = NSMutableAttributedString(
                string: String(localized: "No help topics match the current search.", comment: "Empty message shown when Help search finds no topics."),
                attributes: [
                    .font: NSFont.systemFont(ofSize: 13.5),
                    .foregroundColor: NSColor.secondaryLabelColor,
                ]
            )
            storage.setAttributedString(empty)
            return
        }

        let topic = filteredResults.first(where: { $0.topic.id == selectedID })?.topic ?? filteredResults[0].topic
        let output = NSMutableAttributedString()

        let titleParagraph = NSMutableParagraphStyle()
        titleParagraph.paragraphSpacing = 4
        output.append(NSAttributedString(string: "\(topic.title)\n", attributes: [
            .font: NSFont.systemFont(ofSize: 21, weight: .bold),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: titleParagraph,
        ]))

        let subtitleParagraph = NSMutableParagraphStyle()
        subtitleParagraph.paragraphSpacing = 14
        output.append(NSAttributedString(string: "\(topic.subtitle)\n", attributes: [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: subtitleParagraph,
        ]))

        let headingParagraph = NSMutableParagraphStyle()
        headingParagraph.paragraphSpacingBefore = 8
        headingParagraph.paragraphSpacing = 4

        let bodyParagraph = NSMutableParagraphStyle()
        bodyParagraph.lineSpacing = 3
        bodyParagraph.paragraphSpacing = 8

        let bulletParagraph = NSMutableParagraphStyle()
        bulletParagraph.headIndent = 16
        bulletParagraph.firstLineHeadIndent = 4
        bulletParagraph.lineSpacing = 2.5
        bulletParagraph.paragraphSpacing = 4

        let codeParagraph = NSMutableParagraphStyle()
        codeParagraph.headIndent = 12
        codeParagraph.firstLineHeadIndent = 12
        codeParagraph.paragraphSpacing = 10
        codeParagraph.lineSpacing = 2

        for section in topic.sections {
            output.append(NSAttributedString(string: "\(section.heading)\n", attributes: [
                .font: NSFont.systemFont(ofSize: 15, weight: .semibold),
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: headingParagraph,
            ]))

            output.append(NSAttributedString(string: "\(section.body)\n", attributes: [
                .font: NSFont.systemFont(ofSize: 13),
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: bodyParagraph,
            ]))

            for bullet in section.bullets {
                output.append(NSAttributedString(string: "•  \(bullet)\n", attributes: [
                    .font: NSFont.systemFont(ofSize: 12.5),
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .paragraphStyle: bulletParagraph,
                ]))
            }

            if let code = section.codeSnippet, !code.isEmpty {
                output.append(NSAttributedString(string: "\(code)\n", attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                    .foregroundColor: NSColor.labelColor,
                    .backgroundColor: NSColor.quaternaryLabelColor.withAlphaComponent(0.18),
                    .paragraphStyle: codeParagraph,
                ]))
            }
        }

        if topic.id == .keyboardShortcuts {
            appendLiveShortcutsSection(to: output, headingParagraph: headingParagraph, bodyParagraph: bodyParagraph)
        }

        storage.setAttributedString(output)
        contentTextView.scrollToBeginningOfDocument(nil)
    }

    private func appendLiveShortcutsSection(
        to output: NSMutableAttributedString,
        headingParagraph: NSParagraphStyle,
        bodyParagraph: NSParagraphStyle
    ) {
        let grouped = matchingShortcutEntries(for: currentQuery)
        if grouped.isEmpty {
            output.append(NSAttributedString(
                string: String(localized: "No active keyboard shortcuts match this filter.", comment: "Shown in Help when no shortcuts match the active search query."),
                attributes: [
                    .font: NSFont.systemFont(ofSize: 12.5),
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .paragraphStyle: bodyParagraph,
                ]
            ))
            return
        }

        let tabStop = NSTextTab(textAlignment: .left, location: 250, options: [:])
        let rowParagraph = NSMutableParagraphStyle()
        rowParagraph.tabStops = [tabStop]
        rowParagraph.headIndent = 250
        rowParagraph.paragraphSpacing = 4

        for (category, entries) in grouped {
            output.append(NSAttributedString(string: "\(Self.localizedCategoryTitle(category))\n", attributes: [
                .font: NSFont.systemFont(ofSize: 14, weight: .semibold),
                .foregroundColor: NSColor.controlAccentColor,
                .paragraphStyle: headingParagraph,
            ]))

            for entry in entries {
                output.append(NSAttributedString(string: "\(entry.title)\t", attributes: [
                    .font: NSFont.systemFont(ofSize: 12.5),
                    .foregroundColor: NSColor.labelColor,
                    .paragraphStyle: rowParagraph,
                ]))
                output.append(NSAttributedString(string: "\(entry.shortcutText)\n", attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .medium),
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .paragraphStyle: rowParagraph,
                ]))
            }
        }
    }

    private struct ShortcutEntry {
        let title: String
        let id: String
        let shortcutText: String
    }

    private func matchingShortcutEntries(for query: String) -> [(CommandCategory, [ShortcutEntry])] {
        let tokens = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)

        var grouped: [CommandCategory: [ShortcutEntry]] = [:]
        for definition in commandRegistry.commands where !definition.isMenuGroup && !definition.isDynamicMenuEntry {
            let bindings = bindingsProvider(definition.id)
            guard !bindings.isEmpty else { continue }
            let shortcutText = bindings.map(Self.formatBinding).joined(separator: "  ·  ")
            let localizedTitle = String(localized: String.LocalizationValue(definition.titleKey), comment: "Command title shown in Help shortcuts reference.")
            if !tokens.isEmpty {
                let haystack = "\(localizedTitle) \(definition.titleKey) \(definition.id.rawValue) \(shortcutText)"
                    .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                guard tokens.allSatisfy({ haystack.contains($0) }) else { continue }
            }
            grouped[definition.category, default: []].append(
                ShortcutEntry(title: localizedTitle, id: definition.id.rawValue, shortcutText: shortcutText)
            )
        }

        return CommandCategory.allCases.compactMap { category in
            guard let items = grouped[category], !items.isEmpty else { return nil }
            return (category, items)
        }
    }

    private static func localizedTopicTitle(_ topic: HelpTopic) -> String {
        switch topic.id {
        case .gettingStarted:
            String(localized: "Getting Started", comment: "Help sidebar topic title.")
        case .navigationSelection:
            String(localized: "Navigation & Selection", comment: "Help sidebar topic title.")
        case .viewerEditor:
            String(localized: "Viewer (F3) & Editor (F4)", comment: "Help sidebar topic title.")
        case .transfersQueue:
            String(localized: "Transfers & Direct Copy", comment: "Help sidebar topic title.")
        case .archivesNetwork:
            String(localized: "Archives & Network", comment: "Help sidebar topic title.")
        case .searchUtilities:
            String(localized: "Search, Rename & Utilities", comment: "Help sidebar topic title.")
        case .maintenance:
            String(localized: "Uninstaller & Safe Cleaner", comment: "Help sidebar topic title.")
        case .automationMcp:
            String(localized: "CLI, MCP & Agent Guard", comment: "Help sidebar topic title.")
        case .keyboardShortcuts:
            String(localized: "Keyboard Shortcuts", comment: "Help sidebar topic title.")
        case .troubleshooting:
            String(localized: "Troubleshooting & GitHub", comment: "Help sidebar topic title.")
        }
    }

    private static func localizedCategoryTitle(_ category: CommandCategory) -> String {
        switch category {
        case .file: String(localized: "File Operations", comment: "Keyboard shortcut category heading.")
        case .navigation: String(localized: "Navigation", comment: "Keyboard shortcut category heading.")
        case .pane: String(localized: "Panes & Tabs", comment: "Keyboard shortcut category heading.")
        case .view: String(localized: "View & Preview", comment: "Keyboard shortcut category heading.")
        case .operations: String(localized: "Operations", comment: "Keyboard shortcut category heading.")
        case .search: String(localized: "Search", comment: "Keyboard shortcut category heading.")
        case .remote: String(localized: "Network & Remote", comment: "Keyboard shortcut category heading.")
        case .edit: String(localized: "Edit & Clipboard", comment: "Keyboard shortcut category heading.")
        case .mark: String(localized: "Mark & Selection", comment: "Keyboard shortcut category heading.")
        case .utilities: String(localized: "Utilities", comment: "Keyboard shortcut category heading.")
        case .window: String(localized: "Window & Help", comment: "Keyboard shortcut category heading.")
        case .settings: String(localized: "Settings & Palette", comment: "Keyboard shortcut category heading.")
        case .lister: String(localized: "Lister (F3)", comment: "Keyboard shortcut category heading.")
        }
    }

    private static func formatBinding(_ binding: KeyBinding) -> String {
        var prefix = ""
        if binding.modifiers.contains(.control) { prefix += "⌃" }
        if binding.modifiers.contains(.option) { prefix += "⌥" }
        if binding.modifiers.contains(.shift) { prefix += "⇧" }
        if binding.modifiers.contains(.command) { prefix += "⌘" }
        if binding.modifiers.contains(.function) { prefix += "fn " }

        let keyName: String
        switch binding.key {
        case .character(let value): keyName = value.uppercased()
        case .function(let number): keyName = "F\(number)"
        case .keypadDigit(let number): keyName = "Num \(number)"
        case .keypadPlus: keyName = "Num +"
        case .keypadMinus: keyName = "Num −"
        case .keypadMultiply: keyName = "Num *"
        case .insert: keyName = "Insert"
        case .help: keyName = "Help"
        case .returnKey: keyName = "Return"
        case .keypadEnter: keyName = "Enter"
        case .deleteBackward: keyName = "⌫"
        case .forwardDelete: keyName = "⌦"
        case .space: keyName = "Space"
        case .tab: keyName = "Tab"
        case .escape: keyName = "Esc"
        case .arrow(.left): keyName = "←"
        case .arrow(.right): keyName = "→"
        case .arrow(.up): keyName = "↑"
        case .arrow(.down): keyName = "↓"
        case .pageUp: keyName = "PgUp"
        case .pageDown: keyName = "PgDn"
        }
        return "\(prefix)\(keyName)"
    }
}
