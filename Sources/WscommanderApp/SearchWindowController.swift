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
    private let modeChoice = NSSegmentedControl(labels: ["Complete", "Indexed"], trackingMode: .selectOne, target: nil, action: nil)
    private let commandDispatcher: CommandDispatcher
    private let table = SearchResultsTableView()
    private let rootChoice = NSPopUpButton()
    private let regexNameButton = NSButton(checkboxWithTitle: "Regular expression name", target: nil, action: nil)
    private let nameRegexField = NSTextField(string: "")
    private let contentField = NSTextField(string: "")
    private let contentEnabledButton = NSButton(checkboxWithTitle: "Find text", target: nil, action: nil)
    private let notContainingButton = NSButton(checkboxWithTitle: "NOT containing", target: nil, action: nil)
    private let contentRegexButton = NSButton(checkboxWithTitle: "Regular expression", target: nil, action: nil)
    private let caseSensitiveButton = NSButton(checkboxWithTitle: "Case sensitive", target: nil, action: nil)
    private let wholeWordsButton = NSButton(checkboxWithTitle: "Whole words", target: nil, action: nil)
    private let searchArchivesButton = NSButton(checkboxWithTitle: "Search in archives", target: nil, action: nil)
    private let encodingChoice = NSPopUpButton()
    private let depthField = NSTextField(string: "")
    private let minimumSizeField = NSTextField(string: "")
    private let maximumSizeField = NSTextField(string: "")
    private let sizeUnitChoice = NSPopUpButton()
    private let modifiedAfterField = NSTextField(string: "")
    private let modifiedBeforeField = NSTextField(string: "")
    private let notOlderField = NSTextField(string: "")
    private let ageUnitChoice = NSPopUpButton()
    private let hiddenButton = NSButton(checkboxWithTitle: "Hidden", target: nil, action: nil)
    private let symlinkButton = NSButton(checkboxWithTitle: "Symlink", target: nil, action: nil)
    private let executableButton = NSButton(checkboxWithTitle: "Executable", target: nil, action: nil)
    private let filesOnlyButton = NSButton(checkboxWithTitle: "Files only", target: nil, action: nil)
    private let directoriesOnlyButton = NSButton(checkboxWithTitle: "Directories only", target: nil, action: nil)
    private let templateButton = NSButton(title: "Save Template…", target: nil, action: nil)
    private let loadTemplateButton = NSButton(title: "Load Template…", target: nil, action: nil)
    var revealHandler: ((URL) -> Void)? {
        didSet { revealButton.title = revealHandler == nil ? "Reveal in Finder" : "Reveal in Pane" }
    }
    var revealArchiveHandler: ((URL, String, String) -> Void)?
    private let status = NSTextField(labelWithString: "Enter a query to search this folder and its descendants.")
    private let progress = NSProgressIndicator()
    private let searchButton = NSButton(title: "Search", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private let revealButton = NSButton(title: "Reveal in Finder", target: nil, action: nil)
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
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 520), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Search"
        window.minSize = NSSize(width: 620, height: 380)
        super.init(window: window)
        window.delegate = self
        table.routeCommand = { [weak commandDispatcher] event in
            commandDispatcher?.route(event, scope: .search) ?? false
        }
        commandDispatcher.register("search.openResult", handler: { [weak self] sender in
            self?.openSelectedResult(sender as? Int)
        }, validator: { [weak self] in self?.hasSelectedResult == true })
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
        self.root = root.standardizedFileURL
        status.stringValue = "Search root: \(self.root.path)"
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
        return cell
    }

    private func buildInterface() {
        queryField.placeholderString = "Name patterns (include | exclude)"
        queryField.stringValue = "*"
        queryField.setAccessibilityIdentifier("search-query-field")
        queryField.target = self
        queryField.action = #selector(startSearch(_:))
        modeChoice.selectedSegment = 0
        modeChoice.setAccessibilityIdentifier("search-mode-choice")
        modeChoice.target = self
        modeChoice.action = #selector(modeChanged(_:))
        rootChoice.setAccessibilityIdentifier("search-root-choice")
        rootChoice.addItems(withTitles: ["Active pane", "Selected directories", "All local volumes"])
        rootChoice.item(at: 1)?.isEnabled = false
        contentField.setAccessibilityIdentifier("search-content-field")
        searchArchivesButton.setAccessibilityIdentifier("search-archives-checkbox")
        encodingChoice.addItems(withTitles: ["UTF-8", "UTF-16 LE", "UTF-16 BE", "Latin-1", "Windows-1252"])
        sizeUnitChoice.addItems(withTitles: ["Bytes", "KiB", "MiB", "GiB"])
        ageUnitChoice.addItems(withTitles: ["Minutes", "Hours", "Days", "Weeks", "Months", "Years"])

        for (identifier, title, width) in [
            ("name", "Name", CGFloat(230)),
            ("location", "Path", CGFloat(330)),
            ("size", "Size", CGFloat(90)),
            ("date", "Date modified", CGFloat(130))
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

        searchButton.target = self
        searchButton.action = #selector(startSearch(_:))
        revealButton.title = "Go to File"
        revealButton.target = self
        revealButton.action = #selector(goToFile(_:))
        revealButton.setAccessibilityIdentifier("search-go-to-file")
        cancelButton.title = "Stop"
        cancelButton.target = self
        cancelButton.action = #selector(cancelSearchAction(_:))
        cancelButton.setAccessibilityIdentifier("search-stop-button")
        templateButton.target = self
        templateButton.action = #selector(saveTemplate(_:))
        loadTemplateButton.target = self
        loadTemplateButton.action = #selector(loadTemplate(_:))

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
            NSTextField(labelWithString: "Depth"), depthField,
            NSTextField(labelWithString: "Min size"), minimumSizeField,
            NSTextField(labelWithString: "Max size"), maximumSizeField,
            sizeUnitChoice,
            NSTextField(labelWithString: "Modified after"), modifiedAfterField,
            NSTextField(labelWithString: "Before"), modifiedBeforeField,
            NSTextField(labelWithString: "Not older than"), notOlderField,
            ageUnitChoice
        ])
        let attributesRow = row([hiddenButton, symlinkButton, executableButton, filesOnlyButton, directoriesOnlyButton])
        let optionsRow = row([modeChoice, progress, cancelButton, revealButton, templateButton, loadTemplateButton])
        let archivesRow = row([searchArchivesButton])
        let generalStack = NSStackView(views: [queryRow, textRow, contentOptions, archivesRow])
        generalStack.orientation = .vertical
        generalStack.spacing = 10
        let advancedStack = NSStackView(views: [advancedRow, attributesRow])
        advancedStack.orientation = .vertical
        advancedStack.spacing = 10
        let indexedStack = NSStackView(views: [NSTextField(labelWithString: "Spotlight indexed search is eventually consistent.")])
        indexedStack.orientation = .vertical
        let tabs = NSTabView()
        tabs.setAccessibilityIdentifier("search-tabs")
        for (name, view) in [("General", generalStack), ("Advanced", advancedStack), ("Indexed", indexedStack)] {
            let item = NSTabViewItem(identifier: name)
            item.label = name
            item.view = view
            tabs.addTabViewItem(item)
        }
        status.lineBreakMode = .byTruncatingMiddle
        status.setAccessibilityIdentifier("search-status-label")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        let stack = NSStackView(views: [tabs, optionsRow, status, scroll])
        stack.orientation = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        window?.contentView?.addSubview(stack)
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
            maximumSizeField.widthAnchor.constraint(equalToConstant: 72)
        ])
        contentField.placeholderString = "Text to find"
        nameRegexField.placeholderString = "Filename regex"
        depthField.placeholderString = "Unlimited"
        minimumSizeField.placeholderString = "Any"
        maximumSizeField.placeholderString = "Any"
        modifiedAfterField.placeholderString = "YYYY-MM-DD"
        modifiedBeforeField.placeholderString = "YYYY-MM-DD"
        notOlderField.placeholderString = "N"
    }

    @objc private func modeChanged(_ sender: Any?) { updateModeStatus() }

    private func updateModeStatus() {
        if modeChoice.selectedSegment == 1 {
            status.stringValue = "Indexed Spotlight search is eventually consistent. Root: \(root.path)"
        } else {
            status.stringValue = "Complete filesystem search. Root: \(root.path)"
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
        if searching { progress.startAnimation(nil) } else { progress.stopAnimation(nil) }
    }

    @objc private func startSearch(_ sender: Any?) {
        let patterns = queryField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let contentText = contentField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !patterns.isEmpty || (contentEnabledButton.state == .on && !contentText.isEmpty) else {
            status.stringValue = "Enter name patterns or text to find."
            return
        }
        let criteria: SearchCriteria
        do { criteria = try makeCriteria(patterns: patterns.isEmpty ? "*" : patterns, contentText: contentText) }
        catch {
            status.stringValue = "Invalid search criteria: \(error.localizedDescription)"
            return
        }
        persistCurrentCriteria()
        let generation = UUID()
        searchTask?.cancel()
        progressRelay.finish()
        searchGeneration = generation
        results = []
        table.reloadData()
        setSearching(true)
        let indexed = modeChoice.selectedSegment == 1
        status.stringValue = indexed
            ? "Searching the Spotlight index (eventually consistent)…"
            : "Searching the filesystem…"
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
                if indexed {
                    let indexedResults = try await SpotlightDirectorySearcher().search(request) { update in
                        relay.submit(update) { [weak self] progress in
                            Task { @MainActor [weak self] in
                                guard let self, self.searchGeneration == generation else { return }
                                self.status.stringValue = "Indexed search: \(progress.matchCount) results so far…"
                            }
                        }
                    }
                    report = indexedResults.report
                    metadata = indexedResults.metadata
                } else {
                    let worker = Task.detached(priority: .userInitiated) {
                        try SearchCriteria.walk(roots: roots, criteria: criteria) { update in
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
                                    self.status.stringValue = "Visited \(visited) entries · \(count) results…"
                                }
                            }
                        }
                    }
                    (report, metadata) = try await withTaskCancellationHandler {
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
                        return (report, metadata)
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
                table.reloadData()
                setSearching(false)
                let method = indexed ? "Indexed results (eventually consistent)" : "Complete results"
                let issueSummary = report.issues.isEmpty ? "" : " · \(report.issues.count) search issues"
                status.stringValue = "\(results.count) results · \(method)" +
                    (skippedArchiveEntries > 0 ? " · \(skippedArchiveEntries) large archive entries skipped (>16 MiB)" : "") +
                    issueSummary
                status.toolTip = report.issues.map { "\($0.url.path): \($0.message)" }.joined(separator: "\n")
                searchTask = nil
                completedSearchGeneration &+= 1
                publishReadiness()
            } catch is CancellationError {
                guard searchGeneration == generation else { return }
                progressRelay.finish()
                setSearching(false)
                status.stringValue = "Search stopped."
                searchTask = nil
                completedSearchGeneration &+= 1
                publishReadiness()
            } catch {
                guard searchGeneration == generation else { return }
                progressRelay.finish()
                setSearching(false)
                status.stringValue = "Search failed: \(error.localizedDescription)"
                searchTask = nil
                completedSearchGeneration &+= 1
                publishReadiness()
            }
        }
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
        alert.messageText = "Save Search Template"
        let name = NSTextField(string: "")
        name.placeholderString = "Template name"
        name.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = name
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try SearchTemplateStore.applicationSupportStore().save(currentCriteria(), named: name.stringValue)
            status.stringValue = "Saved template “\(name.stringValue)”"
        } catch {
            status.stringValue = "Could not save template: \(error.localizedDescription)"
        }
    }

    @objc private func loadTemplate(_ sender: Any?) {
        do {
            let store = try SearchTemplateStore.applicationSupportStore()
            let names = try store.names()
            guard !names.isEmpty else { status.stringValue = "No saved search templates."; return }
            let alert = NSAlert()
            alert.messageText = "Load Search Template"
            let choice = NSPopUpButton()
            choice.addItems(withTitles: names)
            choice.frame = NSRect(x: 0, y: 0, width: 260, height: 26)
            alert.accessoryView = choice
            alert.addButton(withTitle: "Load")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn,
                  let criteria = try store.load(named: choice.titleOfSelectedItem ?? "") else { return }
            apply(criteria)
        } catch {
            status.stringValue = "Could not load templates: \(error.localizedDescription)"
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
        catch { status.stringValue = "Could not remember search criteria: \(error.localizedDescription)" }
    }

    @objc private func goToFile(_ sender: Any?) {
        reveal(results[table.selectedRow].url)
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
        let count = MDQueryGetResultCount(query)
        for index in 0..<count {
            try Task.checkCancellation()
            guard let itemPointer = MDQueryGetResultAtIndex(query, index) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(itemPointer).takeUnretainedValue()
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String else { continue }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard isWithinRoot(url, root: root), FileManager.default.fileExists(atPath: url.path) else { continue }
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
        return SpotlightSearchResults(report: report, metadata: metadata)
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
        case .invalidQuery: return "Spotlight could not parse this search."
        case .couldNotStart: return "Spotlight search could not be started."
        }
    }
}
