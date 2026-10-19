import Darwin
import AppKit
import WscommanderCore
import QuickLookUI
import os

@MainActor
final class PaneViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSSearchFieldDelegate, @preconcurrency QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    private let listing: any DirectoryListing
    private var sourceEntries: [FileEntry] = []
    private var visibleEntries: [FileEntry] = []
    private var listingTask: Task<Void, Never>?
    private var recursiveSizeTask: Task<Void, Never>?
    private var recursiveSizes: [String: Int64] = [:]
    private var pendingSelectionName: String?
    private let directoryWatcher: any DirectoryWatching = FSEventsDirectoryWatcher()
    private var recursiveSizeRequest = UUID()
    private var watchState = DirectoryWatchState()
    private var watchToken: DirectoryWatchToken?
    private var watchSession: DirectoryWatchSession?
    private var watchTask: Task<Void, Never>?
    private var watchRefreshTask: Task<Void, Never>?
    private var watchRefreshToken: DirectoryWatchToken?
    private var watcherWarning: String?
    private var generation = UUID()
    private let paneID: String
    private let pathField = NSTextField()
    private let filterField = NSSearchField()
    private let table = CommanderTableView()
    private let status = NSTextField(labelWithString: "")
    private let scrollView = NSScrollView()
    private let locationMenu = NSPopUpButton()
    private let tabStrip = NSStackView()
    private var isActive = false
    private let modifiedDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()
    private static let fileByteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter
    }()
    private static func displayBytes(_ value: Int64) -> String {
        guard value >= 1_024 else { return "\(max(value, 0)) B" }
        return fileByteFormatter.string(fromByteCount: value)
    }
    private let signposter = OSSignposter(subsystem: "com.wscommander.app", category: "Directory Listing")
    private var previewURLs: [URL] = []

    var tabs: PaneTabs
    var navigation: PaneNavigation {
        get { tabs.activeNavigation }
        set { tabs.activeNavigation = newValue }
    }
    var sort: DirectorySort {
        didSet { if isViewLoaded { updateVisibleRows(); onSortChanged?() } }
    }
    var showHiddenFiles: Bool
    var onActivate: (() -> Void)?
    var onSwitchPane: (() -> Void)?
    var onNavigationChanged: (() -> Void)?
    var onSortChanged: (() -> Void)?
    var onCopy: (() -> Void)?
    var onMove: (() -> Void)?
    var onRename: (() -> Void)?
    var onCreateFolder: (() -> Void)?
    var onTrash: (() -> Void)?
    var onInspect: (() -> Void)?
    var onEdit: (() -> Void)?
    var onCreateTextFile: (() -> Void)?
    var onSelectGroup: (() -> Void)?
    var onUnselectGroup: (() -> Void)?
    var onInvertSelection: (() -> Void)?

    var selectedEntries: [FileEntry] {
        table.selectedRowIndexes.compactMap { row in
            visibleEntries.indices.contains(row) && visibleEntries[row].name != ".." ? visibleEntries[row] : nil
        }
    }

    init(paneID: String, tabPaths: [String], activeTabIndex: Int, sort: DirectorySort, showHidden: Bool, recents: [String], listing: any DirectoryListing = LocalDirectoryListing()) {
        self.paneID = paneID
        self.tabs = PaneTabs(paths: tabPaths, activeIndex: activeTabIndex, home: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true))
        self.sort = sort
        self.showHiddenFiles = showHidden
        self.listing = listing
        super.init(nibName: nil, bundle: nil)
        tabs.restoreRecentLocations(recents.map { URL(fileURLWithPath: $0, isDirectory: true) })
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    deinit {
        listingTask?.cancel()
        recursiveSizeTask?.cancel()
        watchRefreshTask?.cancel()
        watchTask?.cancel()
        watchSession?.stop()
    }

    override func loadView() {
        let root = NSView()
        let header = NSStackView()
        header.orientation = .horizontal
        header.spacing = 6
        locationMenu.setAccessibilityLabel("Current volume and recent locations")
        locationMenu.cell?.wraps = false
        locationMenu.cell?.lineBreakMode = .byTruncatingTail
        locationMenu.setAccessibilityIdentifier("pane-\(paneID)-volume-menu")
        locationMenu.target = self
        locationMenu.action = #selector(selectRecent(_:))
        pathField.setAccessibilityIdentifier("pane-\(paneID)-path")
        pathField.placeholderString = "Path"
        pathField.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        pathField.delegate = self
        pathField.target = self
        pathField.action = #selector(commitPath(_:))
        filterField.placeholderString = "Filter"
        filterField.sendsSearchStringImmediately = true
        filterField.delegate = self
        filterField.target = self
        filterField.action = #selector(filterChanged(_:))
        header.addArrangedSubview(locationMenu)
        header.addArrangedSubview(pathField)
        header.addArrangedSubview(filterField)
        tabStrip.orientation = .horizontal
        tabStrip.distribution = .fill
        tabStrip.spacing = 4
        tabStrip.alignment = .centerY
        tabStrip.setAccessibilityIdentifier("pane-\(paneID)-tabs")
        let tabSpacer = NSView()
        tabSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        tabSpacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tabStrip.addArrangedSubview(tabSpacer)
        let addTab = NSButton(title: "+", target: self, action: #selector(createTab(_:)))
        addTab.bezelStyle = .texturedRounded
        addTab.setAccessibilityLabel("New tab")
        addTab.setAccessibilityIdentifier("pane-\(paneID)-new-tab")
        tabStrip.addArrangedSubview(addTab)
        let closeTab = NSButton(title: "×", target: self, action: #selector(closeTab(_:)))
        closeTab.bezelStyle = .texturedRounded
        closeTab.setAccessibilityLabel("Close active tab")
        closeTab.setAccessibilityIdentifier("pane-\(paneID)-close-tab")
        tabStrip.addArrangedSubview(closeTab)
        for (identifier, title, width) in [("name", "Name", 180.0), ("extension", "Ext", 45.0), ("size", "Size", 70.0), ("date", "Date", 145.0), ("attributes", "Attributes", 75.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
            column.title = title
            column.width = width
            switch identifier {
            case "name": column.minWidth = 110
            case "extension": column.minWidth = 35
            case "size": column.minWidth = 55
            case "date": column.minWidth = 125
            default: column.minWidth = 60
            }
            table.addTableColumn(column)
        }
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.style = .fullWidth
        table.rowHeight = 20
        table.usesAlternatingRowBackgroundColors = true
        table.intercellSpacing = NSSize(width: 2, height: 0)
        table.selectionHighlightStyle = .regular
        table.setAccessibilityIdentifier("\(paneID)-pane-table")
        table.dataSource = self
        table.delegate = self
        status.setAccessibilityIdentifier("pane-\(paneID)-status")
        table.allowsMultipleSelection = true
        table.onActivate = { [weak self] in self?.onActivate?() }
        table.onSwitchPane = { [weak self] in self?.onSwitchPane?() }
        table.onOpen = { [weak self] in self?.openSelected(nil) }
        table.onGoUp = { [weak self] in self?.goUp() }
        table.onQuickLook = { [weak self] in self?.toggleQuickLook() }
        table.onRefresh = { [weak self] in self?.refresh() }
        table.onCopy = { [weak self] in self?.onCopy?() }
        table.onMove = { [weak self] in self?.onMove?() }
        table.onRename = { [weak self] in self?.onRename?() }
        table.onMarkCurrent = { [weak self] in self?.toggleCurrentMarkAndAdvance() }
        table.onEdit = { [weak self] in self?.onEdit?() }
        table.onCreateTextFile = { [weak self] in self?.onCreateTextFile?() }
        table.onSelectGroup = { [weak self] in self?.onSelectGroup?() }
        table.onUnselectGroup = { [weak self] in self?.onUnselectGroup?() }
        table.onInvertSelection = { [weak self] in self?.onInvertSelection?() }
        table.onCreateFolder = { [weak self] in self?.onCreateFolder?() }
        table.onTrash = { [weak self] in self?.onTrash?() }
        table.onInspect = { [weak self] in self?.onInspect?() }
        table.doubleAction = #selector(openSelected(_:))
        table.target = self
        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        status.alignment = .left
        status.font = .systemFont(ofSize: 10)
        status.lineBreakMode = .byTruncatingTail
        status.textColor = .secondaryLabelColor

        let stack = NSStackView(views: [tabStrip, header, scrollView, status])
        stack.orientation = .vertical
        stack.spacing = 7
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            tabStrip.heightAnchor.constraint(equalToConstant: 26),
            header.heightAnchor.constraint(equalToConstant: 28),
            status.heightAnchor.constraint(equalToConstant: 18),
            locationMenu.widthAnchor.constraint(equalToConstant: 160),
            filterField.widthAnchor.constraint(equalToConstant: 120)
        ])
        view = root
        updateTabStrip()
        updatePathDisplay()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.wantsLayer = true
        view.layer?.cornerRadius = 3
        loadDirectory()
    }

    func setActive(_ active: Bool) {
        isActive = active
        view.wantsLayer = true
        view.layer?.borderWidth = active ? 2 : 1
        view.layer?.borderColor = (active ? NSColor.controlAccentColor : NSColor.separatorColor).cgColor
        view.setAccessibilityLabel(active ? "Active pane" : "Inactive pane")
    }

    func focusTable() { view.window?.makeFirstResponder(table) }
    var terminalLocation: URL {
        guard let selected = selectedEntries.first, selected.isDirectory else { return navigation.location }
        return selected.url
    }

    func showQuickLook() {
        let selected = selectedEntries
        guard !selected.isEmpty else { setStatus("Select one or more items to preview."); return }
        previewURLs = selected.map(\.url)
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.updateController()
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }
    func toggleQuickLook() {
        if QLPreviewPanel.sharedPreviewPanelExists(),
           let panel = QLPreviewPanel.shared(),
           panel.isVisible {
            panel.orderOut(nil)
            focusTable()
            return
        }
        if let directory = selectedEntries.first(where: \.isDirectory) {
            calculateRecursiveSize(of: directory)
        } else {
            showQuickLook()
        }
    }

    private func calculateRecursiveSize(of entry: FileEntry) {
        recursiveSizeTask?.cancel()
        let request = UUID()
        recursiveSizeRequest = request
        setStatus("Calculating size of \(entry.name)…")
        let url = entry.url
        let worker = Task.detached(priority: .utility) { () -> Int64 in
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
            guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: []) else { return 0 }
            var total: Int64 = 0
            while let item = enumerator.nextObject() as? URL {
                if Task.isCancelled { return -1 }
                guard let values = try? item.resourceValues(forKeys: keys) else { continue }
                if values.isSymbolicLink == true {
                    enumerator.skipDescendants()
                    continue
                }
                guard values.isDirectory != true else { continue }
                total += Int64(values.fileSize ?? 0)
            }
            return total
        }
        recursiveSizeTask = Task { [weak self] in
            let size = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
            guard let self, !Task.isCancelled, size >= 0, request == self.recursiveSizeRequest else { return }
            self.recursiveSizes[url.path] = size
            self.updateVisibleRows()
        }
    }

    func presentSharePicker() {
        let urls = selectedEntries.map(\.url)
        guard !urls.isEmpty else { setStatus("Select one or more items to share."); return }
        let picker = NSSharingServicePicker(items: urls)
        picker.show(relativeTo: table.bounds, of: table, preferredEdge: .minY)
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel) {
        panel.dataSource = self
        panel.delegate = self
    }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel) {
        panel.dataSource = nil
        panel.delegate = nil
        previewURLs = []
        Task { @MainActor [weak self] in
            guard let self, isActive else { return }
            focusTable()
        }
    }
    func numberOfPreviewItems(in panel: QLPreviewPanel) -> Int { previewURLs.count }
    func previewPanel(_ panel: QLPreviewPanel, previewItemAt index: Int) -> QLPreviewItem {
        previewURLs[index] as NSURL
    }
    func focusPathField() { view.window?.makeFirstResponder(pathField); pathField.selectText(nil) }
    func setStatus(_ message: String) { status.stringValue = message }
    func numberOfRows(in tableView: NSTableView) -> Int { visibleEntries.count }
    private func toggleCurrentMarkAndAdvance() {
        let row = table.selectedRow >= 0 ? table.selectedRow : 0
        guard visibleEntries.indices.contains(row) else { return }
        var selected = table.selectedRowIndexes
        if selected.contains(row) { selected.remove(row) } else { selected.insert(row) }
        table.selectRowIndexes(selected, byExtendingSelection: false)
        if row + 1 < visibleEntries.count {
            table.selectRowIndexes(IndexSet(integer: row + 1), byExtendingSelection: true)
            table.scrollRowToVisible(row + 1)
        }
    }

    func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
        let key = tableColumn.identifier.rawValue
        guard let column = SortColumn(rawValue: key) else { return }
        sort = sort.toggled(for: column)
    }
    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        guard let tableColumn, tableColumn.identifier.rawValue == "name", visibleEntries.indices.contains(row) else { return nil }
        return visibleEntries[row].name
    }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let entry = visibleEntries[row]
        let columnID = tableColumn?.identifier ?? NSUserInterfaceItemIdentifier("name")
        let cell = tableView.makeView(withIdentifier: columnID, owner: self) as? NSTableCellView ?? {
            let result = NSTableCellView()
            let image = NSImageView()
            image.translatesAutoresizingMaskIntoConstraints = false
            image.imageScaling = .scaleProportionallyDown
            let text = NSTextField(labelWithString: "")
            text.lineBreakMode = .byTruncatingMiddle
            text.translatesAutoresizingMaskIntoConstraints = false
            result.addSubview(image)
            result.addSubview(text)
            result.imageView = image
            result.textField = text
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: result.leadingAnchor, constant: 3),
                image.centerYAnchor.constraint(equalTo: result.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 16),
                image.heightAnchor.constraint(equalToConstant: 16),
                text.leadingAnchor.constraint(equalTo: columnID.rawValue == "name" ? image.trailingAnchor : result.leadingAnchor, constant: 4),
                text.trailingAnchor.constraint(equalTo: result.trailingAnchor, constant: -4),
                text.centerYAnchor.constraint(equalTo: result.centerYAnchor)
            ])
            result.identifier = columnID
            return result
        }()
        switch columnID.rawValue {
        case "name":
            cell.textField?.stringValue = entry.name
            cell.textField?.font = .systemFont(ofSize: 12.5)
            cell.imageView?.image = entry.name == ".."
                ? NSImage(systemSymbolName: "arrow.turn.up.left", accessibilityDescription: "Parent folder")
                : NSWorkspace.shared.icon(forFile: entry.url.path)
        case "extension":
            cell.textField?.stringValue = entry.isDirectory ? "" : URL(fileURLWithPath: entry.name).pathExtension
        case "size":
            if let size = recursiveSizes[entry.url.path] {
                cell.textField?.stringValue = Self.displayBytes(size)
            } else {
                cell.textField?.stringValue = entry.isDirectory ? "<DIR>" : Self.displayBytes(entry.size)
            }
            cell.textField?.alignment = .right
            cell.textField?.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        case "date":
            cell.textField?.stringValue = entry.modifiedAt.map(modifiedDateFormatter.string(from:)) ?? ""
            cell.textField?.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        default:
            cell.textField?.stringValue = entry.attributes
            cell.textField?.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        }
        cell.textField?.textColor = .labelColor
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        onActivate?()
        updateStatus()
    }

    func controlTextDidBeginEditing(_ notification: Notification) { onActivate?() }
    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSSearchField === filterField { updateVisibleRows() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if control === pathField && commandSelector == #selector(NSResponder.cancelOperation(_:)) { focusTable(); return true }
        return false
    }

    @objc private func filterChanged(_ sender: Any?) { updateVisibleRows() }

    @objc private func commitPath(_ sender: Any?) {
        let path = pathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { updatePathDisplay(); return }
        navigate(.open(URL(fileURLWithPath: NSString(string: path).expandingTildeInPath, isDirectory: true)))
    }

    @objc private func selectRecent(_ sender: NSPopUpButton) {
        guard let path = sender.selectedItem?.representedObject as? String else { return }
        navigate(.open(URL(fileURLWithPath: path, isDirectory: true)))
    }

    @objc private func chooseRecent(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        navigate(.open(URL(fileURLWithPath: path, isDirectory: true)))
    }

    @objc private func openSelected(_ sender: Any?) {
        guard let entry = selectedEntries.first ?? (table.selectedRow >= 0 && visibleEntries.indices.contains(table.selectedRow) ? visibleEntries[table.selectedRow] : nil) else { return }
        if entry.name == ".." { goUp() }
        else if entry.isDirectory { navigate(.open(entry.url)) }
        else if NSWorkspace.shared.open(entry.url) { setStatus("Opened \(entry.name)") }
        else { setStatus("Could not open \(entry.name)") }
    }

    func exchangeContents(with other: PaneViewController) {
        let previousTabs = tabs
        let previousSort = sort
        tabs = other.tabs
        other.tabs = previousTabs
        sort = other.sort
        other.sort = previousSort
        displayActiveTab()
        other.displayActiveTab()
    }
    func goUp() { navigate(.up) }
    func goHome() { navigate(.home) }
    func goToLocation(_ url: URL) { navigate(.open(url)) }
    func goBack() { navigate(.back) }
    func goForward() { navigate(.forward) }
    func refresh(selecting name: String? = nil) {
        pendingSelectionName = name
        loadDirectory(selecting: name)
    }

    private func selectPendingEntryIfAvailable(named name: String) {
        guard let row = visibleEntries.firstIndex(where: { $0.name == name }) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }
    func selectEntry(named name: String) {
        pendingSelectionName = name
        selectPendingEntryIfAvailable(named: name)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.pendingSelectionName == name else { return }
            self.pendingSelectionName = nil
        }
    }
    var recentPaths: [URL] {
        tabs.navigations.flatMap(\.recentLocations)
    }

    func createTab() {
        onActivate?()
        _ = tabs.createTab(at: navigation.location)
        displayActiveTab()
    }

    func closeTab() {
        onActivate?()
        guard tabs.closeActiveTab() else { return }
        displayActiveTab()
    }

    func selectNextTab() {
        onActivate?()
        guard tabs.navigations.count > 1 else { return }
        _ = tabs.switchToTab(at: (tabs.activeIndex + 1) % tabs.navigations.count)
        displayActiveTab()
    }

    func selectPreviousTab() {
        onActivate?()
        guard tabs.navigations.count > 1 else { return }
        _ = tabs.switchToTab(at: (tabs.activeIndex + tabs.navigations.count - 1) % tabs.navigations.count)
        displayActiveTab()
    }

    @objc private func createTab(_ sender: Any?) { createTab() }
    @objc private func closeTab(_ sender: Any?) { closeTab() }
    @objc private func selectTab(_ sender: NSButton) {
        onActivate?()
        guard tabs.navigations.indices.contains(sender.tag) else { return }
        guard sender.tag != tabs.activeIndex else {
            sender.state = .on
            return
        }
        guard tabs.switchToTab(at: sender.tag) else { return }
        displayActiveTab()
    }

    private func displayActiveTab() {
        listingTask?.cancel()
        stopWatching()
        generation = UUID()
        sourceEntries = []
        visibleEntries = []
        table.deselectAll(nil)
        table.reloadData()
        updatePathDisplay()
        updateTabStrip()
        onNavigationChanged?()
        loadDirectory()
        focusTable()
    }

    func updateVisibleRows() {
        let sorted = DirectoryView(entries: sourceEntries, sort: sort, filter: filterField.stringValue, showHiddenFiles: showHiddenFiles).entries
        visibleEntries = sorted
        if navigation.location.deletingLastPathComponent() != navigation.location {
            visibleEntries.insert(FileEntry(url: navigation.location.deletingLastPathComponent(), name: "..", isDirectory: true, size: 0, modifiedAt: nil), at: 0)
        }
        table.reloadData()
        updateStatus()
        let labels = ["name": "Name", "extension": "Ext", "size": "Size", "date": "Date", "attributes": "Attributes"]
        table.tableColumns.forEach { column in
            let identifier = column.identifier.rawValue
            column.title = (labels[identifier] ?? identifier) + (identifier == sort.column.rawValue ? (sort.ascending ? " ▲" : " ▼") : "")
        }
        if let requestedName = pendingSelectionName {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.pendingSelectionName == requestedName else { return }
                self.selectPendingEntryIfAvailable(named: requestedName)
            }
        }
    }

    private func updateStatus() {
        let files = visibleEntries.filter { $0.name != ".." }
        let selected = selectedEntries
        let fileCount = files.filter { !$0.isDirectory }.count
        let folderCount = files.count - fileCount
        let selectedFileCount = selected.filter { !$0.isDirectory }.count
        let selectedFolderCount = selected.count - selectedFileCount
        let selectedSize = selected.reduce(Int64(0)) { total, entry in
            total + (entry.isDirectory ? recursiveSizes[entry.url.path] ?? 0 : entry.size)
        }
        let totalSize = files.reduce(Int64(0)) { total, entry in
            total + (entry.isDirectory ? recursiveSizes[entry.url.path] ?? 0 : entry.size)
        }
        let capacity = try? navigation.location.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey])
        let free = capacity?.volumeAvailableCapacity.map { Self.displayBytes(Int64($0)) } ?? "?"
        let total = capacity?.volumeTotalCapacity.map { Self.displayBytes(Int64($0)) } ?? "?"
        let message = "\(Self.displayBytes(selectedSize)) / \(Self.displayBytes(totalSize)) in \(selectedFileCount) / \(fileCount) files, \(selectedFolderCount) / \(folderCount) folders · \(free) free of \(total)"
        status.stringValue = watcherWarning.map { "\(message) · Watching unavailable: \($0)" } ?? message
    }

    func selectGroup(pattern: String, selecting: Bool) {
        let matcher = FileNamePattern.Matcher(patterns: pattern)
        var indexes = table.selectedRowIndexes
        for (row, entry) in visibleEntries.enumerated() where entry.name != ".." && matcher.matches(entry.name) {
            if selecting { indexes.insert(row) } else { indexes.remove(row) }
        }
        table.selectRowIndexes(indexes, byExtendingSelection: false)
        updateStatus()
    }
    @discardableResult
    func selectEntries(named names: Set<String>, extendSelection: Bool = false) -> [String] {
        var indexes = extendSelection ? table.selectedRowIndexes : IndexSet()
        var foundNames = Set<String>()
        var firstRow: Int?
        for (row, entry) in visibleEntries.enumerated()
        where names.contains(entry.name) {
            indexes.insert(row)
            foundNames.insert(entry.name)
            firstRow = firstRow ?? row
        }
        table.selectRowIndexes(indexes, byExtendingSelection: false)
        if let firstRow { table.scrollRowToVisible(firstRow) }
        updateStatus()
        return names.subtracting(foundNames).sorted()
    }

    func invertSelection() {
        let selected = table.selectedRowIndexes
        var indexes = IndexSet()
        for row in visibleEntries.indices where visibleEntries[row].name != ".." && !selected.contains(row) { indexes.insert(row) }
        table.selectRowIndexes(indexes, byExtendingSelection: false)
        updateStatus()
    }
    private func navigate(_ action: NavigationAction) {
        do {
            guard let plan = try navigation.prepare(action) else { return }
            loadDirectory(using: plan)
        } catch {
            setStatus(error.localizedDescription)
        }
    }

    private func updatePathDisplay() {
        guard isViewLoaded else { return }
        pathField.stringValue = navigation.location.path
        locationMenu.removeAllItems()
        let mountedVolumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeNameKey, .volumeAvailableCapacityKey], options: [.skipHiddenVolumes]) ?? []
        let locationPath = navigation.location.standardizedFileURL.path
        let currentVolume = mountedVolumes.first { volume in
            let volumePath = volume.standardizedFileURL.path
            return locationPath == volumePath || locationPath.hasPrefix(volumePath.hasSuffix("/") ? volumePath : volumePath + "/")
        } ?? navigation.location
        let values = try? currentVolume.resourceValues(forKeys: [.volumeNameKey, .volumeAvailableCapacityKey])
        let currentTitle = values?.volumeName ?? currentVolume.lastPathComponent
        let current = NSMenuItem(title: currentTitle.isEmpty ? currentVolume.path : currentTitle, action: #selector(chooseRecent(_:)), keyEquivalent: "")
        current.target = self
        current.representedObject = navigation.location.path
        current.image = NSWorkspace.shared.icon(forFile: currentVolume.path)
        locationMenu.menu?.addItem(current)

        locationMenu.menu?.addItem(.separator())
        let recentHeader = NSMenuItem(title: "Recent", action: nil, keyEquivalent: "")
        recentHeader.isEnabled = false
        locationMenu.menu?.addItem(recentHeader)
        for url in navigation.recentLocations.reversed() {
            let item = NSMenuItem(title: url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent, action: #selector(chooseRecent(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url.path
            locationMenu.menu?.addItem(item)
        }

        locationMenu.menu?.addItem(.separator())
        addLocationMenuItem(title: "Home", url: FileManager.default.homeDirectoryForCurrentUser)
        for volume in mountedVolumes {
            let capacity = try? volume.resourceValues(forKeys: [.volumeNameKey, .volumeAvailableCapacityKey])
            let available = capacity?.volumeAvailableCapacity.map { Self.displayBytes(Int64($0)) } ?? "?"
            let name = capacity?.volumeName ?? volume.lastPathComponent
            addLocationMenuItem(title: "\(name) · \(available) free", url: volume)
        }
    }
    private func addLocationMenuItem(title: String, url: URL) {
        let item = NSMenuItem(title: title, action: #selector(chooseRecent(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = url.path
        locationMenu.menu?.addItem(item)
    }

    private func updateTabStrip() {
        guard isViewLoaded else { return }
        let controls = tabStrip.arrangedSubviews
        let fixedControls = Array(controls.suffix(3))
        controls.dropLast(3).forEach { tabStrip.removeArrangedSubview($0); $0.removeFromSuperview() }
        for (index, navigation) in tabs.navigations.enumerated() {
            let path = navigation.location.path
            let title = navigation.location.lastPathComponent.isEmpty ? path : navigation.location.lastPathComponent
            let button = NSButton(title: title, target: self, action: #selector(selectTab(_:)))
            button.tag = index
            button.bezelStyle = .texturedRounded
            button.setButtonType(.pushOnPushOff)
            button.state = index == tabs.activeIndex ? .on : .off
            button.setAccessibilityIdentifier("pane-\(paneID)-tab-\(index)")
            button.setAccessibilityLabel("Tab \(index + 1): \(path)")
            button.setAccessibilityValue(index == tabs.activeIndex ? "Active" : "Inactive")
            button.toolTip = path
            tabStrip.insertArrangedSubview(button, at: index)
        }
        if let close = fixedControls.last as? NSButton { close.isEnabled = tabs.navigations.count > 1 }
    }
    private func startWatching(_ location: URL) {
        stopWatching()
        watcherWarning = nil
        let token = watchState.startWatching(at: location)
        watchToken = token
        do {
            let session = try directoryWatcher.watch(location)
            watchSession = session
            watchTask = Task { [weak self] in
                defer {
                    session.stop()
                    if let self, self.watchToken == token {
                        _ = self.watchState.stopWatching(token)
                        self.watchToken = nil
                        self.watchSession = nil
                        self.watchTask = nil
                    }
                }
                for await batch in session.events {
                    guard let self, self.watchState.record(batch, for: token) else { continue }
                    self.scheduleReconciliation(for: token)
                }
            }
        } catch {
            _ = watchState.stopWatching(token)
            watchToken = nil
            watcherWarning = error.localizedDescription
        }
    }

    private func stopWatching() {
        if let watchToken { _ = watchState.stopWatching(watchToken) }
        watchToken = nil
        watchRefreshTask?.cancel()
        watchRefreshTask = nil
        watchRefreshToken = nil
        watchSession?.stop()
        watchSession = nil
        watchTask?.cancel()
        watchTask = nil
    }

    private func scheduleReconciliation(for token: DirectoryWatchToken) {
        guard watchRefreshTask == nil else { return }
        watchRefreshToken = token
        watchRefreshTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 150_000_000) }
            catch { return }
            guard let self,
                  self.watchRefreshToken == token,
                  self.watchState.isCurrent(token),
                  let batch = self.watchState.takePending(for: token) else { return }
            self.watchRefreshTask = nil
            self.watchRefreshToken = nil
            let message = batch.requiresFullReconciliation
                ? "Filesystem events were dropped; rebuilding the complete directory listing…"
                : "Directory changed; reconciling…"
            self.loadDirectory(statusMessage: message)
        }
    }

    private func loadDirectory(using plan: NavigationPlan? = nil, statusMessage: String? = nil, selecting selectionName: String? = nil) {
        listingTask?.cancel()
        recursiveSizeRequest = UUID()
        recursiveSizeTask?.cancel()
        recursiveSizeTask = nil
        if plan != nil { stopWatching() }
        let request = UUID()
        generation = request
        let destination = plan?.destination ?? navigation.location
        status.stringValue = statusMessage ?? (plan == nil ? "Loading…" : "Loading \(destination.path)…")
        listingTask = Task { [weak self] in
            guard let self else { return }
            let interval = signposter.beginInterval("Directory Listing")
            defer { signposter.endInterval("Directory Listing", interval) }
            do {
                let entries = try await listing.list(destination)
                guard !Task.isCancelled, generation == request else { return }
                if let plan {
                    do {
                        var navigation = self.navigation
                        try navigation.commit(plan)
                        self.navigation = navigation
                    }
                    catch {
                        setStatus("\(destination.path): \(error.localizedDescription)")
                        startWatching(navigation.location)
                        return
                    }
                    updatePathDisplay()
                    updateTabStrip()
                    onNavigationChanged?()
                }
                if plan != nil || watchToken == nil { startWatching(navigation.location) }
                sourceEntries = entries
                updateVisibleRows()
                if let selectionName { selectEntry(named: selectionName) }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, generation == request else { return }
                pathField.stringValue = navigation.location.path
                setStatus("\(destination.path): \(error.localizedDescription)")
                if watchToken == nil { startWatching(navigation.location) }
            }
        }
    }
}
