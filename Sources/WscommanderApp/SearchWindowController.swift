import AppKit
import CoreServices
import os
import WscommanderCore

@MainActor
final class SearchWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private var root: URL
    private let queryField = NSSearchField()
    private let matchChoice = NSSegmentedControl(labels: ["Names", "Names + contents"], trackingMode: .selectOne, target: nil, action: nil)
    private let modeChoice = NSSegmentedControl(labels: ["Complete", "Indexed"], trackingMode: .selectOne, target: nil, action: nil)
    private let table = NSTableView()
    private let status = NSTextField(labelWithString: "Enter a query to search this folder and its descendants.")
    private let progress = NSProgressIndicator()
    private let searchButton = NSButton(title: "Search", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private let revealButton = NSButton(title: "Reveal in Finder", target: nil, action: nil)
    private var results: [DirectorySearchResult] = []
    private var searchTask: Task<Void, Never>?
    private var searchGeneration = UUID()
    private let progressRelay = SearchProgressRelay()
    private let signposter = OSSignposter(subsystem: "com.wscommander.app", category: "Search")

    init(root: URL) {
        self.root = root.standardizedFileURL
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 520), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Search"
        window.minSize = NSSize(width: 620, height: 380)
        super.init(window: window)
        window.delegate = self
        buildInterface()
        setSearching(false)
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
        cell.textField?.stringValue = identifier.rawValue == "name" ? result.url.lastPathComponent : result.url.deletingLastPathComponent().path
        return cell
    }

    private func buildInterface() {
        queryField.placeholderString = "Search names or text"
        queryField.setAccessibilityIdentifier("search-query-field")
        queryField.target = self
        queryField.action = #selector(startSearch(_:))
        matchChoice.selectedSegment = 0
        modeChoice.selectedSegment = 0
        modeChoice.setAccessibilityIdentifier("search-mode-choice")
        modeChoice.target = self
        modeChoice.action = #selector(modeChanged(_:))

        let nameColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        nameColumn.title = "Name"
        nameColumn.width = 260
        table.addTableColumn(nameColumn)
        let locationColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("location"))
        locationColumn.title = "Location"
        locationColumn.width = 420
        table.addTableColumn(locationColumn)
        table.dataSource = self
        table.delegate = self
        table.doubleAction = #selector(openSelected(_:))
        table.target = self
        table.setAccessibilityIdentifier("search-results-table")

        searchButton.target = self
        searchButton.action = #selector(startSearch(_:))
        let cancelButton = self.cancelButton
        cancelButton.target = self
        cancelButton.action = #selector(cancelSearchAction(_:))
        let revealButton = self.revealButton
        revealButton.target = self
        revealButton.action = #selector(revealSelected(_:))

        progress.isIndeterminate = true
        progress.controlSize = .small
        progress.isDisplayedWhenStopped = false
        let queryRow = NSStackView(views: [queryField, searchButton])
        queryRow.orientation = .horizontal
        queryRow.spacing = 8
        let optionsRow = NSStackView(views: [matchChoice, modeChoice, progress, cancelButton, revealButton])
        optionsRow.orientation = .horizontal
        optionsRow.spacing = 8
        optionsRow.alignment = .centerY
        status.lineBreakMode = .byTruncatingMiddle
        status.setAccessibilityIdentifier("search-status-label")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        let stack = NSStackView(views: [queryRow, optionsRow, status, scroll])
        stack.orientation = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        window?.contentView?.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: window!.contentView!.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: window!.contentView!.trailingAnchor),
            stack.topAnchor.constraint(equalTo: window!.contentView!.topAnchor),
            stack.bottomAnchor.constraint(equalTo: window!.contentView!.bottomAnchor),
            queryRow.heightAnchor.constraint(equalToConstant: 28),
            optionsRow.heightAnchor.constraint(equalToConstant: 25),
            status.heightAnchor.constraint(equalToConstant: 18),
            searchButton.widthAnchor.constraint(equalToConstant: 90),
            cancelButton.widthAnchor.constraint(equalToConstant: 76),
            revealButton.widthAnchor.constraint(equalToConstant: 120)
        ])
    }

    @objc private func modeChanged(_ sender: Any?) { updateModeStatus() }

    private func updateModeStatus() {
        if modeChoice.selectedSegment == 1 {
            status.stringValue = "Indexed Spotlight search is eventually consistent. Root: \(root.path)"
        } else {
            status.stringValue = "Complete filesystem search. Root: \(root.path)"
        }
    }
    private func setSearching(_ searching: Bool) {
        queryField.isEnabled = !searching
        matchChoice.isEnabled = !searching
        modeChoice.isEnabled = !searching
        searchButton.isEnabled = !searching
        cancelButton.isEnabled = searching
        if searching { progress.startAnimation(nil) } else { progress.stopAnimation(nil) }
    }

    @objc private func startSearch(_ sender: Any?) {
        let query = queryField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { status.stringValue = "Enter a search term."; return }
        searchTask?.cancel()
        progressRelay.finish()
        let generation = UUID()
        searchGeneration = generation
        results = []
        table.reloadData()
        setSearching(true)
        status.stringValue = modeChoice.selectedSegment == 1
            ? "Searching the Spotlight index (eventually consistent)…"
            : "Searching the filesystem…"
        let request = DirectorySearchRequest(root: root, query: query, includeContents: matchChoice.selectedSegment == 1)
        let indexed = modeChoice.selectedSegment == 1
        let relay = progressRelay
        searchTask = Task { [weak self] in
            guard let self else { return }
            let interval = signposter.beginInterval(indexed ? "Indexed Search" : "Direct Search")
            defer { signposter.endInterval(indexed ? "Indexed Search" : "Direct Search", interval) }
            do {
                let searcher: any DirectorySearching = indexed ? SpotlightDirectorySearcher() : LocalDirectorySearcher()
                let report = try await searcher.search(request) { update in
                    relay.submit(update) { [weak self] progress in
                        Task { @MainActor [weak self] in
                            guard let self, self.searchGeneration == generation else { return }
                            self.status.stringValue = indexed
                                ? "Indexed search: \(progress.matchCount) results so far…"
                                : "Visited \(progress.visitedEntries) entries · \(progress.matchCount) results…"
                        }
                    }
                }
                guard !Task.isCancelled, searchGeneration == generation else { return }
                progressRelay.finish()
                results = report.results
                table.reloadData()
                setSearching(false)
                let skips = report.skippedBinaryFiles + report.skippedLargeFiles
                let details = [report.issues.isEmpty ? nil : "\(report.issues.count) inaccessible", skips == 0 ? nil : "\(skips) content files skipped"].compactMap { $0 }
                let method = indexed ? "Indexed results (eventually consistent)" : "Complete results"
                status.stringValue = (["\(results.count) results", method] + details).joined(separator: " · ")
                searchTask = nil
            } catch is CancellationError {
                guard searchGeneration == generation else { return }
                progressRelay.finish()
                setSearching(false)
                status.stringValue = "Search cancelled."
                searchTask = nil
            } catch {
                guard searchGeneration == generation else { return }
                progressRelay.finish()
                setSearching(false)
                status.stringValue = "Search failed: \(error.localizedDescription)"
                searchTask = nil
            }
        }
    }

    @objc private func cancelSearchAction(_ sender: Any?) { cancelSearch() }

    private func cancelSearch() {
        searchTask?.cancel()
        progressRelay.finish()
        setSearching(false)
    }

    @objc private func openSelected(_ sender: Any?) {
        let clickedRow = table.clickedRow
        guard results.indices.contains(clickedRow) else { return }
        _ = NSWorkspace.shared.open(results[clickedRow].url)
    }

    @objc private func revealSelected(_ sender: Any?) {
        guard results.indices.contains(table.selectedRow) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([results[table.selectedRow].url])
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

private struct SpotlightDirectorySearcher: DirectorySearching {
    func search(
        _ request: DirectorySearchRequest,
        progress: @escaping @Sendable (DirectorySearchProgress) -> Void
    ) async throws -> DirectorySearchReport {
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
    ) throws -> DirectorySearchReport {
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
        let count = MDQueryGetResultCount(query)
        for index in 0..<count {
            try Task.checkCancellation()
            guard let itemPointer = MDQueryGetResultAtIndex(query, index) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(itemPointer).takeUnretainedValue()
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String else { continue }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard isWithinRoot(url, root: root), FileManager.default.fileExists(atPath: url.path) else { continue }
            results.append(DirectorySearchResult(url: url, matches: [request.includeContents ? .content : .name]))
        }
        progress(DirectorySearchProgress(visitedEntries: count, matchCount: results.count))
        return DirectorySearchReport(results: results.sorted { $0.url.path < $1.url.path }, issues: [], visitedEntries: count, skippedBinaryFiles: 0, skippedLargeFiles: 0)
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
