import AppKit
import CoreServices
import os
import WscommanderCore

private struct SearchResultMetadata: Sendable {
    let size: Int64?
    let modifiedAt: Date?
}

private struct SearchDisplayResult: Sendable {
    let result: DirectorySearchResult
    let size: Int64?
    let modifiedAt: Date?

    var url: URL { result.url }
}

private struct SpotlightSearchResults: Sendable {
    let report: DirectorySearchReport
    let metadata: [URL: SearchResultMetadata]
    let hits: [SearchPaneHit]
}

struct SearchReadinessSnapshot {
    let completedGeneration: UInt64
    let resultCount: Int
    let status: String
    let isSearching: Bool
}
@MainActor
final class SearchWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private var root: URL
    private var selectedRoots: [URL] = []
    private let queryField = NSSearchField()
    private let modeChoice = NSSegmentedControl(labels: [String(localized: "Complete", comment: "Complete filesystem search mode."), String(localized: "Indexed", comment: "Spotlight indexed search mode.")], trackingMode: .selectOne, target: nil, action: nil)
    private let commandDispatcher: CommandDispatcher
    private let table = SearchResultsTableView()
    private let rootChoice = NSPopUpButton()
    private let regexNameButton = NSButton(checkboxWithTitle: String(localized: "Regular expression name", comment: "Search option to interpret the filename pattern as a regular expression."), target: nil, action: nil)
    private let nameRegexField = NSTextField(string: "")
    private let contentField = NSTextField(string: "")
    private let contentEnabledButton = NSButton(checkboxWithTitle: String(localized: "Find text", comment: "Search option to search file contents."), target: nil, action: nil)
    private let notContainingButton = NSButton(checkboxWithTitle: String(localized: "NOT containing", comment: "Search option to find files that do not contain the text."), target: nil, action: nil)
    private let contentRegexButton = NSButton(checkboxWithTitle: String(localized: "Regular expression", comment: "Search option to interpret content query as a regular expression."), target: nil, action: nil)
    private let caseSensitiveButton = NSButton(checkboxWithTitle: String(localized: "Case sensitive", comment: "Search option to match letter case."), target: nil, action: nil)
    private let wholeWordsButton = NSButton(checkboxWithTitle: String(localized: "Whole words", comment: "Search option to match whole words only."), target: nil, action: nil)
    private let searchArchivesButton = NSButton(checkboxWithTitle: String(localized: "Search in archives", comment: "Search option to search supported archive contents."), target: nil, action: nil)
    private let encodingChoice = NSPopUpButton()
    private let depthField = NSTextField(string: "")
    private let minimumSizeField = NSTextField(string: "")
    private let maximumSizeField = NSTextField(string: "")
    private let sizeUnitChoice = NSPopUpButton()
    private let modifiedAfterField = NSTextField(string: "")
    private let modifiedBeforeField = NSTextField(string: "")
    private let notOlderField = NSTextField(string: "")
    private let ageUnitChoice = NSPopUpButton()
    private let hiddenButton = NSButton(checkboxWithTitle: String(localized: "Hidden", comment: "Search filter for hidden files."), target: nil, action: nil)
    private let symlinkButton = NSButton(checkboxWithTitle: String(localized: "Symlink", comment: "Search filter for symbolic links."), target: nil, action: nil)
    private let executableButton = NSButton(checkboxWithTitle: String(localized: "Executable", comment: "Search filter for executable files."), target: nil, action: nil)
    private let filesOnlyButton = NSButton(checkboxWithTitle: String(localized: "Files only", comment: "Search filter limiting results to files."), target: nil, action: nil)
    private let directoriesOnlyButton = NSButton(checkboxWithTitle: String(localized: "Directories only", comment: "Search filter limiting results to directories."), target: nil, action: nil)
    private let templateButton = NSButton(title: String(localized: "Save Template…", comment: "Save the current search criteria as a template."), target: nil, action: nil)
    private let loadTemplateButton = NSButton(title: String(localized: "Load Template…", comment: "Load a saved search template."), target: nil, action: nil)
    var revealHandler: ((URL) -> Void)? {
        didSet { revealButton.title = revealHandler == nil ? String(localized: "Reveal in Finder", comment: "Reveal a search result in Finder.") : String(localized: "Reveal in Pane", comment: "Reveal a search result in the active pane.") }
    }
    var feedHandler: ((SearchPaneResults) -> Bool)?
    private let feedButton = NSButton(title: String(localized: "Feed to Pane"), target: nil, action: nil)
    private var completedResults: SearchPaneResults?
    var revealArchiveHandler: ((URL, String, String) -> Void)?
    var onOpenHelp: ((HelpSectionLink) -> Void)?
    private let status = NSTextField(labelWithString: String(localized: "Enter a query to search this folder and its descendants.", comment: "Initial search status prompt."))
    private let progress = NSProgressIndicator()
    private let searchButton = NSButton(title: String(localized: "Search", comment: "Start searching for files."), target: nil, action: nil)
    private let cancelButton = NSButton(title: String(localized: "Cancel", comment: "Cancel an operation."), target: nil, action: nil)
    private let revealButton = NSButton(title: String(localized: "Reveal in Finder", comment: "Reveal a search result in Finder."), target: nil, action: nil)
    private let helpButton = NSButton()
    private var results: [SearchDisplayResult] = []
    var hasSelectedResult: Bool {
        results.indices.contains(table.clickedRow) || results.indices.contains(table.selectedRow)
    }
    private var searchTask: Task<Void, Never>?
    private var searchGeneration = UUID()
    private(set) var completedSearchGeneration: UInt64 = 0
    private(set) var isSearchInProgress = false
    var readinessSnapshot: SearchReadinessSnapshot {
        SearchReadinessSnapshot(completedGeneration: completedSearchGeneration, resultCount: results.count,
                                status: status.stringValue, isSearching: isSearchInProgress)
    }
    private var readinessObservers: [UUID: (SearchReadinessSnapshot) -> Void] = [:]

    @discardableResult
    func observeReadiness(_ observer: @escaping (SearchReadinessSnapshot) -> Void) -> UUID {
        let id = UUID()
        readinessObservers[id] = observer
        observer(readinessSnapshot)
        return id
    }

    func removeReadinessObserver(_ id: UUID) { readinessObservers.removeValue(forKey: id) }

    private func publishReadiness() {
        let snapshot = readinessSnapshot
        readinessObservers.values.forEach { $0(snapshot) }
    }
    private let progressRelay = SearchProgressRelay()
    private let signposter = OSSignposter(subsystem: "com.wscommander.app", category: "Search")

    init(root: URL, commandDispatcher: CommandDispatcher) {
        self.root = root.standardizedFileURL
        self.commandDispatcher = commandDispatcher
        let window = SearchWindow(contentRect: NSRect(x: 0, y: 0, width: 850, height: 520), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = String(localized: "Search", comment: "Search window title.")
        window.minSize = NSSize(width: 830, height: 380)
        super.init(window: window)
        window.delegate = self
        window.commandDispatcher = commandDispatcher
        table.routeCommand = { [weak commandDispatcher] event in
            commandDispatcher?.route(event, scope: .search) ?? false
        }
        commandDispatcher.register("search.openResult", handler: { [weak self] sender in
            self?.openSelectedResult(sender as? Int)
        }, validator: { [weak self] in self?.hasSelectedResult == true })
        commandDispatcher.register("search.feedToPane", handler: { [weak self] _ in
            guard let self, let completedResults else { return }
            if feedHandler?(completedResults) == true {
                self.window?.orderOut(nil)
            } else {
                status.stringValue = String(localized: "Choose a local pane for the search results.")
            }
        }, validator: { [weak self] in self?.feedButton.isEnabled == true && self?.window?.isVisible == true })
        buildInterface()
        setSearching(false)
        if let criteria = try? SearchTemplateStore.applicationSupportStore().loadLast() {
            apply(criteria)
        }
        updateModeStatus()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func setRoot(_ root: URL) {
        guard self.root != root.standardizedFileURL else { return }
        searchGeneration = UUID()
        cancelSearch()
        completedResults = nil
        feedButton.isEnabled = false
        results.removeAll()
        table.reloadData()
        self.root = root.standardizedFileURL
        status.stringValue = String(localized: "Search root: \(self.root.path)", comment: "Search status with the root folder path.")
    }

    func setSelectedRoots(_ roots: [URL]) {
        selectedRoots = roots.map(\.standardizedFileURL)
        rootChoice.item(at: 1)?.isEnabled = !selectedRoots.isEmpty
    }

    func windowWillClose(_ notification: Notification) { cancelSearch() }

    func numberOfRows(in tableView: NSTableView) -> Int { results.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let result = results[row]
        let identifier = tableColumn?.identifier ?? NSUserInterfaceItemIdentifier("name")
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
        case "name":
            if let marker = result.url.path.range(of: "!/", options: .backwards) {
                let archiveName = (String(result.url.path[..<marker.lowerBound]) as NSString).lastPathComponent
                cell.textField?.stringValue = archiveName + "!/" + String(result.url.path[marker.upperBound...])
            } else {
                cell.textField?.stringValue = result.url.lastPathComponent
            }
        case "location":
            cell.textField?.stringValue = result.url.deletingLastPathComponent().path
        case "size":
            cell.textField?.stringValue = result.size.map {
                ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
            } ?? ""
        case "date":
            cell.textField?.stringValue = result.modifiedAt?.formatted(date: .numeric, time: .shortened) ?? ""
        default:
            cell.textField?.stringValue = ""
        }
        let columnTitle = tableColumn?.title ?? String(localized: "Search result", comment: "Fallback search result column title.")
        cell.setAccessibilityLabel(String(localized: "\(columnTitle): \(cell.textField?.stringValue ?? "")", comment: "Search result cell label combining column and value."))
        return cell
    }

    private func buildInterface() {
        queryField.placeholderString = String(localized: "Name patterns (include | exclude)", comment: "Search field placeholder describing include and exclude filename patterns.")
        queryField.stringValue = "*"
        queryField.setAccessibilityIdentifier("search-query-field")
        queryField.setAccessibilityLabel(String(localized: "Name patterns", comment: "Accessibility label for filename search patterns."))
        queryField.target = self
        queryField.action = #selector(startSearch(_:))
        modeChoice.selectedSegment = 0
        modeChoice.setAccessibilityIdentifier("search-mode-choice")
        modeChoice.setAccessibilityLabel(String(localized: "Search mode", comment: "Accessibility label for selecting complete or indexed search."))
        modeChoice.target = self
        modeChoice.action = #selector(modeChanged(_:))
        rootChoice.setAccessibilityIdentifier("search-root-choice")
        rootChoice.setAccessibilityLabel(String(localized: "Search location", comment: "Accessibility label for selecting the search root."))
        rootChoice.addItems(withTitles: [
            String(localized: "Active pane", comment: "Search root selection."),
            String(localized: "Selected directories", comment: "Search root selection."),
            String(localized: "All local volumes", comment: "Search root selection.")
        ])
        rootChoice.item(at: 1)?.isEnabled = false
        contentField.setAccessibilityIdentifier("search-content-field")
        contentEnabledButton.setAccessibilityIdentifier("search-content-enabled-checkbox")
        notContainingButton.setAccessibilityIdentifier("search-content-not-containing-checkbox")
        contentField.setAccessibilityLabel(String(localized: "Text to find", comment: "Accessibility label for search content query."))
        searchArchivesButton.setAccessibilityIdentifier("search-archives-checkbox")
        encodingChoice.addItems(withTitles: ["UTF-8", "UTF-16 LE", "UTF-16 BE", String(localized: "Latin-1", comment: "Text encoding option."), "Windows-1252"])
        sizeUnitChoice.addItems(withTitles: [String(localized: "Bytes", comment: "File size unit."), "KiB", "MiB", "GiB"])
        ageUnitChoice.addItems(withTitles: [
            String(localized: "Minutes", comment: "Search time interval unit."),
            String(localized: "Hours", comment: "Search time interval unit."),
            String(localized: "Days", comment: "Search time interval unit."),
            String(localized: "Weeks", comment: "Search time interval unit."),
            String(localized: "Months", comment: "Search time interval unit."),
            String(localized: "Years", comment: "Search time interval unit.")
        ])

        for (identifier, title, width) in [
            ("name", String(localized: "Name", comment: "Search results name column heading."), CGFloat(230)),
            ("location", String(localized: "Path", comment: "Search results path column heading."), CGFloat(330)),
            ("size", String(localized: "Size", comment: "Search results size column heading."), CGFloat(90)),
            ("date", String(localized: "Date modified", comment: "Search results modification date column heading."), CGFloat(130))
        ] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
            column.title = title
            column.width = width
            table.addTableColumn(column)
        }
        table.dataSource = self
        table.delegate = self
        table.doubleAction = #selector(openSelected(_:))
        table.target = self
        table.setAccessibilityIdentifier("search-results-table")
        table.setAccessibilityLabel(String(localized: "Search results", comment: "Accessibility label for the search results table."))

        searchButton.target = self
        searchButton.action = #selector(startSearch(_:))
        revealButton.title = String(localized: "Go to File", comment: "Navigate to the selected search result.")
        revealButton.target = self
        revealButton.action = #selector(goToFile(_:))
        revealButton.setAccessibilityIdentifier("search-go-to-file")
        feedButton.target = self
        feedButton.action = #selector(feedToPane(_:))
        feedButton.setAccessibilityIdentifier("search-feed-to-pane")
        feedButton.setAccessibilityLabel(feedButton.title)
        feedButton.toolTip = String(localized: "Show local results in the active pane. Archive entries stay in Find Files.")
        cancelButton.title = String(localized: "Stop", comment: "Stop the current search.")
        cancelButton.target = self
        cancelButton.action = #selector(cancelSearchAction(_:))
        cancelButton.setAccessibilityIdentifier("search-stop-button")
        templateButton.target = self
        templateButton.action = #selector(saveTemplate(_:))
        loadTemplateButton.target = self
        loadTemplateButton.action = #selector(loadTemplate(_:))
        helpButton.bezelStyle = .helpButton
        helpButton.title = ""
        helpButton.target = self
        helpButton.action = #selector(openHelp(_:))
        helpButton.setAccessibilityIdentifier("search-help-button")
        helpButton.setAccessibilityLabel(String(localized: "Search help", comment: "Accessibility label for Find Files contextual help button."))
        helpButton.toolTip = String(localized: "Open Help for Find Files", comment: "Tooltip for Find Files contextual help button.")

        progress.isIndeterminate = true
        progress.controlSize = .small
        progress.isDisplayedWhenStopped = false
        func row(_ views: [NSView]) -> NSStackView {
            let stack = NSStackView(views: views)
            stack.orientation = .horizontal
            stack.spacing = 8
            stack.alignment = .centerY
            return stack
        }
        let queryRow = row([rootChoice, queryField, regexNameButton, searchButton])
        let textRow = row([contentEnabledButton, contentField, notContainingButton])
        let contentOptions = row([nameRegexField, caseSensitiveButton, wholeWordsButton, contentRegexButton, encodingChoice])
        let advancedRow = row([
            NSTextField(labelWithString: String(localized: "Depth", comment: "Maximum search depth label.")), depthField,
            NSTextField(labelWithString: String(localized: "Min size", comment: "Minimum file size filter label.")), minimumSizeField,
            NSTextField(labelWithString: String(localized: "Max size", comment: "Maximum file size filter label.")), maximumSizeField,
            sizeUnitChoice,
            NSTextField(labelWithString: String(localized: "Modified after", comment: "Filter for files modified after a date.")), modifiedAfterField,
            NSTextField(labelWithString: String(localized: "Before", comment: "Filter for files modified before a date.")), modifiedBeforeField,
            NSTextField(labelWithString: String(localized: "Not older than", comment: "Filter for a maximum file age.")), notOlderField,
            ageUnitChoice
        ])
        let attributesRow = row([hiddenButton, symlinkButton, executableButton, filesOnlyButton, directoriesOnlyButton])
        let optionsRow = row([modeChoice, progress, cancelButton, templateButton, loadTemplateButton, helpButton])
        let archivesRow = row([searchArchivesButton])
        let generalStack = NSStackView(views: [queryRow, textRow, contentOptions, archivesRow])
        generalStack.orientation = .vertical
        generalStack.spacing = 10
        let advancedStack = NSStackView(views: [advancedRow, attributesRow])
        advancedStack.orientation = .vertical
        advancedStack.spacing = 10
        let indexedStack = NSStackView(views: [NSTextField(labelWithString: String(localized: "Spotlight indexed search is eventually consistent.", comment: "Explanation that Spotlight results may be delayed."))])
        indexedStack.orientation = .vertical
        let tabs = NSTabView()
        tabs.setAccessibilityIdentifier("search-tabs")
        tabs.setAccessibilityLabel(String(localized: "Search criteria tabs", comment: "Accessibility label for the search criteria tabs."))
        for (name, view) in [
            (String(localized: "General", comment: "Search tab title."), generalStack),
            (String(localized: "Advanced", comment: "Search tab title."), advancedStack),
            (String(localized: "Indexed", comment: "Search tab title for Spotlight search options."), indexedStack)
        ] {
            let item = NSTabViewItem(identifier: name)
            item.label = name
            item.view = view
            tabs.addTabViewItem(item)
        }
        for tabControl in tabs.subviews.compactMap({ $0 as? NSSegmentedControl }) {
            tabControl.setAccessibilityLabel(String(localized: "Search criteria tabs", comment: "Accessibility label for the search criteria tabs."))
        }
        status.lineBreakMode = .byTruncatingMiddle
        status.setAccessibilityIdentifier("search-status-label")
        status.setAccessibilityLabel(String(localized: "Search status", comment: "Accessibility label for search progress and results."))
        progress.setAccessibilityLabel(String(localized: "Search progress", comment: "Accessibility label for search activity progress."))
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let resultActions = row([status, revealButton, feedButton])
        let stack = NSStackView(views: [tabs, optionsRow, resultActions, scroll])
        stack.orientation = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        window?.contentView?.addSubview(stack)
        window?.defaultButtonCell = searchButton.cell as? NSButtonCell
        window?.initialFirstResponder = queryField
        let tabStrips = tabs.subviews.compactMap { $0 as? NSSegmentedControl }
        let keyControls: [NSView] = [queryField] + tabStrips + [rootChoice, regexNameButton, contentEnabledButton, contentField, notContainingButton, nameRegexField, caseSensitiveButton, wholeWordsButton, contentRegexButton, encodingChoice, searchButton, modeChoice, depthField, minimumSizeField, maximumSizeField, sizeUnitChoice, modifiedAfterField, modifiedBeforeField, notOlderField, ageUnitChoice, hiddenButton, symlinkButton, executableButton, filesOnlyButton, directoriesOnlyButton, searchArchivesButton, templateButton, loadTemplateButton, helpButton, table, cancelButton, revealButton, feedButton]
        for (current, next) in zip(keyControls, keyControls.dropFirst()) { current.nextKeyView = next }
        keyControls.last?.nextKeyView = queryField
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: window!.contentView!.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: window!.contentView!.trailingAnchor),
            stack.topAnchor.constraint(equalTo: window!.contentView!.topAnchor),
            stack.bottomAnchor.constraint(equalTo: window!.contentView!.bottomAnchor),
            searchButton.widthAnchor.constraint(equalToConstant: 90),
            cancelButton.widthAnchor.constraint(equalToConstant: 65),
            revealButton.widthAnchor.constraint(equalToConstant: 120),
            queryField.widthAnchor.constraint(greaterThanOrEqualToConstant: 190),
            contentField.widthAnchor.constraint(greaterThanOrEqualToConstant: 220),
            depthField.widthAnchor.constraint(equalToConstant: 56),
            minimumSizeField.widthAnchor.constraint(equalToConstant: 72),
            maximumSizeField.widthAnchor.constraint(equalToConstant: 72),
            nameRegexField.widthAnchor.constraint(equalToConstant: 240)
        ])
        contentField.placeholderString = String(localized: "Text to find", comment: "Search field placeholder for text content.")
        nameRegexField.setAccessibilityLabel(String(localized: "Filename regular expression", comment: "Accessibility label for the filename regular expression field."))
        encodingChoice.setAccessibilityLabel(String(localized: "Content text encoding", comment: "Accessibility label for content search text encoding."))
        depthField.setAccessibilityLabel(String(localized: "Maximum search depth", comment: "Accessibility label for maximum search depth."))
        minimumSizeField.setAccessibilityLabel(String(localized: "Minimum file size", comment: "Accessibility label for minimum file size."))
        maximumSizeField.setAccessibilityLabel(String(localized: "Maximum file size", comment: "Accessibility label for maximum file size."))
        sizeUnitChoice.setAccessibilityLabel(String(localized: "File size unit", comment: "Accessibility label for the search file size unit."))
        modifiedAfterField.setAccessibilityLabel(String(localized: "Modified after date", comment: "Accessibility label for the search lower modification date."))
        modifiedBeforeField.setAccessibilityLabel(String(localized: "Modified before date", comment: "Accessibility label for the search upper modification date."))
        notOlderField.setAccessibilityLabel(String(localized: "Maximum file age", comment: "Accessibility label for filtering by file age."))
        ageUnitChoice.setAccessibilityLabel(String(localized: "File age unit", comment: "Accessibility label for the search file age unit."))
        nameRegexField.placeholderString = String(localized: "Filename regex", comment: "Search field placeholder for a filename regular expression.")
        depthField.placeholderString = String(localized: "Unlimited", comment: "Search depth placeholder indicating no limit.")
        minimumSizeField.placeholderString = String(localized: "Any", comment: "Search size placeholder indicating no minimum.")
        maximumSizeField.placeholderString = String(localized: "Any", comment: "Search size placeholder indicating no maximum.")
        modifiedAfterField.placeholderString = "YYYY-MM-DD"
        modifiedBeforeField.placeholderString = "YYYY-MM-DD"
        notOlderField.placeholderString = "N"
    }

    @objc private func modeChanged(_ sender: Any?) { updateModeStatus() }

    private func updateModeStatus() {
        if modeChoice.selectedSegment == 1 {
            status.stringValue = String(localized: "Indexed Spotlight search is eventually consistent. Root: \(root.path)", comment: "Search status for Spotlight search, including the root folder.")
        } else {
            status.stringValue = String(localized: "Complete filesystem search. Root: \(root.path)", comment: "Search status for complete filesystem search, including the root folder.")
        }
        searchArchivesButton.isEnabled = modeChoice.selectedSegment == 0
    }
    private func setSearching(_ searching: Bool) {
        isSearchInProgress = searching
        let controls: [NSControl] = [
            queryField, rootChoice, regexNameButton, nameRegexField, contentField,
            contentEnabledButton, notContainingButton, contentRegexButton,
            caseSensitiveButton, wholeWordsButton, encodingChoice, modeChoice,
            depthField, minimumSizeField, maximumSizeField, sizeUnitChoice,
            modifiedAfterField, modifiedBeforeField, notOlderField, ageUnitChoice,
            hiddenButton, symlinkButton, executableButton, filesOnlyButton,
            directoriesOnlyButton, templateButton, loadTemplateButton, searchArchivesButton
        ]
        for control in controls {
            control.isEnabled = !searching
        }
        searchArchivesButton.isEnabled = !searching && modeChoice.selectedSegment == 0
        searchButton.isEnabled = !searching
        cancelButton.isEnabled = searching
        feedButton.isEnabled = !searching && completedResults?.isEmpty == false && feedHandler != nil
        if searching {
            progress.startAnimation(nil)
            announce(String(localized: "Search started.", comment: "Announcement when a file search begins."))
        } else {
            progress.stopAnimation(nil)
        }
    }

    @objc private func startSearch(_ sender: Any?) {
        let patterns = queryField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let contentText = contentField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !patterns.isEmpty || (contentEnabledButton.state == .on && !contentText.isEmpty) else {
            status.stringValue = String(localized: "Enter name patterns or text to find.", comment: "Validation message when a search has no filename or content query.")
            return
        }
        let criteria: SearchCriteria
        do { criteria = try makeCriteria(patterns: patterns.isEmpty ? "*" : patterns, contentText: contentText) }
        catch {
            status.stringValue = String(localized: "Invalid search criteria: \(error.localizedDescription)", comment: "Search validation error with its reason.")
            return
        }
        persistCurrentCriteria()
        let generation = UUID()
        searchTask?.cancel()
        progressRelay.finish()
        searchGeneration = generation
        completedResults = nil
        results = []
        table.reloadData()
        setSearching(true)
        let indexed = modeChoice.selectedSegment == 1
        status.stringValue = indexed
            ? String(localized: "Searching the Spotlight index (eventually consistent)…", comment: "Progress status while searching the Spotlight index.")
            : String(localized: "Searching the filesystem…", comment: "Progress status while searching the filesystem.")
        let roots = selectedSearchRoots()
        let searchRoot = root
        let request = DirectorySearchRequest(root: searchRoot, query: contentText.isEmpty ? patterns : contentText, includeContents: contentEnabledButton.state == .on)
        let resultRelay = SearchResultBatchRelay()
        let relay = progressRelay
        searchTask = Task { [weak self] in
            guard let self else { return }
            let interval = signposter.beginInterval(indexed ? "Indexed Search" : "Direct Search")
            defer { signposter.endInterval(indexed ? "Indexed Search" : "Direct Search", interval) }
            do {
                let report: DirectorySearchReport
                var metadata: [URL: SearchResultMetadata]
                var skippedArchiveEntries = 0
                let localHits: [SearchPaneHit]
                if indexed {
                    let indexedResults = try await SpotlightDirectorySearcher().search(request) { update in
                        relay.submit(update) { [weak self] progress in
                            Task { @MainActor [weak self] in
                                guard let self, self.searchGeneration == generation else { return }
                                self.status.stringValue = String(localized: "Indexed search: \(progress.matchCount) results so far…", comment: "Search progress with current Spotlight result count.")
                            }
                        }
                    }
                    report = indexedResults.report
                    metadata = indexedResults.metadata
                    localHits = indexedResults.hits
                } else {
                    let worker = Task.detached(priority: .userInitiated) {
                        try SearchCriteria.walk(roots: roots, criteria: criteria, capturePaneHits: true) { update in
                            resultRelay.submit(update) { batch, visited, count in
                                Task { @MainActor [weak self] in
                                    guard let self, self.searchGeneration == generation else { return }
                                    let start = self.results.count
                                    self.results.append(contentsOf: batch.map {
                                        SearchDisplayResult(
                                            result: DirectorySearchResult(url: $0.url, matches: [.name]),
                                            size: Int64(clamping: $0.size),
                                            modifiedAt: $0.modifiedAt
                                        )
                                    })
                                    if !batch.isEmpty {
                                        self.table.insertRows(at: IndexSet(integersIn: start..<self.results.count), withAnimation: [])
                                    }
                                    let visitedStatus = String(localized: "Visited entry count: \(visited)", comment: "Search progress count of filesystem entries visited.")
                                    let resultStatus = String(localized: "Result count: \(count)", comment: "Search progress count of matching results.")
                                    self.status.stringValue = String.localizedStringWithFormat(String(localized: "%1$@ · %2$@…", comment: "Search progress status combining visited-entry and result counts."), visitedStatus, resultStatus)
                                }
                            }
                        }
                    }
                    (report, metadata, localHits) = try await withTaskCancellationHandler {
                        let walk = try await worker.value
                        var metadata: [URL: SearchResultMetadata] = [:]
                        skippedArchiveEntries = walk.skippedLargeArchiveEntries
                        for match in walk.matches {
                            metadata[match.url] = SearchResultMetadata(
                                size: Int64(clamping: match.size),
                                modifiedAt: match.modifiedAt
                            )
                        }
                        let report = DirectorySearchReport(
                            results: walk.matches.map { DirectorySearchResult(url: $0.url, matches: [.name]) },
                            issues: walk.issues.map { DirectorySearchIssue(url: $0.url, message: $0.message) },
                            visitedEntries: walk.visitedCount,
                            skippedBinaryFiles: 0,
                            skippedLargeFiles: 0
                        )
                        return (report, metadata, walk.matches.compactMap(\.paneHit))
                    } onCancel: {
                        worker.cancel()
                    }
                }
                guard !Task.isCancelled, searchGeneration == generation else { return }
                searchGeneration = UUID()
                progressRelay.finish()
                results = report.results.map { result in
                    let itemMetadata = metadata[result.url]
                    return SearchDisplayResult(
                        result: result,
                        size: itemMetadata?.size,
                        modifiedAt: itemMetadata?.modifiedAt
                    )
                }
                completedResults = SearchPaneResults(query: patterns.isEmpty ? "*" : patterns,
                                                     roots: indexed ? [searchRoot] : roots, hits: localHits)
                table.reloadData()
                setSearching(false)
                let method = indexed ? String(localized: "Indexed results (eventually consistent)", comment: "Description of results from Spotlight search.") : String(localized: "Complete results", comment: "Description of complete filesystem results.")
                let issueSummary = report.issues.isEmpty ? "" : String(localized: " · \(report.issues.count) search issues", comment: "Summary count of search issues.")
                status.stringValue = String(localized: "\(results.count) results · \(method)", comment: "Completed search result count and search method.") +
                    (skippedArchiveEntries > 0 ? String(localized: " · \(skippedArchiveEntries) large archive entries skipped (>16 MiB)", comment: "Search status with number of skipped large archive entries.") : "") +
                    issueSummary
                status.toolTip = report.issues.map { "\($0.url.path): \($0.message)" }.joined(separator: "\n")
                announce(status.stringValue)
                searchTask = nil
                completedSearchGeneration &+= 1
                publishReadiness()
            } catch is CancellationError {
                guard searchGeneration == generation else { return }
                progressRelay.finish()
                setSearching(false)
                status.stringValue = String(localized: "Search stopped.", comment: "Status after stopping a search.")
                announce(status.stringValue)
                searchTask = nil
                completedSearchGeneration &+= 1
                publishReadiness()
            } catch {
                guard searchGeneration == generation else { return }
                progressRelay.finish()
                setSearching(false)
                status.stringValue = String(localized: "Search failed: \(error.localizedDescription)", comment: "Search failure status with its reason.")
                announce(status.stringValue)
                searchTask = nil
                completedSearchGeneration &+= 1
                publishReadiness()
            }
        }
    }

    private func announce(_ message: String) {
        NSAccessibility.post(element: status, notification: .announcementRequested, userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    private func selectedSearchRoots() -> [URL] {
        switch rootChoice.indexOfSelectedItem {
        case 1:
            return selectedRoots.isEmpty ? [root] : selectedRoots
        case 2:
            return FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeIsLocalKey], options: [.skipHiddenVolumes])?
                .filter { (try? $0.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true } ?? [root]
        default:
            return [root]
        }
    }

    private func makeCriteria(patterns: String, contentText: String) throws -> SearchCriteria {
        let units: [SearchSizeUnit] = [.bytes, .kibibytes, .mebibytes, .gibibytes]
        func size(_ field: NSTextField) throws -> SearchSizeLimit? {
            guard !field.stringValue.isEmpty else { return nil }
            guard let value = UInt64(field.stringValue) else { throw SearchCriteriaError.invalidSizeRange }
            return SearchSizeLimit(value: value, unit: units[min(sizeUnitChoice.indexOfSelectedItem, units.count - 1)])
        }
        let encodings: [SearchTextEncoding] = [.utf8, .utf16LittleEndian, .utf16BigEndian, .isoLatin1, .windows1252]
        let content = contentEnabledButton.state == .on && !contentText.isEmpty
            ? SearchContentCriteria(
                text: contentText,
                isRegularExpression: contentRegexButton.state == .on,
                caseSensitive: caseSensitiveButton.state == .on,
                wholeWords: wholeWordsButton.state == .on,
                encoding: encodings[min(encodingChoice.indexOfSelectedItem, encodings.count - 1)],
                filesNotContaining: notContainingButton.state == .on
            )
            : nil
        let kind: SearchItemKind = filesOnlyButton.state == .on
            ? .filesOnly
            : (directoriesOnlyButton.state == .on ? .directoriesOnly : .any)
        let depth = depthField.stringValue.isEmpty ? nil : Int(depthField.stringValue)
        guard depthField.stringValue.isEmpty || (depth != nil && depth! >= 0) else {
            throw SearchCriteriaError.invalidDepth
        }
        let after = try parseDate(modifiedAfterField)
        let before = try parseDate(modifiedBeforeField)
        let ageUnits: [SearchAgeUnit] = [.minutes, .hours, .days, .weeks, .months, .years]
        let age: SearchAgeLimit?
        if notOlderField.stringValue.isEmpty {
            age = nil
        } else if let value = Int(notOlderField.stringValue), value >= 0 {
            age = SearchAgeLimit(value: value, unit: ageUnits[min(ageUnitChoice.indexOfSelectedItem, ageUnits.count - 1)])
        } else {
            throw SearchCriteriaError.invalidDepth
        }
        return SearchCriteria(
            namePatterns: patterns,
            nameRegularExpression: regexNameButton.state == .on && !nameRegexField.stringValue.isEmpty ? nameRegexField.stringValue : nil,
            minimumSize: try size(minimumSizeField),
            maximumSize: try size(maximumSizeField),
            modifiedAfter: after,
            modifiedBefore: before,
            notOlderThan: age,
            attributes: SearchAttributeFilter(
                hidden: hiddenButton.state == .on ? true : nil,
                symbolicLink: symlinkButton.state == .on ? true : nil,
                executable: executableButton.state == .on ? true : nil,
                kind: kind
            ),
            content: content,
            maximumDepth: depth,
            searchArchives: searchArchivesButton.state == .on
        )
    }

    private func parseDate(_ field: NSTextField) throws -> Date? {
        guard !field.stringValue.isEmpty else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        guard let date = formatter.date(from: field.stringValue) else {
            throw SearchCriteriaError.invalidDateRange
        }
        return date
    }

    private func currentCriteria() throws -> SearchCriteria {
        try makeCriteria(
            patterns: queryField.stringValue.isEmpty ? "*" : queryField.stringValue,
            contentText: contentField.stringValue
        )
    }

    @objc private func saveTemplate(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Save Search Template", comment: "Alert title for saving a search template.")
        let name = NSTextField(string: "")
        name.placeholderString = String(localized: "Template name", comment: "Placeholder for the search template name.")
        name.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = name
        alert.addButton(withTitle: String(localized: "Save", comment: "Save the current search template."))
        alert.addButton(withTitle: String(localized: "Cancel", comment: "Cancel saving a search template."))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try SearchTemplateStore.applicationSupportStore().save(currentCriteria(), named: name.stringValue)
            status.stringValue = String(localized: "Saved template “\(name.stringValue)”", comment: "Status after saving a search template.")
        } catch {
            status.stringValue = String(localized: "Could not save template: \(error.localizedDescription)", comment: "Error status when saving a search template.")
        }
    }

    @objc private func loadTemplate(_ sender: Any?) {
        do {
            let store = try SearchTemplateStore.applicationSupportStore()
            let names = try store.names()
            guard !names.isEmpty else { status.stringValue = String(localized: "No saved search templates.", comment: "Status when no search templates are available."); return }
            let alert = NSAlert()
            alert.messageText = String(localized: "Load Search Template", comment: "Alert title for loading a search template.")
            let choice = NSPopUpButton()
            choice.addItems(withTitles: names)
            choice.frame = NSRect(x: 0, y: 0, width: 260, height: 26)
            alert.accessoryView = choice
            alert.addButton(withTitle: String(localized: "Load", comment: "Load the selected search template."))
            alert.addButton(withTitle: String(localized: "Cancel", comment: "Cancel loading a search template."))
            guard alert.runModal() == .alertFirstButtonReturn,
                  let criteria = try store.load(named: choice.titleOfSelectedItem ?? "") else { return }
            apply(criteria)
        } catch {
            status.stringValue = String(localized: "Could not load templates: \(error.localizedDescription)", comment: "Error status when loading search templates.")
        }
    }

    private func apply(_ criteria: SearchCriteria) {
        queryField.stringValue = criteria.namePatterns
        regexNameButton.state = criteria.nameRegularExpression == nil ? .off : .on
        nameRegexField.stringValue = criteria.nameRegularExpression ?? ""
        contentField.stringValue = criteria.content?.text ?? ""
        contentEnabledButton.state = criteria.content == nil ? .off : .on
        notContainingButton.state = criteria.content?.filesNotContaining == true ? .on : .off
        contentRegexButton.state = criteria.content?.isRegularExpression == true ? .on : .off
        caseSensitiveButton.state = criteria.content?.caseSensitive == true ? .on : .off
        wholeWordsButton.state = criteria.content?.wholeWords == true ? .on : .off
        depthField.stringValue = criteria.maximumDepth.map(String.init) ?? ""
        minimumSizeField.stringValue = criteria.minimumSize.map { String($0.value) } ?? ""
        maximumSizeField.stringValue = criteria.maximumSize.map { String($0.value) } ?? ""
        let sizeUnits: [SearchSizeUnit] = [.bytes, .kibibytes, .mebibytes, .gibibytes]
        sizeUnitChoice.selectItem(at: criteria.minimumSize.map { sizeUnits.firstIndex(of: $0.unit) ?? 0 }
            ?? criteria.maximumSize.map { sizeUnits.firstIndex(of: $0.unit) ?? 0 } ?? 0)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        modifiedAfterField.stringValue = criteria.modifiedAfter.map(formatter.string(from:)) ?? ""
        modifiedBeforeField.stringValue = criteria.modifiedBefore.map(formatter.string(from:)) ?? ""
        notOlderField.stringValue = criteria.notOlderThan.map { String($0.value) } ?? ""
        let ageUnits: [SearchAgeUnit] = [.minutes, .hours, .days, .weeks, .months, .years]
        ageUnitChoice.selectItem(at: criteria.notOlderThan.map { ageUnits.firstIndex(of: $0.unit) ?? 0 } ?? 0)
        let encodings: [SearchTextEncoding] = [.utf8, .utf16LittleEndian, .utf16BigEndian, .isoLatin1, .windows1252]
        encodingChoice.selectItem(at: criteria.content.map { encodings.firstIndex(of: $0.encoding) ?? 0 } ?? 0)
        hiddenButton.state = criteria.attributes.hidden == true ? .on : .off
        symlinkButton.state = criteria.attributes.symbolicLink == true ? .on : .off
        executableButton.state = criteria.attributes.executable == true ? .on : .off
        filesOnlyButton.state = criteria.attributes.kind == .filesOnly ? .on : .off
        directoriesOnlyButton.state = criteria.attributes.kind == .directoriesOnly ? .on : .off
        searchArchivesButton.state = criteria.searchArchives ? .on : .off
    }

    private func persistCurrentCriteria() {
        do { try SearchTemplateStore.applicationSupportStore().saveLast(currentCriteria()) }
        catch { status.stringValue = String(localized: "Could not remember search criteria: \(error.localizedDescription)", comment: "Error status when saving the last used search criteria.") }
    }

    @objc private func feedToPane(_ sender: Any?) {
        _ = commandDispatcher.invoke("search.feedToPane")
    }

    @objc private func goToFile(_ sender: Any?) {
        openSelectedResult()
    }
    private func reveal(_ resultURL: URL) {
        let path = resultURL.path
        guard let marker = path.range(of: "!/", options: .backwards) else {
            revealHandler?(resultURL)
            return
        }
        let archiveURL = URL(fileURLWithPath: String(path[..<marker.lowerBound]))
        let entryPath = String(path[marker.upperBound...])
        let separator = entryPath.lastIndex(of: "/")
        let parentPath = separator.map { String(entryPath[..<$0]) } ?? ""
        let entryName = separator.map { String(entryPath[entryPath.index(after: $0)...]) } ?? entryPath
        revealArchiveHandler?(archiveURL, parentPath, entryName)
    }

    @objc private func cancelSearchAction(_ sender: Any?) { cancelSearch() }

    @objc private func openHelp(_ sender: Any?) { onOpenHelp?(.findFiles) }

    private func cancelSearch() {
        searchTask?.cancel()
        progressRelay.finish()
        setSearching(false)
    }

    func openSelectedResult(_ row: Int? = nil) {
        let selectedRow = row ?? table.selectedRow
        guard results.indices.contains(selectedRow) else { return }
        reveal(results[selectedRow].url)
    }
    @objc private func openSelected(_ sender: Any?) {
        let clickedRow = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard results.indices.contains(clickedRow) else { return }
        _ = commandDispatcher.invoke("search.openResult", sender: clickedRow)
    }

}

/// Keep plain Return on the default Search button while the query field has focus.
private final class SearchWindow: NSWindow {
    weak var commandDispatcher: CommandDispatcher?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let commandDispatcher, let binding = AppKitKeyBindingAdapter.binding(for: event, scope: .search),
           commandDispatcher.effectiveBindings(for: "search.feedToPane").contains(binding),
           commandDispatcher.invoke("search.feedToPane", sender: event) { return true }
        return super.performKeyEquivalent(with: event)
    }
}

private final class SearchResultsTableView: NSTableView {
    var routeCommand: ((NSEvent) -> Bool)?
    override func keyDown(with event: NSEvent) {
        if routeCommand?(event) == true { return }
        super.keyDown(with: event)
    }
}

private final class SearchResultBatchRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [SearchMatch] = []
    private var latestVisited = 0
    private var latestMatchCount = 0
    private var scheduled = false

    func submit(_ update: SearchWalkProgress, deliver: @escaping @Sendable ([SearchMatch], Int, Int) -> Void) {
        lock.lock()
        if let match = update.match { pending.append(match) }
        latestVisited = update.visitedCount
        latestMatchCount = update.matchCount
        guard !scheduled else { lock.unlock(); return }
        scheduled = true
        lock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let batch = self.pending
            self.pending.removeAll(keepingCapacity: true)
            let visited = self.latestVisited
            let count = self.latestMatchCount
            self.scheduled = false
            self.lock.unlock()
            deliver(batch, visited, count)
        }
    }
}

private final class SearchProgressRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: DirectorySearchProgress?
    private var scheduled = false
    private var generation = 0

    func submit(_ update: DirectorySearchProgress, deliver: @escaping @Sendable (DirectorySearchProgress) -> Void) {
        lock.lock()
        pending = update
        guard !scheduled else { lock.unlock(); return }
        scheduled = true
        generation += 1
        let token = generation
        lock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            guard self.scheduled, self.generation == token else { self.lock.unlock(); return }
            let latest = self.pending
            self.pending = nil
            self.scheduled = false
            self.lock.unlock()
            if let latest { deliver(latest) }
        }
    }

    func finish() {
        lock.lock()
        pending = nil
        scheduled = false
        generation += 1
        lock.unlock()
    }
}

private struct SpotlightDirectorySearcher {
    func search(
        _ request: DirectorySearchRequest,
        progress: @escaping @Sendable (DirectorySearchProgress) -> Void
    ) async throws -> SpotlightSearchResults {
        let worker = Task.detached(priority: .userInitiated) {
            try Self.perform(request, progress: progress)
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private static func perform(
        _ request: DirectorySearchRequest,
        progress: @escaping @Sendable (DirectorySearchProgress) -> Void
    ) throws -> SpotlightSearchResults {
        try Task.checkCancellation()
        let escaped = request.query
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "*", with: "\\*")
            .replacingOccurrences(of: "?", with: "\\?")
        let nameClause = "kMDItemFSName == \"*\(escaped)*\"cd"
        let contentClause = "kMDItemTextContent == \"*\(escaped)*\"cd"
        let expression = request.includeContents ? "(\(nameClause) || \(contentClause))" : nameClause
        guard let query = MDQueryCreate(kCFAllocatorDefault, expression as CFString, nil, nil) else {
            throw SpotlightSearchError.invalidQuery
        }
        let root = request.root.standardizedFileURL
        MDQuerySetSearchScope(query, [root as CFURL] as CFArray, 0)
        let finished = SearchCompletionFlag()
        let center = NotificationCenter.default
        let finishObserver = center.addObserver(
            forName: NSNotification.Name(kMDQueryDidFinishNotification as String),
            object: query,
            queue: nil
        ) { _ in finished.finish() }
        let progressObserver = center.addObserver(
            forName: NSNotification.Name(kMDQueryProgressNotification as String),
            object: query,
            queue: nil
        ) { _ in
            let count = MDQueryGetResultCount(query)
            progress(DirectorySearchProgress(visitedEntries: count, matchCount: count))
        }
        defer {
            center.removeObserver(finishObserver)
            center.removeObserver(progressObserver)
            MDQueryStop(query)
        }
        guard MDQueryExecute(query, 0) else { throw SpotlightSearchError.couldNotStart }
        while !finished.isFinished {
            try Task.checkCancellation()
            CFRunLoopRunInMode(CFRunLoopMode.defaultMode, 0.1, true)
        }
        try Task.checkCancellation()
        var results: [DirectorySearchResult] = []
        var metadata: [URL: SearchResultMetadata] = [:]
        var hits: [SearchPaneHit] = []
        let count = MDQueryGetResultCount(query)
        for index in 0..<count {
            try Task.checkCancellation()
            guard let itemPointer = MDQueryGetResultAtIndex(query, index) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(itemPointer).takeUnretainedValue()
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String else { continue }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard isWithinRoot(url, root: root), FileManager.default.fileExists(atPath: url.path) else { continue }
            let creationDate = MDItemCopyAttribute(item, kMDItemFSCreationDate) as? Date
            let types = MDItemCopyAttribute(item, kMDItemContentTypeTree) as? [String]
            if let hit = SearchPaneHit(indexedURL: url, creationDate: creationDate, contentTypeTree: types),
               let current = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL), CFEqual(item, current) {
                hits.append(hit)
            }
            results.append(DirectorySearchResult(url: url, matches: [request.includeContents ? .content : .name]))
            metadata[url] = SearchResultMetadata(
                size: (MDItemCopyAttribute(item, kMDItemFSSize) as? NSNumber)?.int64Value,
                modifiedAt: MDItemCopyAttribute(item, kMDItemContentModificationDate) as? Date
            )
        }
        progress(DirectorySearchProgress(visitedEntries: count, matchCount: results.count))
        let report = DirectorySearchReport(
            results: results.sorted { $0.url.path < $1.url.path },
            issues: [],
            visitedEntries: count,
            skippedBinaryFiles: 0,
            skippedLargeFiles: 0
        )
        return SpotlightSearchResults(report: report, metadata: metadata, hits: hits.sorted { $0.url.path < $1.url.path })
    }

    private static func isWithinRoot(_ url: URL, root: URL) -> Bool {
        let path = url.standardizedFileURL.pathComponents
        let rootPath = root.standardizedFileURL.pathComponents
        return path.count > rootPath.count && path.starts(with: rootPath)
    }
}

private final class SearchCompletionFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    var isFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return finished
    }
    func finish() {
        lock.lock()
        finished = true
        lock.unlock()
    }
}

private enum SpotlightSearchError: Error, LocalizedError {
    case invalidQuery
    case couldNotStart
    var errorDescription: String? {
        switch self {
        case .invalidQuery: return String(localized: "Spotlight could not parse this search.", comment: "Indexed search error.")
        case .couldNotStart: return String(localized: "Spotlight search could not be started.", comment: "Indexed search error.")
        }
    }
}
