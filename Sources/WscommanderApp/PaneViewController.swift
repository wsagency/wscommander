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
    private let directoryWatcher: any DirectoryWatching = FSEventsDirectoryWatcher()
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
    private let signposter = OSSignposter(subsystem: "com.wscommander.app", category: "Directory Listing")
    private var previewURLs: [URL] = []

    var tabs: PaneTabs
    var navigation: PaneNavigation {
        get { tabs.activeNavigation }
        set { tabs.activeNavigation = newValue }
    }
    var sort: DirectorySort
    var showHiddenFiles: Bool
    var onActivate: (() -> Void)?
    var onSwitchPane: (() -> Void)?
    var onNavigationChanged: (() -> Void)?
    var onCopy: (() -> Void)?
    var onMove: (() -> Void)?
    var onRename: (() -> Void)?
    var onCreateFolder: (() -> Void)?
    var onTrash: (() -> Void)?
    var onInspect: (() -> Void)?

    var selectedEntries: [FileEntry] {
        table.selectedRowIndexes.compactMap { row in visibleEntries.indices.contains(row) ? visibleEntries[row] : nil }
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
        watchRefreshTask?.cancel()
        watchTask?.cancel()
        watchSession?.stop()
    }

    override func loadView() {
        let root = NSView()
        let header = NSStackView()
        header.orientation = .horizontal
        header.spacing = 6
        locationMenu.addItem(withTitle: "Recent")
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
        tabStrip.orientation = .horizontal
        tabStrip.spacing = 4
        tabStrip.alignment = .centerY
        tabStrip.setAccessibilityIdentifier("pane-\(paneID)-tabs")
        header.addArrangedSubview(locationMenu)
        header.addArrangedSubview(pathField)
        header.addArrangedSubview(filterField)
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
        let name = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        name.title = "Name"
        name.width = 260
        table.addTableColumn(name)
        let size = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("size"))
        size.title = "Size"
        size.width = 90
        table.addTableColumn(size)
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
        table.onCreateFolder = { [weak self] in self?.onCreateFolder?() }
        table.onTrash = { [weak self] in self?.onTrash?() }
        table.onInspect = { [weak self] in self?.onInspect?() }
        table.doubleAction = #selector(openSelected(_:))
        table.target = self
        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        status.alignment = .left
        status.font = .systemFont(ofSize: 11)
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
            locationMenu.widthAnchor.constraint(equalToConstant: 90),
            filterField.widthAnchor.constraint(equalToConstant: 150)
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
        showQuickLook()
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

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let entry = visibleEntries[row]
        let columnID = tableColumn?.identifier ?? NSUserInterfaceItemIdentifier("name")
        let cell = tableView.makeView(withIdentifier: columnID, owner: self) as? NSTableCellView ?? {
            let result = NSTableCellView()
            let text = NSTextField(labelWithString: "")
            text.lineBreakMode = .byTruncatingMiddle
            text.translatesAutoresizingMaskIntoConstraints = false
            result.addSubview(text)
            result.textField = text
            NSLayoutConstraint.activate([
                text.leadingAnchor.constraint(equalTo: result.leadingAnchor, constant: 4),
                text.trailingAnchor.constraint(equalTo: result.trailingAnchor, constant: -4),
                text.centerYAnchor.constraint(equalTo: result.centerYAnchor)
            ])
            result.identifier = columnID
            return result
        }()
        if columnID.rawValue == "name" {
            cell.textField?.stringValue = entry.isDirectory ? "▸  \(entry.name)" : entry.name
            cell.textField?.font = .systemFont(ofSize: 13)
        } else {
            cell.textField?.stringValue = entry.isDirectory ? "—" : ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file)
            cell.textField?.alignment = .right
        }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        onActivate?()
        let selected = table.selectedRowIndexes.count
        status.stringValue = selected == 0 ? "\(visibleEntries.count) items" : "\(selected) selected · \(visibleEntries.count) items"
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
        guard let entry = selectedEntries.first else { return }
        if entry.isDirectory { navigate(.open(entry.url)) }
        else if NSWorkspace.shared.open(entry.url) { setStatus("Opened \(entry.name)") }
        else { setStatus("Could not open \(entry.name)") }
    }

    func goUp() { navigate(.up) }
    func goHome() { navigate(.home) }
    func goBack() { navigate(.back) }
    func goForward() { navigate(.forward) }
    func refresh() { loadDirectory() }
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
        visibleEntries = DirectoryView(entries: sourceEntries, sort: sort, filter: filterField.stringValue, showHiddenFiles: showHiddenFiles).entries
        table.reloadData()
        let countStatus = "\(visibleEntries.count) of \(sourceEntries.count) items"
        status.stringValue = watcherWarning.map { "\(countStatus) · Watching unavailable: \($0)" } ?? countStatus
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
        locationMenu.addItem(withTitle: "Recent")
        for url in navigation.recentLocations.reversed() {
            let item = NSMenuItem(title: url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent, action: #selector(chooseRecent(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url.path
            locationMenu.menu?.addItem(item)
        }
    }

    private func updateTabStrip() {
        guard isViewLoaded else { return }
        let controls = tabStrip.arrangedSubviews
        let fixedControls = Array(controls.suffix(2))
        controls.dropLast(2).forEach { tabStrip.removeArrangedSubview($0); $0.removeFromSuperview() }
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

    private func loadDirectory(using plan: NavigationPlan? = nil, statusMessage: String? = nil) {
        listingTask?.cancel()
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
