import Darwin
import AppKit
import WscommanderCore
import QuickLookUI
import os

@MainActor
final class PaneViewController: NSViewController, @preconcurrency NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSSearchFieldDelegate, @preconcurrency QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    var router: PaneLocationRouter
    private var sourceEntries: [PaneEntry] = []
    private var visibleEntries: [PaneEntry] = []
    private var listingTask: Task<Void, Never>?
    private var recursiveSizeTask: Task<Void, Never>?
    private var recursiveSizes: [PaneEntryID: Int64] = [:]
    private var selectedIDs: Set<PaneEntryID> = []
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
    private var connectionState: PaneConnectionState = .notApplicable
    private var promptRemoteOnListing = false
    var currentCapabilities: PaneCapabilities = []
    private let paneID: String
    private let pathField = NSTextField()
    private let filterField = NSSearchField()
    private let table = CommanderTableView()
    private let status = NSTextField(labelWithString: "")
    private let scrollView = NSScrollView()
    private let locationMenu = NSPopUpButton()
    private let tabStrip = PaneTabStripView()
    private var isActive = false
    private var showOnlySelected = false
    private var cutEntryIDs: Set<PaneEntryID> = []
    private var springLoadWorkItem: DispatchWorkItem?
    private var springLoadRow: Int?
    private var isUpdatingVisibleRows = false
    private var isUpdatingResponsiveColumns = false
    private var usesDateOnlyFormat = false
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
    var onReconnectRemote: ((String) -> Void)?
    var onSortChanged: (() -> Void)?
    var onCopy: (() -> Void)?
    var onMove: (() -> Void)?
    var onRename: (() -> Void)?
    var onCreateFolder: (() -> Void)?
    var onTrash: (() -> Void)?
    var onInspect: (() -> Void)?
    var onPack: (() -> Void)?
    var onUnpack: (() -> Void)?
    var onEdit: (() -> Void)?
    var onCreateTextFile: (() -> Void)?
    var onSelectGroup: (() -> Void)?
    var onUnselectGroup: (() -> Void)?
    var onInvertSelection: (() -> Void)?
    var onClipboardCopy: (() -> Void)?
    var onClipboardCut: (() -> Void)?
    var onClipboardPaste: ((Bool) -> Void)?
    var onDropEntries: (([PaneEntryReference], PaneLocation, Bool) -> Void)?
    var onOpenInNewTab: ((PaneLocation, Bool) -> Void)?
    func setTableNextFocusView(_ view: NSView?) { table.nextKeyView = view }
    var onCreateFilePromise: ((PaneEntryReference, String, Bool) -> NSPasteboardWriting?)?

    var selectedEntries: [PaneEntry] {
        visibleEntries.filter { selectedIDs.contains($0.id) && $0.name != ".." }
    }
    var orderedFileURLs: [URL] {
        visibleEntries.compactMap { entry in
            guard entry.kind == .file, case .local(let url) = entry.reference else { return nil }
            return url
        }
    }

    init(paneID: String, tabLocations: [PaneLocation], activeTabIndex: Int, sort: DirectorySort,
         showHidden: Bool, recents: [PaneLocation], router: PaneLocationRouter) {
        self.paneID = paneID
        self.tabs = PaneTabs(locations: tabLocations, activeIndex: activeTabIndex,
                             home: .local(URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)))
        self.sort = sort
        self.showHiddenFiles = showHidden
        self.router = router
        super.init(nibName: nil, bundle: nil)
        tabs.restoreRecentLocations(recents)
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
        let root = PaneRootView()
        root.onEffectiveAppearanceChanged = { [weak self] in
            self?.table.headerView?.needsDisplay = true
            self?.table.headerView?.displayIfNeeded()
        }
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
        pathField.cell?.lineBreakMode = .byTruncatingHead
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
        tabSpacer.identifier = NSUserInterfaceItemIdentifier("tabSpacer")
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
        for (identifier, title, width) in [("name", "Name", 130.0), ("extension", "Ext", 40.0), ("size", "Size", 60.0), ("date", "Date", 130.0), ("attributes", "Attributes", 68.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
            column.headerCell = AppearanceAwareTableHeaderCell(textCell: title)
            column.width = width
            switch identifier {
            case "name": column.minWidth = 110
            case "extension": column.minWidth = 35
            case "size": column.minWidth = 50
            case "date": column.minWidth = 120
            default: column.minWidth = 60
            }
            table.addTableColumn(column)
        }
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.style = .fullWidth
        table.rowHeight = 20
        table.usesAlternatingRowBackgroundColors = true
        table.intercellSpacing = NSSize(width: 1, height: 0)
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
        table.registerForDraggedTypes([.fileURL, NSPasteboard.PasteboardType("com.wscommander.pane-entry-references")])
        table.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        tabStrip.onDoubleClickEmpty = { [weak self] in self?.createTab() }
        tabStrip.onReorder = { [weak self] from, to in self?.reorderTab(from: from, to: to) }
        table.onClipboardCopy = { [weak self] in self?.onClipboardCopy?() }
        table.onClipboardCut = { [weak self] in self?.onClipboardCut?() }
        table.onClipboardPaste = { [weak self] move in self?.onClipboardPaste?(move) }
        table.onOpenInNewTab = { [weak self] other in self?.openUnderCursorInNewTab(inOtherPane: other) }
        table.onCloseTab = { [weak self] in self?.closeTab() }
        table.onCreateFolder = { [weak self] in self?.onCreateFolder?() }
        table.onTrash = { [weak self] in self?.onTrash?() }
        table.onInspect = { [weak self] in self?.onInspect?() }
        table.onPack = { [weak self] in self?.onPack?() }
        table.onUnpack = { [weak self] in self?.onUnpack?() }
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
        loadDirectory()
    }
    override func viewDidLayout() {
        super.viewDidLayout()
        updateResponsiveColumns()
    }

    private func updateResponsiveColumns() {
        guard isViewLoaded, !isUpdatingResponsiveColumns else { return }
        let width = scrollView.contentView.bounds.width
        guard width > 0 else { return }
        isUpdatingResponsiveColumns = true
        defer { isUpdatingResponsiveColumns = false }
        let dateOnly = (view.window?.frame.width ?? .greatestFiniteMagnitude) <= 760
        if dateOnly != usesDateOnlyFormat {
            modifiedDateFormatter.timeStyle = dateOnly ? .none : .short
            usesDateOnlyFormat = dateOnly
            table.reloadData()
        }
        let visibility: [(String, Bool)] = [
            ("attributes", width < 432),
            ("extension", width < 364),
            ("size", width < 322),
            ("date", width < 262)
        ]
        for (identifier, hidden) in visibility {
            guard let column = table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(identifier)),
                  column.isHidden != hidden else { continue }
            column.isHidden = hidden
        }
    }

    func setActive(_ active: Bool) {
        isActive = active
        (view as? PaneRootView)?.isActivePane = active
        view.setAccessibilityLabel(active ? "Active pane" : "Inactive pane")
    }

    func focusTable() { view.window?.makeFirstResponder(table) }
    var terminalLocation: PaneLocation {
        guard let selected = selectedEntries.first, selected.isDirectory,
              let child = router.childLocation(for: selected, in: navigation.location) else { return navigation.location }
        return child
    }

    func localURLs(for entries: [PaneEntry]) -> [URL] {
        entries.compactMap { if case .local(let url) = $0.reference { return url }; return nil }
    }

    func showQuickLook() {
        let selected = selectedEntries
        guard !selected.isEmpty else { setStatus("Select one or more items to preview."); return }
        let urls = localURLs(for: selected)
        guard urls.count == selected.count else {
            setStatus("Quick Look is available only for local files.")
            return
        }
        previewURLs = urls
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.updateController()
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }
    func toggleQuickLook() {
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible {
            panel.orderOut(nil); focusTable(); return
        }
        if let directory = selectedEntries.first(where: \.isDirectory) { calculateRecursiveSize(of: directory) }
        else { showQuickLook() }
    }

    private func calculateRecursiveSize(of entry: PaneEntry) {
        guard case .local(let url) = entry.reference else {
            setStatus("Recursive size is available only for local directories.")
            return
        }
        recursiveSizeTask?.cancel()
        let request = UUID()
        recursiveSizeRequest = request
        setStatus("Calculating size of \(entry.name)…")
        let worker = Task.detached(priority: .utility) { () -> Int64 in
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
            guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: []) else { return 0 }
            var total: Int64 = 0
            while let item = enumerator.nextObject() as? URL {
                if Task.isCancelled { return -1 }
                guard let values = try? item.resourceValues(forKeys: keys) else { continue }
                if values.isSymbolicLink == true { enumerator.skipDescendants(); continue }
                guard values.isDirectory != true else { continue }
                total += Int64(values.fileSize ?? 0)
            }
            return total
        }
        recursiveSizeTask = Task { [weak self] in
            let size = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
            guard let self, !Task.isCancelled, size >= 0, request == self.recursiveSizeRequest else { return }
            self.recursiveSizes[entry.id] = size
            self.updateVisibleRows()
        }
    }

    func presentSharePicker() {
        let urls = localURLs(for: selectedEntries)
        guard !urls.isEmpty else { setStatus("Sharing is available only for local files."); return }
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
    func tableView(_ tableView: NSTableView, writeRowsWith rowIndexes: IndexSet, to pasteboard: NSPasteboard) -> Bool {
        let entries = rowIndexes.compactMap { visibleEntries.indices.contains($0) ? visibleEntries[$0] : nil }
            .filter { $0.name != ".." }
        guard !entries.isEmpty else { return false }
        do {
            let customType = NSPasteboard.PasteboardType("com.wscommander.pane-entry-references")
            let encoded = try JSONEncoder().encode(entries.map(\.reference))
            let writers: [NSPasteboardWriting] = entries.compactMap { entry -> NSPasteboardWriting? in
                if case .local(let url) = entry.reference { return url as NSURL }
                return onCreateFilePromise?(entry.reference, entry.name, entry.isDirectory)
            }
            guard !writers.isEmpty else { return false }
            pasteboard.clearContents()
            pasteboard.writeObjects(writers)
            pasteboard.setData(encoded, forType: customType)
            pasteboard.setString(entries.map(\.name).joined(separator: "\n"), forType: .string)
            return true
        } catch {
            setStatus("Could not prepare drag: \(error.localizedDescription)")
            return false
        }
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo,
                   proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        switch navigation.location {
        case .archive: break
        default:
            guard currentCapabilities.contains(.write) else { return [] }
        }
        tableView.setDropRow(row, dropOperation: .on)
        if visibleEntries.indices.contains(row), visibleEntries[row].isDirectory {
            if springLoadRow != row {
                springLoadWorkItem?.cancel()
                springLoadRow = row
                let item = DispatchWorkItem { [weak self] in
                    guard let self, self.springLoadRow == row, self.visibleEntries.indices.contains(row),
                          let child = self.router.childLocation(for: self.visibleEntries[row], in: self.navigation.location) else { return }
                    self.navigate(.openLocation(child))
                    self.springLoadRow = nil
                }
                springLoadWorkItem = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: item)
            }
        } else {
            springLoadWorkItem?.cancel()
            springLoadRow = nil
        }
        return info.draggingSourceOperationMask.intersection([.copy, .move])
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo,
                   row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        springLoadWorkItem?.cancel()
        springLoadRow = nil
        let pasteboard = info.draggingPasteboard
        let customType = NSPasteboard.PasteboardType("com.wscommander.pane-entry-references")
        let references: [PaneEntryReference]
        if let data = pasteboard.data(forType: customType),
           let decoded = try? JSONDecoder().decode([PaneEntryReference].self, from: data) {
            references = decoded
        } else if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            references = urls.map(PaneEntryReference.local)
        } else { return false }
        guard !references.isEmpty else { return false }
        var destination = navigation.location
        if visibleEntries.indices.contains(row) {
            let folder = visibleEntries[row]
            if folder.isDirectory {
                destination = router.childLocation(for: folder, in: navigation.location) ?? destination
            }
        }
        onDropEntries?(references, destination, NSEvent.modifierFlags.contains(.shift))
        return true
    }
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
            if entry.name == ".." { cell.imageView?.image = NSImage(systemSymbolName: "arrow.turn.up.left", accessibilityDescription: "Parent folder") }
            else if case .local(let url) = entry.reference { cell.imageView?.image = NSWorkspace.shared.icon(forFile: url.path) }
            else if case .archive = entry.reference { cell.imageView?.image = NSImage(systemSymbolName: "archivebox", accessibilityDescription: "Archive entry") }
            else { cell.imageView?.image = NSImage(systemSymbolName: "network", accessibilityDescription: "Remote entry") }
        case "extension":
            cell.textField?.stringValue = entry.isDirectory ? "" : URL(fileURLWithPath: entry.name).pathExtension
        case "size":
            if let size = recursiveSizes[entry.id] { cell.textField?.stringValue = Self.displayBytes(size) }
            else if entry.isDirectory { cell.textField?.stringValue = "<DIR>" }
            else if let size = entry.size { cell.textField?.stringValue = Self.displayBytes(Int64(clamping: size)) }
            else { cell.textField?.stringValue = "?" }
            cell.textField?.alignment = .right
            cell.textField?.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        case "date":
            cell.textField?.stringValue = entry.modifiedAt.map(modifiedDateFormatter.string(from:)) ?? ""
            cell.textField?.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        default:
            cell.textField?.stringValue = entry.attributes ?? ""
            cell.textField?.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        }
        cell.textField?.textColor = cutEntryIDs.contains(entry.id) ? .secondaryLabelColor : .labelColor
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        onActivate?()
        selectedIDs = Set(table.selectedRowIndexes.compactMap { row in
            visibleEntries.indices.contains(row) && visibleEntries[row].name != ".." ? visibleEntries[row].id : nil
        })
        if showOnlySelected && !isUpdatingVisibleRows { updateVisibleRows() } else { updateStatus() }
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
        navigate(.openLocation(.local(URL(fileURLWithPath: NSString(string: path).expandingTildeInPath, isDirectory: true))))
    }

    @objc private func selectRecent(_ sender: NSPopUpButton) {
        if let location = sender.selectedItem?.representedObject as? PaneLocation { navigate(.openLocation(location)); return }
    }

    @objc private func chooseRecent(_ sender: NSMenuItem) {
        if let location = sender.representedObject as? PaneLocation { navigate(.openLocation(location)); return }
    }

    @objc private func openSelected(_ sender: Any?) {
        guard let entry = selectedEntries.first ?? (table.selectedRow >= 0 && visibleEntries.indices.contains(table.selectedRow) ? visibleEntries[table.selectedRow] : nil) else { return }
        if entry.name == ".." { goUp(); return }
        if entry.isDirectory {
            if let child = router.childLocation(for: entry, in: navigation.location) { navigate(.openLocation(child)) }
            else { setStatus("Cannot open this entry in its current location.") }
            return
        }
        guard case .local(let url) = entry.reference else {
            setStatus("Use F3 to inspect or materialize remote/archive files.")
            return
        }
        if url.pathExtension.lowercased() == "zip" {
            navigate(.openLocation(.archive(archiveURL: url, innerPath: "")))
        } else if NSWorkspace.shared.open(url) {
            setStatus("Opened \(entry.name)")
        } else {
            setStatus("Could not open \(entry.name)")
        }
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
    func goToLocation(_ location: PaneLocation) { navigate(.openLocation(location)) }
    func reveal(_ fileURL: URL) {
        let file = fileURL.standardizedFileURL
        pendingSelectionName = nil
        filterField.stringValue = ""
        let parent = PaneLocation.local(file.deletingLastPathComponent())
        let name = file.lastPathComponent
        guard !name.isEmpty else { return }
        do {
            if let plan = try navigation.prepare(.openLocation(parent)) {
                loadDirectory(using: plan, selecting: name)
            } else {
                loadDirectory(selecting: name)
            }
        } catch {
            setStatus(error.localizedDescription)
        }
    }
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
    var recentLocations: [PaneLocation] {
        tabs.navigations.flatMap(\.recentLocations)
    }

    func createTab() {
        onActivate?()
        _ = tabs.createTab(at: navigation.location)
        displayActiveTab()
    }
    func createTab(at location: PaneLocation) {
        onActivate?()
        _ = tabs.createTab(at: location)
        displayActiveTab()
    }

    func closeTab() {
        onActivate?()
        guard tabs.closeActiveTab() else { return }
        displayActiveTab()
    }
    func closeTab(at index: Int) {
        guard tabs.navigations.indices.contains(index), tabs.navigations.count > 1 else { return }
        _ = tabs.switchToTab(at: index)
        closeTab()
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
    func reorderTab(from source: Int, to destination: Int) {
        guard tabs.moveTab(from: source, to: destination) else { return }
        updateTabStrip()
        onNavigationChanged?()
    }

    func openUnderCursorInNewTab(inOtherPane: Bool) {
        let location: PaneLocation
        if visibleEntries.indices.contains(table.selectedRow),
           let child = router.childLocation(for: visibleEntries[table.selectedRow], in: navigation.location) {
            location = child
        } else {
            location = navigation.location
        }
        onOpenInNewTab?(location, inOtherPane)
    }

    func setShowOnlySelected(_ enabled: Bool) {
        showOnlySelected = enabled
        updateVisibleRows()
    }

    func setCutEntries(_ references: [PaneEntryReference]) {
        cutEntryIDs = Set(sourceEntries.filter { entry in references.contains(entry.reference) }.map(\.id))
        table.reloadData()
    }

    func clearCutEntries() {
        cutEntryIDs.removeAll()
        table.reloadData()
    }
    func markEntries(named names: Set<String>) {
        let ids = Set(sourceEntries.filter { names.contains($0.name) && $0.name != ".." }.map(\.id))
        selectedIDs.formUnion(ids)
        updateVisibleRows()
    }


    private func displayActiveTab() {
        listingTask?.cancel()
        stopWatching()
        generation = UUID()
        promptRemoteOnListing = true
        selectedIDs = []
        connectionState = .disconnected
        currentCapabilities = []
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
        guard !isUpdatingVisibleRows else { return }
        isUpdatingVisibleRows = true
        defer { isUpdatingVisibleRows = false }
        let query = filterField.stringValue
        let filtered = sourceEntries.filter { entry in
            (showHiddenFiles || !entry.name.hasPrefix(".")) &&
            (!showOnlySelected || selectedIDs.contains(entry.id)) &&
            (query.isEmpty || entry.name.range(of: query, options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX")) != nil)
        }
        let locale = Locale.current
        let ordered = filtered.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            let comparison: ComparisonResult
            switch sort.column {
            case .name:
                comparison = lhs.name.compare(rhs.name, options: [.caseInsensitive, .numeric], locale: locale)
            case .extension:
                comparison = URL(fileURLWithPath: lhs.name).pathExtension.compare(URL(fileURLWithPath: rhs.name).pathExtension, options: [.caseInsensitive, .numeric], locale: locale)
            case .size:
                let left = lhs.size ?? 0, right = rhs.size ?? 0
                comparison = left == right ? .orderedSame : (left < right ? .orderedAscending : .orderedDescending)
            case .date:
                let left = lhs.modifiedAt ?? .distantPast, right = rhs.modifiedAt ?? .distantPast
                comparison = left == right ? .orderedSame : (left < right ? .orderedAscending : .orderedDescending)
            case .attributes:
                comparison = (lhs.attributes ?? "").compare(rhs.attributes ?? "", options: [.caseInsensitive], locale: locale)
            }
            if comparison == .orderedSame { return lhs.name < rhs.name }
            return sort.ascending ? comparison == .orderedAscending : comparison == .orderedDescending
        }
        visibleEntries = ordered
        if let parent = parentEntry() { visibleEntries.insert(parent, at: 0) }
        let visibleSelection = IndexSet(visibleEntries.indices.filter { selectedIDs.contains(visibleEntries[$0].id) })
        table.reloadData()
        table.selectRowIndexes(visibleSelection, byExtendingSelection: false)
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

    private func parentEntry() -> PaneEntry? {
        guard let parent = router.parent(of: navigation.location) else { return nil }
        switch parent {
        case .local(let url):
            return PaneEntry(id: .local(url.standardizedFileURL.path), reference: .local(url), name: "..", kind: .directory, size: 0, modifiedAt: nil)
        case .archive(let url, let path):
            return PaneEntry(id: .archive(url.standardizedFileURL.path, path), reference: .archive(archiveURL: url, path: path), name: "..", kind: .directory, size: 0, modifiedAt: nil)
        case .remote(let profileID, let path):
            return PaneEntry(id: .remote(profileID, path), reference: .remote(profileID: profileID, path: path), name: "..", kind: .directory, size: 0, modifiedAt: nil)
        }
    }

    private func updateStatus() {
        let files = visibleEntries.filter { $0.name != ".." }
        let selected = selectedEntries
        let fileCount = files.filter { !$0.isDirectory }.count
        let folderCount = files.count - fileCount
        let selectedFileCount = selected.filter { !$0.isDirectory }.count
        let selectedFolderCount = selected.count - selectedFileCount
        let sizeOf: (PaneEntry) -> Int64 = { entry in
            if entry.isDirectory { return self.recursiveSizes[entry.id] ?? 0 }
            return Int64(clamping: entry.size ?? 0)
        }
        let selectedSize = selected.reduce(Int64(0)) { $0 + sizeOf($1) }
        let totalSize = files.reduce(Int64(0)) { $0 + sizeOf($1) }
        var capacityText = ""
        if case .local(let url) = navigation.location {
            let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey])
            let free = values?.volumeAvailableCapacity.map { Self.displayBytes(Int64($0)) } ?? "?"
            let total = values?.volumeTotalCapacity.map { Self.displayBytes(Int64($0)) } ?? "?"
            capacityText = " · \(free) free of \(total)"
        }
        var suffix = ""
        if case .archive = navigation.location { suffix = " · read-only archive" }
        if case .remote = navigation.location { suffix = " · \(connectionState.message)" }
        let message = "\(Self.displayBytes(selectedSize)) / \(Self.displayBytes(totalSize)) in \(selectedFileCount) / \(fileCount) files, \(selectedFolderCount) / \(folderCount) folders\(capacityText)\(suffix)"
        let filterText = showOnlySelected ? " · Showing selected only" : ""
        status.stringValue = watcherWarning.map { "\(message)\(filterText) · Watching unavailable: \($0)" } ?? "\(message)\(filterText)"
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
        selectedIDs = Set(indexes.compactMap { row in
            guard visibleEntries.indices.contains(row), visibleEntries[row].name != ".." else { return nil }
            return visibleEntries[row].id
        })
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
        let display = router.displayString(for: navigation.location)
        pathField.stringValue = display
        locationMenu.removeAllItems()
        let currentTitle: String
        let currentImage: NSImage?
        if case .local(let url) = navigation.location {
            let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeNameKey, .volumeAvailableCapacityKey], options: [.skipHiddenVolumes]) ?? []
            let volume = mounted.first { url.path == $0.path || url.path.hasPrefix($0.path.hasSuffix("/") ? $0.path : $0.path + "/") } ?? url
            let values = try? volume.resourceValues(forKeys: [.volumeNameKey])
            currentTitle = values?.volumeName ?? volume.lastPathComponent
            currentImage = NSWorkspace.shared.icon(forFile: volume.path)
        } else {
            currentTitle = display
            let imageName: String
            if case .archive = navigation.location { imageName = "archivebox" } else { imageName = "network" }
            currentImage = NSImage(systemSymbolName: imageName, accessibilityDescription: nil)
        }
        let current = NSMenuItem(title: currentTitle.isEmpty ? display : currentTitle, action: #selector(chooseRecent(_:)), keyEquivalent: "")
        current.target = self
        current.representedObject = navigation.location
        current.image = currentImage
        locationMenu.menu?.addItem(current)
        locationMenu.menu?.addItem(.separator())
        let recentHeader = NSMenuItem(title: "Recent", action: nil, keyEquivalent: "")
        recentHeader.isEnabled = false
        locationMenu.menu?.addItem(recentHeader)
        for location in navigation.recentLocations.reversed() {
            let title = router.displayString(for: location)
            let item = NSMenuItem(title: title, action: #selector(chooseRecent(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = location
            locationMenu.menu?.addItem(item)
        }
        if case .local = navigation.location {
            locationMenu.menu?.addItem(.separator())
            addLocationMenuItem(title: "Home", location: .local(FileManager.default.homeDirectoryForCurrentUser))
            let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeNameKey, .volumeAvailableCapacityKey], options: [.skipHiddenVolumes]) ?? []
            for volume in volumes {
                let capacity = try? volume.resourceValues(forKeys: [.volumeNameKey, .volumeAvailableCapacityKey])
                let available = capacity?.volumeAvailableCapacity.map { Self.displayBytes(Int64($0)) } ?? "?"
                let name = capacity?.volumeName ?? volume.lastPathComponent
                addLocationMenuItem(title: "\(name) · \(available) free", location: .local(volume))
            }
        }
    }
    private func addLocationMenuItem(title: String, location: PaneLocation) {
        let item = NSMenuItem(title: title, action: #selector(chooseRecent(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = location
        locationMenu.menu?.addItem(item)
    }

    private func updateTabStrip() {
        guard isViewLoaded else { return }
        let controls = tabStrip.arrangedSubviews
        let fixedControls = Array(controls.suffix(3))
        controls.dropLast(3).forEach { tabStrip.removeArrangedSubview($0); $0.removeFromSuperview() }
        for (index, navigation) in tabs.navigations.enumerated() {
            let path = router.displayString(for: navigation.location)
            let title = navigation.location.displayTitle
            let button = PaneTabButton(title: title, target: self, action: #selector(selectTab(_:)))
            button.tag = index
            button.bezelStyle = .texturedRounded
            button.setButtonType(.pushOnPushOff)
            button.state = index == tabs.activeIndex ? .on : .off
            button.onClose = { [weak self] in self?.closeTab(at: index) }
            button.onReorder = { [weak self] source, point in self?.tabStrip.moveTab(from: source, toward: point) }
            button.setAccessibilityIdentifier("pane-\(paneID)-tab-\(index)")
            button.setAccessibilityLabel("Tab \(index + 1): \(path)")
            button.setAccessibilityValue(index == tabs.activeIndex ? "Active" : "Inactive")
            button.toolTip = path
            tabStrip.insertArrangedSubview(button, at: index)
        }
        if let close = fixedControls.last as? NSButton { close.isEnabled = tabs.navigations.count > 1 }
    }
    private func startWatching(_ location: PaneLocation) {
        stopWatching()
        watcherWarning = nil
        guard case .local(let url) = location else { return }
        let token = watchState.startWatching(at: url)
        watchToken = token
        do {
            let session = try directoryWatcher.watch(url)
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
        status.stringValue = statusMessage ?? (plan == nil ? "Loading…" : "Loading \(router.displayString(for: destination))…")
        listingTask = Task { [weak self] in
            guard let self else { return }
            let interval = signposter.beginInterval("Directory Listing")
            defer { signposter.endInterval("Directory Listing", interval) }
            if case .remote(let profileID, _) = destination {
                connectionState = await router.remote.connectionState(profileID: profileID)
                guard connectionState == .connected else {
                    guard !Task.isCancelled, generation == request else { return }
                    sourceEntries = []
                    currentCapabilities = []
                    updateVisibleRows()
                    setStatus(connectionState.message)
                    let shouldPrompt = promptRemoteOnListing
                    promptRemoteOnListing = false
                    if shouldPrompt { onReconnectRemote?(profileID) }
                    return
                }
                promptRemoteOnListing = false
            }
            do {
                let listing = try await router.list(destination)
                guard !Task.isCancelled, generation == request else { return }
                if let plan {
                    do {
                        var navigation = self.navigation
                        try navigation.commit(plan)
                        self.navigation = navigation
                    } catch {
                        setStatus("\(router.displayString(for: destination)): \(error.localizedDescription)")
                        startWatching(navigation.location)
                        return
                    }
                    updatePathDisplay()
                    updateTabStrip()
                    onNavigationChanged?()
                }
                connectionState = listing.connectionState
                currentCapabilities = listing.capabilities
                sourceEntries = listing.entries
                if currentCapabilities.contains(.watch), watchToken == nil { startWatching(navigation.location) }
                else if !currentCapabilities.contains(.watch) { stopWatching() }
                if let selectionName, pendingSelectionName == selectionName { pendingSelectionName = nil }
                updateVisibleRows()
                if let selectionName { _ = selectEntries(named: [selectionName]) }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, generation == request else { return }
                if case .remote = destination { connectionState = .failed(error.localizedDescription) }
                pathField.stringValue = router.displayString(for: navigation.location)
                setStatus("\(router.displayString(for: destination)): \(error.localizedDescription)")
                if watchToken == nil { startWatching(navigation.location) }
            }
        }
}
}

extension PaneEntry {
    var isDirectory: Bool { kind == .directory }
}

private extension PaneLocation {
    var displayTitle: String {
        switch self {
        case .local(let url): return url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
        case .archive(let url, let path):
            let component = (path as NSString).lastPathComponent
            return component.isEmpty ? "\(url.lastPathComponent)!/" : "\(url.lastPathComponent)!/\(component)"
        case .remote(let profileID, let path):
            return (path as NSString).lastPathComponent.isEmpty ? profileID : (path as NSString).lastPathComponent
        }
    }
}

private extension PaneConnectionState {
    var message: String {
        switch self {
        case .notApplicable: return ""
        case .disconnected: return "Remote location disconnected — reconnect to browse."
        case .connecting: return "Connecting to remote location…"
        case .connected: return "Connected."
        case .failed(let error): return "Remote connection failed: \(error)"
        }
    }
}

@MainActor
private final class PaneTabStripView: NSStackView {
    var onDoubleClickEmpty: (() -> Void)?
    var onReorder: ((Int, Int) -> Void)?

    override func mouseDown(with event: NSEvent) {
        guard event.clickCount > 1 else { super.mouseDown(with: event); return }
        let point = convert(event.locationInWindow, from: nil)
        let hit = hitTest(point)
        if hit === self || hit?.identifier?.rawValue == "tabSpacer" {
            onDoubleClickEmpty?()
            return
        }
        super.mouseDown(with: event)
    }

    func moveTab(from source: Int, toward pointInWindow: NSPoint) {
        let point = convert(pointInWindow, from: nil)
        let target = arrangedSubviews.compactMap { $0 as? PaneTabButton }.first { button in
            button.frame.contains(point)
        }
        guard let target else { return }
        onReorder?(source, target.tag)
    }
}

@MainActor
private final class PaneTabButton: NSButton {
    var onClose: (() -> Void)?
    var onReorder: ((Int, NSPoint) -> Void)?

    override func mouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 || event.modifierFlags.contains(.option) {
            onClose?()
            return
        }
        var dragged = false
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture,
                                          inMode: .eventTracking, dequeue: true) {
            if next.type == .leftMouseDragged {
                dragged = true
            } else {
                if dragged { onReorder?(tag, next.locationInWindow) }
                else { performClick(nil) }
                return
            }
        }
    }
}

@MainActor
private final class PaneRootView: AppearanceAwareBackgroundView {
    var onEffectiveAppearanceChanged: (() -> Void)?
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        onEffectiveAppearanceChanged?()
    }
    var isActivePane = false {
        didSet { needsDisplay = true }
    }

    override func updateLayer() {
        super.updateLayer()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.cornerRadius = 3
            layer?.borderWidth = isActivePane ? 2 : 1
            layer?.borderColor = (isActivePane ? NSColor.controlAccentColor : NSColor.separatorColor).cgColor
        }
    }
}

@MainActor
private final class AppearanceAwareTableHeaderCell: NSTableHeaderCell {
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        let appearance = NSApplication.shared.appearance ?? controlView.effectiveAppearance
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        textColor = isDark ? .white : .black
        super.draw(withFrame: cellFrame, in: controlView)
    }
}
