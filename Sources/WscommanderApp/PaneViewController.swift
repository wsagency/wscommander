import Darwin
import AppKit
import WscommanderCore
import QuickLookUI
import QuickLookThumbnailing
import ImageIO
import AVFoundation
import CoreServices
import UniformTypeIdentifiers
import os

@MainActor
final class PaneViewController: NSViewController, @preconcurrency NSTableViewDataSource, NSTableViewDelegate, NSCollectionViewDataSource, NSCollectionViewDelegate, NSTextFieldDelegate, NSSearchFieldDelegate, NSMenuDelegate, @preconcurrency QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    var router: PaneLocationRouter
    var applicationLauncher: any ExternalApplicationLaunching
    private var sourceEntries: [PaneEntry] = []
    private var visibleEntries: [PaneEntry] = []
    private var visibleStatistics = PaneEntryStatistics()
    private var selectedStatistics = PaneEntryStatistics()
    private var trackedSelectedRows = IndexSet()
    private var visibleRowsRequestID = UUID()
    private var visibleRowsTask: Task<PreparedVisibleRows, Never>?
    private var volumeCapacityText = ""
    private var volumeCapacityURL: URL?
    private var volumeCapacityUpdatedAt: Date?
    private var volumeCapacityRequestID = UUID()
    private var volumeCapacityRefreshWork: DispatchWorkItem?
    private var listingModel: PaneListingModel!
    private var listingRequest: PaneListingRequest?
    private var isListing = false
    private var pendingListingPublication = false
    private var listingObservers: [UUID: (PaneListingSnapshot) -> Void] = [:]
    private var listingTask: Task<Void, Never>?
    private var recursiveSizeTask: Task<Void, Never>?
    private var recursiveSizes: [PaneEntryID: Int64] = [:]
    private var metadataTasks: [PaneEntryID: Task<Void, Never>] = [:]
    private var selectionModel = PaneSelectionModel()
    private var selectedIDs: Set<PaneEntryID> {
        get { selectionModel.selectedIDs }
        set { selectionModel.replaceSelection(with: newValue) }
    }
    private var metadataCache = PaneMetadataCache<[PaneColumn: String]>(maximumEntries: 512)
    private var metadataKeyByEntry: [PaneEntryID: LocalMetadataCacheKey] = [:]
    private var metadataKeyByEntryOrder: [PaneEntryID] = []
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
    private let collectionView = CommanderPaneCollectionView()
    private let collectionLayout = NSCollectionViewFlowLayout()
    private let collectionScrollView = NSScrollView()
    private let contentHost = NSView()
    private let thumbnailControls = NSStackView()
    private let thumbnailSizeSlider = NSSlider(value: 96, minValue: 64, maxValue: 192, target: nil, action: nil)
    private let thumbnailSizeLabel = NSTextField(labelWithString: "96 px")
    private var thumbnailCache = ThumbnailLRUCache(maximumEntries: 256)
    private var thumbnailRequests: [PaneEntryID: ThumbnailRequest] = [:]
    private var branchState: BranchViewState?
    private var branchTask: Task<BranchViewCompletion, Error>?
    private var branchPaths: [PaneEntryID: String] = [:]
    private var branchPendingEntries: [PaneEntry] = []
    private var branchPendingPaths: [PaneEntryID: String] = [:]
    private let branchCancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private var branchLastFlush = Date.distantPast
    private var isUpdatingCollectionSelection = false
    private let status = NSTextField(labelWithString: "")
    private let scrollView = NSScrollView()
    private let locationMenu = NSPopUpButton()
    private var mountedNetworkVolumes: [NetworkVolumeInfo] = []
    private var mountedNetworkVolumesTask: Task<Void, Never>?
    private var needsMountedNetworkVolumesRefresh = false
    private let tabStrip = PaneTabStripView()
    private var isActive = false
    private var showOnlySelected = false
    private var cutEntryIDs: Set<PaneEntryID> = []
    private var springLoadWorkItem: DispatchWorkItem?
    private var springLoadRow: Int?
    private var isUpdatingVisibleRows = false
    private var isUpdatingResponsiveColumns = false
    private var usesDateOnlyFormat = false
    private var panelSettings = PanelSettings()
    private var quickSearchMode = QuickSearchMode.typeToFilter
    private var regularRowFont = NSFont.systemFont(ofSize: 12)
    private var monospacedRowFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private var monospacedDigitRowFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    private let modifiedDateFormatter = DateFormatter()
    private static let fileByteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter
    }()
    private func displayBytes(_ value: Int64) -> String {
        let bytes = max(value, 0)
        switch panelSettings.sizeFormat {
        case .bytes: return "\(bytes) B"
        case .kilobytes: return String(format: "%.1f KB", Double(bytes) / 1_000)
        case .megabytes: return String(format: "%.1f MB", Double(bytes) / 1_000_000)
        case .dynamic:
            guard bytes >= 1_024 else { return "\(bytes) B" }
            return Self.fileByteFormatter.string(fromByteCount: bytes)
        }
    }
    private let signposter = OSSignposter(subsystem: "com.wscommander.app", category: "Directory Listing")
    private var previewURLs: [URL] = []

    var tabs: PaneTabs
    var navigation: PaneNavigation {
        get { tabs.activeNavigation }
        set {
            tabs.activeNavigation = newValue
            listingModel?.setNavigation(newValue)
        }
    }
    var listingSnapshot: PaneListingSnapshot { listingModel.snapshot }
    var isListingInProgress: Bool { isListing }
    var currentConnectionState: PaneConnectionState { connectionState }
    var currentStatusText: String { status.stringValue }
    @discardableResult
    func observeListing(_ observer: @escaping (PaneListingSnapshot) -> Void) -> UUID {
        let id = UUID()
        listingObservers[id] = observer
        observer(listingModel.snapshot)
        return id
    }
    func removeListingObserver(_ id: UUID) { listingObservers.removeValue(forKey: id) }
    var sort: DirectorySort {
        didSet { if isViewLoaded { updateVisibleRows(); onSortChanged?() } }
    }
    var viewMode: PaneViewMode { tabs.activeViewMode }
    var isBranchViewActive: Bool { branchState != nil }
    var isSelectedBranchViewActive: Bool { branchState?.selectedOnly == true }
    var isShowingOnlySelected: Bool { showOnlySelected }
    var canCancelBranchListing: Bool { branchState?.isLoading == true }
    var canShowBranchView: Bool { if case .local = navigation.location { true } else { false } }
    var canShowSelectedBranchView: Bool {
        canShowBranchView && selectedEntries.contains { $0.isDirectory && $0.name != ".." }
    }
    var cursorEntry: PaneEntry? {
        let index = currentCursorIndex
        return visibleEntries.indices.contains(index) ? visibleEntries[index] : nil
    }
    var showHiddenFiles: Bool
    var onActivate: (() -> Void)?
    var onRouteCommand: ((NSEvent) -> Bool)?
    var onNavigationChanged: (() -> Void)?
    var onColumnsChanged: (([PaneColumn]) -> Void)?
    private var columnMenu: NSMenu?
    var onDropEntries: (([PaneEntryReference], PaneLocation, Bool) -> Void)?
    var onOpenInNewTab: ((PaneLocation, Bool) -> Void)?
    var onViewModeChanged: (() -> Void)?
    var onCursorChanged: (() -> Void)?
    var onSortChanged: (() -> Void)?
    var onReconnectRemote: ((String) -> Void)?
    func setTableNextFocusView(_ view: NSView?) {
        table.nextKeyView = view
        collectionView.nextKeyView = view
    }
    var focusView: NSView { usesCollectionPresentation ? collectionView : table }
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
         showHidden: Bool, recents: [PaneLocation], tabViewModes: [PaneViewMode]? = nil, router: PaneLocationRouter,
         applicationLauncher: (any ExternalApplicationLaunching)? = nil) {
        self.paneID = paneID
        self.tabs = PaneTabs(locations: tabLocations, activeIndex: activeTabIndex,
                             home: .local(URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)),
                             viewModes: tabViewModes)
        self.sort = sort
        self.showHiddenFiles = showHidden
        self.router = router
        self.applicationLauncher = applicationLauncher ?? WorkspaceApplicationLauncher()
        super.init(nibName: nil, bundle: nil)
        tabs.restoreRecentLocations(recents)
        listingModel = PaneListingModel(navigation: tabs.activeNavigation)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func applySettings(panels: PanelSettings, quickSearchMode: QuickSearchMode) {
        let previousColumns = panelSettings.columns(forPaneID: paneID)
        self.panelSettings = panels
        self.quickSearchMode = quickSearchMode
        let size = CGFloat(panels.fontSize)
        regularRowFont = panels.fontName == "system"
            ? .systemFont(ofSize: size)
            : (NSFont(name: panels.fontName, size: size) ?? .systemFont(ofSize: size))
        monospacedRowFont = .monospacedSystemFont(ofSize: size, weight: .regular)
        monospacedDigitRowFont = .monospacedDigitSystemFont(ofSize: size, weight: .regular)
        updateDateFormatter(dateOnly: usesDateOnlyFormat)
        guard isViewLoaded else { return }
        if previousColumns != panels.columns(forPaneID: paneID) { configureTableColumns() }
        table.rowHeight = rowHeight(for: panels.rowDensity)
        updatePresentation()
        updateVisibleRows()
        table.reloadData()
    }
    private func rowHeight(for density: RowDensity) -> CGFloat {
        switch density {
        case .compact: 18
        case .regular: 20
        case .comfortable: 24
        }
    }
    private func configureTableColumns() {
        guard isViewLoaded else { return }
        for column in table.tableColumns { table.removeTableColumn(column) }
        let selected = Set(panelSettings.columns(forPaneID: paneID))
        let supported = PaneColumn.available(in: navigation.location)
        let orderedColumns = panelSettings.columns(forPaneID: paneID) + PaneColumn.allCases.filter { !selected.contains($0) }
        for paneColumn in orderedColumns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(paneColumn.rawValue))
            column.headerCell = AppearanceAwareTableHeaderCell(textCell: paneColumn.title)
            column.width = switch paneColumn {
            case .name: 180
            case .modified, .created, .accessed, .dateAdded: 130
            case .attributes, .permissions, .finderTags, .dimensions, .duration: 95
            default: 70
            }
            column.minWidth = paneColumn == .name ? 110 : 45
            column.headerToolTip = supported.contains(paneColumn)
                ? nil
                : "\(paneColumn.title) is unavailable in this location."
            column.isHidden = !selected.contains(paneColumn) || !supported.contains(paneColumn)
            table.addTableColumn(column)
        }
        let pathColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("path"))
        pathColumn.title = "Path"
        pathColumn.width = 180
        pathColumn.minWidth = 100
        pathColumn.isHidden = branchState == nil
        table.addTableColumn(pathColumn)
        if isViewLoaded { table.headerView?.menu = buildColumnMenu() }
    }

    private func buildColumnMenu() -> NSMenu {
        let menu = NSMenu(title: "Columns")
        let available = PaneColumn.available(in: navigation.location)
        for paneColumn in PaneColumn.allCases {
            let item = NSMenuItem(title: paneColumn.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = paneColumn.rawValue
            item.state = panelSettings.columns(forPaneID: paneID).contains(paneColumn) ? .on : .off
            item.isEnabled = available.contains(paneColumn)
            if !available.contains(paneColumn) { item.toolTip = "\(paneColumn.title) is unavailable in this location." }
            menu.addItem(item)
        }
        return menu
    }

    @objc private func toggleColumn(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let paneColumn = PaneColumn(rawValue: raw) else { return }
        var columns = panelSettings.columns(forPaneID: paneID)
        if paneColumn == .name { return }
        if columns.contains(paneColumn) { columns.removeAll { $0 == paneColumn } }
        else { columns.append(paneColumn) }
        columns = PanelSettings.normalized(columns)
        onColumnsChanged?(columns)
        var updated = panelSettings
        if paneID == "left" { updated.leftColumns = columns } else { updated.rightColumns = columns }
        panelSettings = updated
        configureTableColumns()
        table.reloadData()
    }

    @objc private func tableColumnsDidMove(_ notification: Notification) {
        let ordered = table.tableColumns.compactMap { column -> PaneColumn? in
            guard column.identifier.rawValue != "path", !column.isHidden else { return nil }
            return PaneColumn(rawValue: column.identifier.rawValue)
        }
        let oldColumns = panelSettings.columns(forPaneID: paneID)
        let hidden = oldColumns.filter { !ordered.contains($0) }
        let columns = PanelSettings.normalized(ordered + hidden)
        guard columns != oldColumns else { return }
        if paneID == "left" { panelSettings.leftColumns = columns } else { panelSettings.rightColumns = columns }
        onColumnsChanged?(columns)
    }

    private func updateDateFormatter(dateOnly: Bool) {
        if panelSettings.dateFormat == .iso8601 {
            modifiedDateFormatter.locale = Locale(identifier: "en_US_POSIX")
            modifiedDateFormatter.timeZone = TimeZone(secondsFromGMT: 0)
            modifiedDateFormatter.dateFormat = dateOnly ? "yyyy-MM-dd" : "yyyy-MM-dd'T'HH:mm:ssXXXXX"
        } else {
            modifiedDateFormatter.locale = .current
            modifiedDateFormatter.timeZone = .current
            modifiedDateFormatter.dateFormat = nil
            modifiedDateFormatter.dateStyle = .short
            modifiedDateFormatter.timeStyle = dateOnly ? .none : .short
        }
    }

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
        locationMenu.menu?.delegate = self
        pathField.setAccessibilityIdentifier("pane-\(paneID)-path")
        pathField.placeholderString = "Path"
        pathField.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        pathField.cell?.lineBreakMode = .byTruncatingHead
        pathField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        pathField.setContentCompressionResistancePriority(.fittingSizeCompression, for: .horizontal)
        pathField.delegate = self
        pathField.target = self
        pathField.action = #selector(commitPath(_:))
        filterField.placeholderString = "Filter"
        filterField.sendsSearchStringImmediately = true
        filterField.delegate = self
        filterField.target = self
        filterField.action = #selector(filterChanged(_:))
        branchCancelButton.bezelStyle = .rounded
        branchCancelButton.setAccessibilityIdentifier("pane-\(paneID)-branch-cancel")
        branchCancelButton.setAccessibilityLabel("Cancel branch listing")
        branchCancelButton.target = self
        branchCancelButton.action = #selector(cancelBranchFromButton(_:))
        branchCancelButton.isHidden = true
        header.addArrangedSubview(locationMenu)
        header.addArrangedSubview(pathField)
        header.addArrangedSubview(filterField)
        header.addArrangedSubview(branchCancelButton)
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
        configureTableColumns()
        table.headerView?.menu = buildColumnMenu()
        NotificationCenter.default.addObserver(self, selector: #selector(tableColumnsDidMove(_:)),
                                               name: NSTableView.columnDidMoveNotification, object: table)
        table.allowsColumnReordering = true
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.style = .fullWidth
        table.rowHeight = rowHeight(for: panelSettings.rowDensity)
        table.usesAlternatingRowBackgroundColors = true
        table.intercellSpacing = NSSize(width: 1, height: 0)
        table.selectionHighlightStyle = .regular
        table.setAccessibilityIdentifier("\(paneID)-pane-table")
        table.dataSource = self
        table.delegate = self
        collectionView.setAccessibilityIdentifier("pane-\(paneID)-collection-view")
        collectionView.collectionViewLayout = collectionLayout
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = true
        collectionView.register(PaneCollectionViewItem.self, forItemWithIdentifier: PaneCollectionViewItem.reuseIdentifier)
        collectionView.onActivate = { [weak self] in self?.onActivate?() }
        collectionView.onForwardKey = { [weak self] event in self?.table.keyDown(with: event) }
        status.setAccessibilityIdentifier("pane-\(paneID)-status")
        table.allowsMultipleSelection = true
        table.onActivate = { [weak self] in self?.onActivate?() }
        table.onRouteCommand = { [weak self] event in self?.onRouteCommand?(event) ?? false }
        table.onQuickSearch = { [weak self] event in self?.handleQuickSearch(event) ?? false }
        table.registerForDraggedTypes([.fileURL, NSPasteboard.PasteboardType("com.wscommander.pane-entry-references")])
        table.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        tabStrip.onDoubleClickEmpty = { [weak self] in self?.createTab() }
        tabStrip.onReorder = { [weak self] from, to in self?.reorderTab(from: from, to: to) }
        table.doubleAction = #selector(openSelected(_:))
        table.target = self
        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(visibleTableRowsDidChange(_:)),
                                               name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        collectionScrollView.documentView = collectionView
        collectionScrollView.hasVerticalScroller = true
        collectionScrollView.hasHorizontalScroller = true
        collectionLayout.scrollDirection = .vertical
        collectionLayout.minimumLineSpacing = 8
        collectionLayout.minimumInteritemSpacing = 8
        collectionLayout.itemSize = NSSize(width: 180, height: 20)
        thumbnailControls.orientation = .horizontal
        thumbnailControls.alignment = .centerY
        thumbnailControls.spacing = 8
        thumbnailControls.setAccessibilityIdentifier("pane-\(paneID)-thumbnail-controls")
        thumbnailSizeSlider.controlSize = .small
        thumbnailSizeSlider.isContinuous = true
        thumbnailSizeSlider.target = self
        thumbnailSizeSlider.action = #selector(thumbnailSizeChanged(_:))
        thumbnailSizeSlider.setAccessibilityIdentifier("pane-\(paneID)-thumbnail-size")
        thumbnailControls.addArrangedSubview(NSTextField(labelWithString: "Thumbnail size"))
        thumbnailControls.addArrangedSubview(thumbnailSizeSlider)
        thumbnailControls.addArrangedSubview(thumbnailSizeLabel)
        thumbnailControls.isHidden = true
        contentHost.translatesAutoresizingMaskIntoConstraints = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        collectionScrollView.translatesAutoresizingMaskIntoConstraints = false
        contentHost.addSubview(scrollView)
        contentHost.addSubview(collectionScrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: contentHost.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),
            collectionScrollView.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
            collectionScrollView.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
            collectionScrollView.topAnchor.constraint(equalTo: contentHost.topAnchor),
            collectionScrollView.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor)
        ])
        status.alignment = .left
        status.font = .systemFont(ofSize: 10)
        status.lineBreakMode = .byTruncatingTail
        status.textColor = .secondaryLabelColor
        status.setContentHuggingPriority(.defaultLow, for: .horizontal)
        status.setContentCompressionResistancePriority(.fittingSizeCompression, for: .horizontal)

        let stack = NSStackView(views: [tabStrip, header, thumbnailControls, contentHost, status])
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
            thumbnailControls.heightAnchor.constraint(equalToConstant: 26),
            locationMenu.widthAnchor.constraint(equalToConstant: 160),
            filterField.widthAnchor.constraint(equalToConstant: 120),
            pathField.widthAnchor.constraint(lessThanOrEqualToConstant: 120)
        ])
        view = root
        updatePresentation()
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

    private var usesCollectionPresentation: Bool { branchState == nil && tabs.activeViewMode != .full }
    private var currentSelectedIndexes: IndexSet {
        if usesCollectionPresentation {
            return IndexSet(collectionView.selectionIndexPaths.compactMap { $0.section == 0 ? $0.item : nil })
        }
        return table.selectedRowIndexes
    }
    private var currentCursorIndex: Int {
        if usesCollectionPresentation { return collectionView.selectionIndexPaths.map(\.item).min() ?? -1 }
        return table.selectedRow
    }
    private func recomputeSelectedStatistics(for indexes: IndexSet) {
        trackedSelectedRows = indexes
        let selectedRegularCount = indexes.count - (visibleEntries.first?.name == ".." && indexes.contains(0) ? 1 : 0)
        if selectedRegularCount == visibleStatistics.entryCount {
            selectedStatistics = visibleStatistics
            return
        }
        selectedStatistics = PaneEntryStatistics()
        for row in indexes where visibleEntries.indices.contains(row) {
            let entry = visibleEntries[row]
            if entry.name != ".." { selectedStatistics.add(entry, recursiveSize: recursiveSizes[entry.id] ?? 0) }
        }
    }
    private func updateSelectedStatistics(for indexes: IndexSet) {
        let selectedRegularCount = indexes.count - (visibleEntries.first?.name == ".." && indexes.contains(0) ? 1 : 0)
        if selectedRegularCount == visibleStatistics.entryCount {
            selectedIDs = Set(visibleEntries.lazy.filter { $0.name != ".." }.map(\.id))
            selectedStatistics = visibleStatistics
            trackedSelectedRows = indexes
            return
        }
        let removed = trackedSelectedRows.subtracting(indexes)
        let added = indexes.subtracting(trackedSelectedRows)
        for row in removed where visibleEntries.indices.contains(row) {
            let entry = visibleEntries[row]
            guard entry.name != ".." else { continue }
            selectedIDs.remove(entry.id)
            selectedStatistics.remove(entry, recursiveSize: recursiveSizes[entry.id] ?? 0)
        }
        for row in added where visibleEntries.indices.contains(row) {
            let entry = visibleEntries[row]
            guard entry.name != ".." else { continue }
            selectedIDs.insert(entry.id)
            selectedStatistics.add(entry, recursiveSize: recursiveSizes[entry.id] ?? 0)
        }
        trackedSelectedRows = indexes
    }
    func setViewMode(_ mode: PaneViewMode) {
        let wasBranchView = branchState != nil
        if wasBranchView { cancelBranchView() }
        guard tabs.activeViewMode != mode || wasBranchView else { return }
        tabs.activeViewMode = mode
        updatePresentation()
        if wasBranchView { loadDirectory() } else { updateVisibleRows() }
        onNavigationChanged?()
        onViewModeChanged?()
    }
    private func updatePresentation() {
        guard isViewLoaded else { return }
        cancelThumbnailRequests()
        let useCollection = usesCollectionPresentation
        scrollView.isHidden = useCollection
        collectionScrollView.isHidden = !useCollection
        thumbnailControls.isHidden = !useCollection || tabs.activeViewMode != .thumbnails
        if let pathColumn = table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("path")),
           pathColumn.isHidden != (branchState == nil) {
            table.reloadData()
            pathColumn.isHidden = branchState == nil
        }
        collectionView.mode = tabs.activeViewMode
        let brief = useCollection && tabs.activeViewMode == .brief
        collectionLayout.scrollDirection = brief ? .horizontal : .vertical
        if brief {
            collectionLayout.itemSize = NSSize(width: 180, height: rowHeight(for: panelSettings.rowDensity))
        } else {
            let size = CGFloat(thumbnailSizeSlider.doubleValue)
            collectionLayout.itemSize = NSSize(width: size + 16, height: size + 48)
        }
        collectionScrollView.hasVerticalScroller = !brief
        collectionScrollView.hasHorizontalScroller = brief
        if case .local = navigation.location {
            thumbnailSizeSlider.isEnabled = true
            thumbnailSizeLabel.stringValue = "\(Int(thumbnailSizeSlider.doubleValue)) px"
        } else {
            thumbnailSizeSlider.isEnabled = false
            thumbnailSizeLabel.stringValue = "Icons only"
        }
        collectionLayout.invalidateLayout()
        collectionView.reloadData()
        applySelectionFromIDs()
    }
    private func cancelThumbnailRequests() {
        for request in thumbnailRequests.values { QLThumbnailGenerator.shared.cancel(request.request) }
        thumbnailRequests.removeAll()
    }
    private func cancelBranchView() {
        branchTask?.cancel()
        branchTask = nil
        branchState = nil
        branchPaths.removeAll()
        branchPendingEntries.removeAll()
        branchPendingPaths.removeAll()
        branchCancelButton.isHidden = true
    }
    func toggleBranchView(selectedOnly: Bool) {
        if branchState != nil {
            cancelBranchView()
            sourceEntries = []
            visibleEntries = []
            selectedIDs = []
            updatePresentation()
            loadDirectory()
            return
        }
        guard case .local(let rootURL) = navigation.location else {
            setStatus("Branch view is available only for local locations.")
            return
        }
        let roots: [BranchViewRoot]
        if selectedOnly {
            let selectedDirectories = selectedEntries.filter { $0.isDirectory && $0.name != ".." }
            roots = selectedDirectories.compactMap { branchRoot(for: $0, under: rootURL) }
            guard !roots.isEmpty else {
                setStatus("Select one or more local directories for selected-only branch view.")
                return
            }
        } else {
            roots = [BranchViewRoot(url: rootURL.standardizedFileURL, relativePrefix: "")]
        }
        startBranchView(selectedOnly: selectedOnly, roots: roots)
    }
    private func branchRoot(for entry: PaneEntry, under rootURL: URL) -> BranchViewRoot? {
        guard entry.isDirectory, case .local(let url) = entry.reference else { return nil }
        let rootPath = rootURL.standardizedFileURL.path
        let selectedPath = url.standardizedFileURL.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard selectedPath == rootPath || selectedPath.hasPrefix(rootPrefix) else { return nil }
        let prefix = selectedPath == rootPath ? "" : String(selectedPath.dropFirst(rootPrefix.count))
        return BranchViewRoot(url: url.standardizedFileURL, relativePrefix: prefix)
    }
    private func restartBranchView() {
        guard let state = branchState else { return }
        let selectedOnly = state.selectedOnly
        let roots = state.roots
        cancelBranchView()
        startBranchView(selectedOnly: selectedOnly, roots: roots)
    }
    private func startBranchView(selectedOnly: Bool, roots: [BranchViewRoot]) {
        let requestID = UUID()
        branchState = BranchViewState(selectedOnly: selectedOnly, roots: roots, requestID: requestID)
        branchPaths.removeAll()
        branchPendingEntries.removeAll()
        branchPendingPaths.removeAll()
        branchLastFlush = .distantPast
        sourceEntries = []
        visibleEntries = []
        visibleStatistics = PaneEntryStatistics()
        selectedStatistics = PaneEntryStatistics()
        trackedSelectedRows = []
        selectedIDs = []
        branchCancelButton.isHidden = false
        updatePresentation()
        updateVisibleRows()
        let receiveBatch: @MainActor @Sendable ([PaneEntry], [PaneEntryID: String], Int) -> Void = { [weak self] entries, paths, total in
            guard let self, var state = self.branchState, state.requestID == requestID, state.isLoading else { return }
            self.branchPendingEntries.append(contentsOf: entries)
            self.branchPendingPaths.merge(paths, uniquingKeysWith: { _, new in new })
            state.entryCount = total
            self.branchState = state
            if self.branchPendingEntries.count >= 512 || Date().timeIntervalSince(self.branchLastFlush) >= 0.2 {
                self.flushBranchPendingEntries()
            } else {
                self.updateStatus()
            }
        }
        let task = Task.detached(priority: .userInitiated) { () throws -> BranchViewCompletion in
            var seen = Set<String>()
            var entryCount = 0
            var truncated = false
            var inaccessibleDirectories: [URL] = []
            for root in roots {
                try Task.checkCancellation()
                let remaining = 100_000 - entryCount
                guard remaining > 0 else { truncated = true; break }
                let result = try BranchListing.list(root: root.url, includeDirectories: true,
                                                    maxEntries: remaining, batchSize: 128) { batch in
                    var paneEntries: [PaneEntry] = []
                    var paths: [PaneEntryID: String] = [:]
                    for branchEntry in batch {
                        let url = branchEntry.url.standardizedFileURL
                        guard seen.insert(url.path).inserted else { continue }
                        entryCount += 1
                        let relativePath = root.relativePrefix.isEmpty
                            ? branchEntry.relativePath
                            : root.relativePrefix + "/" + branchEntry.relativePath
                        let parentPath = (relativePath as NSString).deletingLastPathComponent
                        let path = parentPath == "." ? "" : parentPath
                        let id = PaneEntryID.local(url.path)
                        paneEntries.append(PaneEntry(
                            id: id,
                            reference: .local(url),
                            name: branchEntry.name,
                            kind: branchEntry.isDirectory ? .directory : .file,
                            size: UInt64(max(0, branchEntry.size)),
                            modifiedAt: branchEntry.modifiedAt
                        ))
                        paths[id] = path
                    }
                    guard !paneEntries.isEmpty else { return }
                    DispatchQueue.main.sync {
                        MainActor.assumeIsolated {
                            receiveBatch(paneEntries, paths, entryCount)
                        }
                    }
                }
                truncated = truncated || result.truncated
                inaccessibleDirectories.append(contentsOf: result.inaccessibleDirectories)
            }
            return BranchViewCompletion(entryCount: entryCount, truncated: truncated,
                                        inaccessibleDirectories: inaccessibleDirectories)
        }
        branchTask = task
        Task { @MainActor [weak self] in
            do {
                let completion = try await task.value
                guard let self, var state = self.branchState, state.requestID == requestID else { return }
                self.flushBranchPendingEntries()
                state.entryCount = completion.entryCount
                state.truncated = completion.truncated
                state.inaccessibleDirectories = completion.inaccessibleDirectories
                state.isLoading = false
                self.branchState = state
                self.branchTask = nil
                self.branchCancelButton.isHidden = true
                self.updateStatus()
            } catch is CancellationError {
                guard let self, var state = self.branchState, state.requestID == requestID, state.isLoading else { return }
                self.flushBranchPendingEntries()
                state.entryCount = self.sourceEntries.count
                state.isLoading = false
                state.cancelled = true
                self.branchState = state
                self.branchTask = nil
                self.branchCancelButton.isHidden = true
                self.updateStatus()
            } catch {
                guard let self, var state = self.branchState, state.requestID == requestID else { return }
                self.flushBranchPendingEntries()
                state.isLoading = false
                self.branchState = state
                self.branchTask = nil
                self.branchCancelButton.isHidden = true
                self.setStatus("Branch view failed: \(error.localizedDescription)")
            }
        }
    }
    @discardableResult
    func cancelBranchListing() -> Bool {
        guard var state = branchState, state.isLoading else { return false }
        branchTask?.cancel()
        branchTask = nil
        flushBranchPendingEntries()
        state.entryCount = sourceEntries.count
        state.isLoading = false
        state.cancelled = true
        branchState = state
        branchCancelButton.isHidden = true
        updateStatus()
        return true
    }
    @objc private func cancelBranchFromButton(_ sender: Any?) { _ = cancelBranchListing() }
    private func flushBranchPendingEntries() {
        guard !branchPendingEntries.isEmpty else { return }
        let pending = branchPendingEntries
        branchPendingEntries.removeAll(keepingCapacity: true)
        branchPaths.merge(branchPendingPaths, uniquingKeysWith: { _, new in new })
        branchPendingPaths.removeAll(keepingCapacity: true)
        sourceEntries.append(contentsOf: pending)
        let query = filterField.stringValue
        visibleEntries.append(contentsOf: pending.filter {
            (showHiddenFiles || !$0.name.hasPrefix(".")) &&
            (query.isEmpty || $0.name.range(of: query, options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX")) != nil)
        })
        branchLastFlush = Date()
        table.reloadData()
        updateStatus()
    }
    
    private func applySelectionFromIDs() {
        let matching = IndexSet(visibleEntries.indices.filter { selectedIDs.contains(visibleEntries[$0].id) })
        let indexes = matching.isEmpty && !visibleEntries.isEmpty ? IndexSet(integer: 0) : matching
        isUpdatingCollectionSelection = true
        if usesCollectionPresentation {
            collectionView.selectionIndexPaths = Set(indexes.map { IndexPath(item: $0, section: 0) })
        } else {
            table.selectRowIndexes(indexes, byExtendingSelection: false)
        }
        isUpdatingCollectionSelection = false
        recomputeSelectedStatistics(for: indexes)
        selectionModel.setCursor(indexes.last.flatMap { visibleEntries.indices.contains($0) ? visibleEntries[$0].id : nil })
    }
    private func setSelectedRows(_ indexes: IndexSet, extending: Bool = false) {
        var desired = extending ? currentSelectedIndexes : IndexSet()
        if extending { desired.formUnion(indexes) } else { desired = indexes }
        isUpdatingCollectionSelection = true
        if usesCollectionPresentation {
            collectionView.selectionIndexPaths = Set(desired.map { IndexPath(item: $0, section: 0) })
            if let last = indexes.last {
                let position: NSCollectionView.ScrollPosition = tabs.activeViewMode == .brief ? .centeredHorizontally : .nearestVerticalEdge
                collectionView.scrollToItems(at: [IndexPath(item: last, section: 0)], scrollPosition: position)
            }
        } else {
            table.selectRowIndexes(desired, byExtendingSelection: false)
            if let last = indexes.last { table.scrollRowToVisible(last) }
        }
        isUpdatingCollectionSelection = false
        selectedIDs = Set(desired.compactMap { row in
            guard visibleEntries.indices.contains(row), visibleEntries[row].name != ".." else { return nil }
            return visibleEntries[row].id
        })
        selectionModel.setCursor(indexes.last.flatMap { visibleEntries.indices.contains($0) ? visibleEntries[$0].id : nil })
        recomputeSelectedStatistics(for: desired)
        updateStatus()
        onCursorChanged?()
    }
    var canUseBriefNavigation: Bool { tabs.activeViewMode == .brief && branchState == nil }
    var commandBindingScope: BindingScope { canUseBriefNavigation ? .paneBrief : .pane }
    func moveBriefCursor(_ direction: KeyDirection, modifiers: KeyModifiers) -> Bool {
        guard canUseBriefNavigation else { return false }
        let current = currentCursorIndex >= 0 ? currentCursorIndex : 0
        let rowsPerColumn = max(1, Int(collectionView.bounds.height / max(collectionLayout.itemSize.height, 1)))
        let next: Int
        switch direction {
        case .left: next = current - rowsPerColumn
        case .right: next = current + rowsPerColumn
        case .down: next = current + 1
        case .up: next = current - 1
        }
        guard visibleEntries.indices.contains(next) else { return true }
        if modifiers.contains(.command) {
            var indexes = currentSelectedIndexes
            if indexes.contains(next) { indexes.remove(next) } else { indexes.insert(next) }
            setSelectedRows(indexes)
        } else {
            setSelectedRows(IndexSet(integer: next), extending: modifiers.contains(.shift))
        }
        return true
    }
    @objc private func thumbnailSizeChanged(_ sender: NSSlider) {
        cancelThumbnailRequests()
        updatePresentation()
    }

    private func updateResponsiveColumns() {
        guard isViewLoaded, !isUpdatingResponsiveColumns else { return }
        let width = scrollView.contentView.bounds.width
        guard width > 0 else { return }
        isUpdatingResponsiveColumns = true
        defer { isUpdatingResponsiveColumns = false }
        let dateOnly = (view.window?.frame.width ?? .greatestFiniteMagnitude) <= 760
        if dateOnly != usesDateOnlyFormat {
            updateDateFormatter(dateOnly: dateOnly)
            usesDateOnlyFormat = dateOnly
            table.reloadData()
        }
        let visibility: [(String, Bool)] = [
            ("attributes", width < 432),
            ("extension", width < 364),
            ("size", width < 322),
            ("modified", width < 262)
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

    func focusTable() { view.window?.makeFirstResponder(focusView) }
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
    func toggleCurrentMarkAndAdvance() {
        let row = currentCursorIndex >= 0 ? currentCursorIndex : 0
        guard visibleEntries.indices.contains(row) else { return }
        var selected = currentSelectedIndexes
        if selected.contains(row) { selected.remove(row) } else { selected.insert(row) }
        setSelectedRows(selected)
        if row + 1 < visibleEntries.count {
            setSelectedRows(IndexSet(integer: row + 1), extending: true)
        }
    }

    func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
        let key = tableColumn.identifier.rawValue
        let sortKey = key == "modified" ? SortColumn.date.rawValue : key
        guard let column = SortColumn(rawValue: sortKey) else { return }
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
            cell.textField?.font = regularRowFont
            if panelSettings.iconsEnabled {
                if entry.name == ".." { cell.imageView?.image = NSImage(systemSymbolName: "arrow.turn.up.left", accessibilityDescription: "Parent folder") }
                else if case .local(let url) = entry.reference { cell.imageView?.image = NSWorkspace.shared.icon(forFile: url.path) }
                else if case .archive = entry.reference { cell.imageView?.image = NSImage(systemSymbolName: "archivebox", accessibilityDescription: "Archive entry") }
                else { cell.imageView?.image = NSImage(systemSymbolName: "network", accessibilityDescription: "Remote entry") }
            } else {
                cell.imageView?.image = nil
            }
            cell.imageView?.isHidden = !panelSettings.iconsEnabled
        case "extension":
            cell.textField?.stringValue = entry.isDirectory ? "" : URL(fileURLWithPath: entry.name).pathExtension
            cell.textField?.font = regularRowFont
        case "size":
            if let size = recursiveSizes[entry.id] { cell.textField?.stringValue = displayBytes(size) }
            else if entry.isDirectory { cell.textField?.stringValue = "<DIR>" }
            else if let size = entry.size { cell.textField?.stringValue = displayBytes(Int64(clamping: size)) }
            else { cell.textField?.stringValue = "?" }
            cell.textField?.alignment = .right
            cell.textField?.font = monospacedDigitRowFont
        case "modified":
            cell.textField?.stringValue = entry.modifiedAt.map(modifiedDateFormatter.string(from:)) ?? ""
            cell.textField?.font = monospacedDigitRowFont
        case "path":
            cell.textField?.stringValue = branchPaths[entry.id] ?? ""
            cell.textField?.font = regularRowFont
        case "attributes":
            cell.textField?.stringValue = entry.attributes ?? ""
            cell.textField?.font = monospacedRowFont
        default:
            if let column = PaneColumn(rawValue: columnID.rawValue) {
                let value = metadataValue(for: entry, column: column)
                if column == .finderTags {
                    cell.textField?.attributedStringValue = finderTagText(value)
                } else {
                    cell.textField?.stringValue = value
                }
                cell.textField?.font = column == .permissions ? monospacedRowFont : regularRowFont
            } else {
                cell.textField?.stringValue = ""
                cell.textField?.font = regularRowFont
            }
        }
        if columnID.rawValue == PaneColumn.finderTags.rawValue {
            cell.textField?.attributedStringValue = finderTagText(cell.textField?.stringValue ?? "")
        } else {
            cell.textField?.textColor = cutEntryIDs.contains(entry.id) ? .secondaryLabelColor : .labelColor
        }
        return cell
    }
    private func finderTagText(_ value: String) -> NSAttributedString {
        let result = NSMutableAttributedString(string: value)
        let labels = NSWorkspace.shared.fileLabels
        let colors = NSWorkspace.shared.fileLabelColors
        let fullRange = NSRange(value.startIndex..<value.endIndex, in: value)
        var searchRange = fullRange
        while searchRange.length > 0 {
            let dotRange = (value as NSString).range(of: "●", options: [], range: searchRange)
            guard dotRange.location != NSNotFound else { break }
            let nameStart = dotRange.location + dotRange.length
            let tail = NSRange(location: nameStart, length: fullRange.location + fullRange.length - nameStart)
            let nextDot = (value as NSString).range(of: "●", options: [], range: tail)
            let nameEnd = nextDot.location == NSNotFound ? fullRange.location + fullRange.length : nextDot.location
            let nameRange = NSRange(location: nameStart, length: max(0, nameEnd - nameStart))
            let rawName = (value as NSString).substring(with: nameRange).trimmingCharacters(in: .whitespaces)
            if let colorIndex = labels.firstIndex(where: { rawName.localizedCaseInsensitiveContains($0) }),
               colors.indices.contains(colorIndex) {
                result.addAttribute(.foregroundColor, value: colors[colorIndex], range: dotRange)
            }
            let next = dotRange.location + dotRange.length
            searchRange = NSRange(location: next, length: fullRange.location + fullRange.length - next)
        }
        return result
    }
    private func metadataValue(for entry: PaneEntry, column: PaneColumn) -> String {
        guard case .local(let url) = entry.reference, column != .name else { return "—" }
        if let key = metadataKeyByEntry[entry.id], let value = metadataCache.value(for: key)?[column] { return value }
        guard metadataTasks[entry.id] == nil else { return "…" }
        let columns = Set(panelSettings.columns(forPaneID: paneID)).subtracting([.name, .extension, .size, .modified])
        guard !columns.isEmpty else { return "—" }
        let requestedGeneration = generation
        let task = Task.detached(priority: .utility) {
            loadPaneMetadata(url: url, columns: columns)
        }
        metadataTasks[entry.id] = Task { @MainActor [weak self] in
            let result = await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
            guard let self, !Task.isCancelled, self.generation == requestedGeneration,
                  let row = self.visibleEntries.firstIndex(where: { $0.id == entry.id }),
                  case .local(let currentURL) = entry.reference, currentURL == url else { return }
            let visibleRows = self.table.rows(in: self.table.visibleRect)
            guard visibleRows.location >= 0, visibleRows.length > 0 else {
                self.metadataTasks.removeValue(forKey: entry.id)
                return
            }
            let lower = min(visibleRows.location, self.visibleEntries.count)
            let upper = min(visibleRows.location + visibleRows.length, self.visibleEntries.count)
            let visibleIDs = Set(self.visibleEntries[lower..<max(lower, upper)].map(\.id))
            guard PaneMetadataRequestGate.shouldPublish(entryID: entry.id, requestGeneration: requestedGeneration,
                                                        currentGeneration: self.generation, visibleEntryIDs: visibleIDs) else {
                self.metadataTasks.removeValue(forKey: entry.id)
                return
            }
            self.metadataTasks.removeValue(forKey: entry.id)
            if self.metadataKeyByEntry[entry.id] == nil {
                self.metadataKeyByEntryOrder.append(entry.id)
                if self.metadataKeyByEntryOrder.count > 512 {
                    let expired = self.metadataKeyByEntryOrder.removeFirst()
                    self.metadataKeyByEntry.removeValue(forKey: expired)
                }
            }
            self.metadataKeyByEntry[entry.id] = result.key
            self.metadataCache.insert(result.values, for: result.key)
            if let sortColumn = metadataSortColumn(self.sort), result.values[sortColumn] != nil {
                self.updateVisibleRows()
            } else {
                self.table.reloadData(forRowIndexes: IndexSet(integer: row),
                                      columnIndexes: IndexSet(integersIn: 0..<self.table.numberOfColumns))
            }
        }
        return "…"
    }

    @objc private func visibleTableRowsDidChange(_ notification: Notification) {
        guard !table.isHidden, table.numberOfRows > 0 else { return }
        let visible = table.rows(in: table.visibleRect)
        guard visible.location >= 0, visible.length > 0 else { return }
        let lower = min(visible.location, visibleEntries.count)
        let upper = min(visible.location + visible.length, visibleEntries.count)
        let visibleIDs = Set(visibleEntries[lower..<max(lower, upper)].map(\.id))
        let offscreen = metadataTasks.keys.filter { !visibleIDs.contains($0) }
        for id in offscreen {
            metadataTasks[id]?.cancel()
            metadataTasks.removeValue(forKey: id)
        }
    }

    func numberOfSections(in collectionView: NSCollectionView) -> Int { 1 }
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        visibleEntries.count
    }
    func collectionView(_ collectionView: NSCollectionView,
                        itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: PaneCollectionViewItem.reuseIdentifier,
                                           for: indexPath) as! PaneCollectionViewItem
        let entry = visibleEntries[indexPath.item]
        item.configure(entry: entry, mode: tabs.activeViewMode,
                       thumbnailSize: CGFloat(thumbnailSizeSlider.doubleValue),
                       paneID: paneID)
        return item
    }
    func collectionView(_ collectionView: NSCollectionView, willDisplay item: NSCollectionViewItem,
                        forRepresentedObjectAt indexPath: IndexPath) {
        guard tabs.activeViewMode == .thumbnails, branchState == nil,
              visibleEntries.indices.contains(indexPath.item),
              let item = item as? PaneCollectionViewItem else { return }
        requestThumbnail(for: visibleEntries[indexPath.item], row: indexPath.item, in: item)
    }
    func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem,
                        forRepresentedObjectAt indexPath: IndexPath) {
        guard let item = item as? PaneCollectionViewItem, let id = item.entryID else { return }
        cancelThumbnail(for: id)
    }
    private func requestThumbnail(for entry: PaneEntry, row: Int, in item: PaneCollectionViewItem) {
        guard case .local(let url) = entry.reference else { return }
        let key = ThumbnailCacheKey(url: url, modifiedAt: entry.modifiedAt, size: entry.size)
        if let cached = thumbnailCache.value(for: key), let image = NSImage(data: cached) {
            item.showThumbnail(image, paneID: paneID)
            return
        }
        guard thumbnailRequests[entry.id] == nil else { return }
        let size = CGFloat(thumbnailSizeSlider.doubleValue)
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: size, height: size),
            scale: view.window?.backingScaleFactor ?? 1,
            representationTypes: [.thumbnail]
        )
        let requestID = UUID()
        thumbnailRequests[entry.id] = ThumbnailRequest(id: requestID, request: request)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] thumbnail, _ in
            guard let imageData = thumbnail.flatMap({ pngData(from: $0.cgImage) }) else {
                Task { @MainActor [weak self] in
                    guard let self, self.thumbnailRequests[entry.id]?.id == requestID else { return }
                    self.thumbnailRequests.removeValue(forKey: entry.id)
                }
                return
            }
            Task { @MainActor [weak self] in
                guard let self, self.thumbnailRequests[entry.id]?.id == requestID else { return }
                self.thumbnailRequests.removeValue(forKey: entry.id)
                self.thumbnailCache.insert(imageData, for: key)
                guard self.tabs.activeViewMode == .thumbnails, self.branchState == nil,
                      self.visibleEntries.indices.contains(row),
                      self.visibleEntries[row].id == entry.id,
                      let visibleItem = self.collectionView.item(at: IndexPath(item: row, section: 0)) as? PaneCollectionViewItem,
                      let image = NSImage(data: imageData) else { return }
                visibleItem.showThumbnail(image, paneID: self.paneID)
            }
        }
    }
    private func cancelThumbnail(for id: PaneEntryID) {
        guard let pending = thumbnailRequests.removeValue(forKey: id) else { return }
        QLThumbnailGenerator.shared.cancel(pending.request)
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !usesCollectionPresentation, !isUpdatingVisibleRows, !isUpdatingCollectionSelection else { return }
        let indexes = table.selectedRowIndexes
        selectionModel.setCursor(visibleEntries.indices.contains(currentCursorIndex) ? visibleEntries[currentCursorIndex].id : nil)
        updateSelectedStatistics(for: indexes)
        onCursorChanged?()
        if showOnlySelected && !isUpdatingVisibleRows { updateVisibleRows() } else { updateStatus() }
    }
    func collectionViewSelectionDidChange(_ notification: Notification) {
        guard usesCollectionPresentation, !isUpdatingCollectionSelection else { return }
        let indexes = currentSelectedIndexes
        selectionModel.setCursor(visibleEntries.indices.contains(currentCursorIndex) ? visibleEntries[currentCursorIndex].id : nil)
        updateSelectedStatistics(for: indexes)
        onCursorChanged?()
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
    private func handleQuickSearch(_ event: NSEvent) -> Bool {
        guard quickSearchMode == .typeToFilter,
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        if event.keyCode == 51 {
            guard !filterField.stringValue.isEmpty else { return false }
            filterField.stringValue = String(filterField.stringValue.dropLast())
            filterChanged(nil)
            return true
        }
        guard let characters = event.characters, !characters.isEmpty,
              characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return false }
        filterField.stringValue.append(contentsOf: characters)
        filterChanged(nil)
        return true
    }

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

    func openSelectedEntry() { openSelected(nil) }

    @objc private func openSelected(_ sender: Any?) {
        guard let entry = selectedEntries.first ?? cursorEntry else { return }
        if entry.name == ".." { goUp(); return }
        if entry.isDirectory {
            if let child = router.childLocation(for: entry, in: navigation.location) { navigate(.openLocation(child)) }
            else { setStatus("Cannot open this entry in its current location.") }
            return
        }
        if case .archive(let archiveURL, let path) = entry.reference,
           ArchiveFormat.isArchiveFilename(URL(fileURLWithPath: entry.name)) {
            setStatus("Opening nested archive \(entry.name)…")
            Task { [weak self] in
                do {
                    let nestedURL = try await NestedArchiveCache.shared.openNestedArchive(
                        outerURL: archiveURL,
                        entryPath: path
                    )
                    self?.navigate(.openLocation(.archive(archiveURL: nestedURL, innerPath: "")))
                } catch {
                    self?.setStatus(error.localizedDescription)
                }
            }
            return
        }
        guard case .local(let url) = entry.reference else {
            setStatus("Use F3 to inspect or materialize remote/archive files.")
            return
        }
        if ArchiveFormat.isArchiveFilename(url) {
            navigate(.openLocation(.archive(archiveURL: url, innerPath: "")))
        } else if applicationLauncher.open(url) {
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
    func reveal(entryNamed name: String, in location: PaneLocation) {
        guard !name.isEmpty else { return }
        pendingSelectionName = nil
        filterField.stringValue = ""
        do {
            if let plan = try navigation.prepare(.openLocation(location)) {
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
        refreshVolumeCapacity(force: true)
        loadDirectory(selecting: name)
    }

    private func selectPendingEntryIfAvailable(named name: String) {
        guard let row = visibleEntries.firstIndex(where: { $0.name == name }) else { return }
        if pendingSelectionName == name { pendingSelectionName = nil }
        setSelectedRows(IndexSet(integer: row))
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
        if let entry = cursorEntry,
           let child = router.childLocation(for: entry, in: navigation.location) {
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
        collectionView.reloadData()
    }

    func clearCutEntries() {
        cutEntryIDs.removeAll()
        table.reloadData()
        collectionView.reloadData()
    }
    func markEntries(named names: Set<String>) {
        let ids = Set(sourceEntries.filter { names.contains($0.name) && $0.name != ".." }.map(\.id))
        selectedIDs.formUnion(ids)
        updateVisibleRows()
    }


    private func displayActiveTab() {
        cancelBranchView()
        cancelThumbnailRequests()
        for task in metadataTasks.values { task.cancel() }
        metadataTasks.removeAll()
        metadataKeyByEntry.removeAll()
        metadataKeyByEntryOrder.removeAll()
        configureTableColumns()
        listingTask?.cancel()
        stopWatching()
        listingModel.setNavigation(tabs.activeNavigation)
        generation = UUID()
        promptRemoteOnListing = true
        selectedIDs = []
        connectionState = .disconnected
        currentCapabilities = []
        sourceEntries = []
        visibleEntries = []
        visibleStatistics = PaneEntryStatistics()
        selectedStatistics = PaneEntryStatistics()
        trackedSelectedRows = []
        table.deselectAll(nil)
        table.reloadData()
        collectionView.selectionIndexPaths = []
        updatePresentation()
        updatePathDisplay()
        updateTabStrip()
        onNavigationChanged?()
        loadDirectory()
        focusTable()
    }

    func updateVisibleRows() {
        guard !isUpdatingVisibleRows else { return }
        visibleRowsTask?.cancel()
        visibleRowsTask = nil
        let requestID = UUID()
        visibleRowsRequestID = requestID
        let query = filterField.stringValue
        let sortValues: [PaneEntryID: String]
        if let column = metadataSortColumn(sort) {
            sortValues = Dictionary(uniqueKeysWithValues: metadataKeyByEntry.compactMap { id, key in
                if let values = metadataCache.value(for: key), let value = values[column] { return (id, value) }
                return nil
            })
        } else {
            sortValues = [:]
        }
        let input = VisibleRowsInput(
            sourceEntries: sourceEntries,
            showHiddenFiles: showHiddenFiles,
            showOnlySelected: showOnlySelected && branchState == nil,
            selectedIDs: selectedIDs,
            query: query,
            sort: sort,
            locale: Locale.current,
            recursiveSizes: recursiveSizes,
            metadataSortValues: sortValues,
            directoriesFirst: panelSettings.directoriesFirst,
            sortCaseSensitive: panelSettings.sortCaseSensitive,
            preserveInputOrder: branchState != nil
        )
        if branchState == nil && (sourceEntries.count >= 1_000 || metadataSortColumn(sort) != nil) {
            let task = Task.detached(priority: .userInitiated) { prepareVisibleRows(input) }
            visibleRowsTask = task
            status.stringValue = "Preparing view…"
            Task { @MainActor [weak self] in
                let prepared = await task.value
                guard let self, self.visibleRowsRequestID == requestID else { return }
                self.visibleRowsTask = nil
                self.installVisibleRows(prepared, requestID: requestID)
            }
            return
        }
        installVisibleRows(prepareVisibleRows(input), requestID: requestID)
    }

    private func installVisibleRows(_ prepared: PreparedVisibleRows, requestID: UUID) {
        guard visibleRowsRequestID == requestID, !isUpdatingVisibleRows else { return }
        isUpdatingVisibleRows = true
        defer { isUpdatingVisibleRows = false }
        visibleEntries = prepared.entries
        visibleStatistics = prepared.statistics
        if branchState == nil, let parent = parentEntry() { visibleEntries.insert(parent, at: 0) }
        if branchState != nil { visibleStatistics = PaneEntryStatistics(entries: visibleEntries) }
        if usesCollectionPresentation { cancelThumbnailRequests() }
        table.reloadData()
        visibleTableRowsDidChange(Notification(name: NSView.boundsDidChangeNotification))
        collectionView.reloadData()
        applySelectionFromIDs()
        updateStatus()
        table.tableColumns.forEach { column in
            let identifier = column.identifier.rawValue
            let label = PaneColumn(rawValue: identifier)?.title ?? (identifier == "path" ? "Path" : identifier)
            let isSortColumn = identifier == "modified" ? sort.column == .date : sort.column.rawValue == identifier
            column.title = label + (isSortColumn ? (sort.ascending ? " ▲" : " ▼") : "")
        }
        if let requestedName = pendingSelectionName {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.pendingSelectionName == requestedName {
                    self.selectPendingEntryIfAvailable(named: requestedName)
                }
                self.publishCommittedListingIfReady()
            }
        } else {
            publishCommittedListingIfReady()
        }
    }

    private func publishCommittedListingIfReady() {
        guard pendingListingPublication else { return }
        pendingListingPublication = false
        isListing = false
        listingObservers.values.forEach { $0(listingModel.snapshot) }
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

    private func refreshVolumeCapacity(for location: PaneLocation? = nil, force: Bool = false) {
        let location = location ?? navigation.location
        guard case .local(let url) = location else {
            if location == navigation.location {
                volumeCapacityRequestID = UUID()
                volumeCapacityRefreshWork?.cancel()
                volumeCapacityRefreshWork = nil
                volumeCapacityURL = nil
                volumeCapacityUpdatedAt = nil
                volumeCapacityText = ""
            }
            return
        }
        let standardizedURL = url.standardizedFileURL
        if !force, volumeCapacityURL == standardizedURL,
           let volumeCapacityUpdatedAt,
           Date().timeIntervalSince(volumeCapacityUpdatedAt) < 60 {
            return
        }
        let requestID = UUID()
        volumeCapacityRequestID = requestID
        let task = Task.detached(priority: .utility) {
            let values = try? standardizedURL.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey])
            return (values?.volumeAvailableCapacity.map { Int64($0) },
                    values?.volumeTotalCapacity.map { Int64($0) })
        }
        Task { @MainActor [weak self] in
            let (available, total) = await task.value
            let freeText = available.map { displayBytes($0) } ?? "?"
            let totalText = total.map { displayBytes($0) } ?? "?"
            let text = "\(freeText) free of \(totalText)"
            guard let self, self.volumeCapacityRequestID == requestID,
                  self.navigation.location == location else { return }
            self.volumeCapacityURL = standardizedURL
            self.volumeCapacityUpdatedAt = Date()
            self.volumeCapacityText = text
            self.updateStatus()
            let work = DispatchWorkItem { [weak self] in self?.refreshVolumeCapacity(force: true) }
            self.volumeCapacityRefreshWork?.cancel()
            self.volumeCapacityRefreshWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: work)
        }
    }
    func updateStatus() {
        if let branchState {
            let label = branchState.selectedOnly ? "Selected branch view" : "Branch view"
            let loading = branchState.isLoading ? " scanned…" : (branchState.cancelled ? " cancelled" : "")
            let truncated = branchState.truncated ? " · Truncated at 100,000 entries" : ""
            let inaccessible = branchState.inaccessibleDirectories.isEmpty ? "" :
                " · \(branchState.inaccessibleDirectories.count) inaccessible directories"
            status.stringValue = "\(label): \(branchState.entryCount) entries\(loading)\(truncated)\(inaccessible)"
            status.toolTip = branchState.inaccessibleDirectories.map(\.path).joined(separator: "\n")
            return
        }
        let selectedSize = selectedStatistics.totalSize
        let totalSize = visibleStatistics.totalSize
        let selectedFileCount = selectedStatistics.fileCount
        let selectedFolderCount = selectedStatistics.folderCount
        let fileCount = visibleStatistics.fileCount
        let folderCount = visibleStatistics.folderCount
        let capacityText = volumeCapacityText.isEmpty ? "" : " · \(volumeCapacityText)"
        var suffix = ""
        if case .archive = navigation.location { suffix = " · read-only archive" }
        if case .remote = navigation.location { suffix = " · \(connectionState.message)" }
        let message = "\(displayBytes(selectedSize)) / \(displayBytes(totalSize)) in \(selectedFileCount) / \(fileCount) files, \(selectedFolderCount) / \(folderCount) folders\(capacityText)\(suffix)"
        let filterText = showOnlySelected ? " · Showing selected only" : ""
        status.stringValue = watcherWarning.map { "\(message)\(filterText) · Watching unavailable: \($0)" } ?? "\(message)\(filterText)"
    }

    func selectGroup(pattern: String, selecting: Bool) {
        let matcher = FileNamePattern.Matcher(patterns: pattern)
        var indexes = currentSelectedIndexes
        for (row, entry) in visibleEntries.enumerated() where entry.name != ".." && matcher.matches(entry.name) {
            if selecting { indexes.insert(row) } else { indexes.remove(row) }
        }
        setSelectedRows(indexes)
        updateStatus()
    }
    @discardableResult
    func selectEntries(named names: Set<String>, extendSelection: Bool = false) -> [String] {
        var indexes = extendSelection ? currentSelectedIndexes : IndexSet()
        var foundNames = Set<String>()
        var firstRow: Int?
        for (row, entry) in visibleEntries.enumerated()
        where names.contains(entry.name) {
            indexes.insert(row)
            foundNames.insert(entry.name)
            firstRow = firstRow ?? row
        }
        setSelectedRows(indexes)
        if let firstRow, usesCollectionPresentation {
            let position: NSCollectionView.ScrollPosition = tabs.activeViewMode == .brief ? .centeredHorizontally : .nearestVerticalEdge
            collectionView.scrollToItems(at: [IndexPath(item: firstRow, section: 0)], scrollPosition: position)
        }
        return names.subtracting(foundNames).sorted()
    }

    func selectAllVisibleEntries() {
        setSelectedRows(IndexSet(visibleEntries.indices.filter { visibleEntries[$0].name != ".." }))
    }
    func invertSelection() {
        let selected = currentSelectedIndexes
        var indexes = IndexSet()
        for row in visibleEntries.indices where visibleEntries[row].name != ".." && !selected.contains(row) { indexes.insert(row) }
        setSelectedRows(indexes)
        updateStatus()
    }
    private func navigationSelectionName(for plan: NavigationPlan, from origin: PaneLocation) -> String {
        guard router.parent(of: origin) == plan.destination else { return ".." }
        switch origin {
        case .local(let url):
            return url.lastPathComponent
        case .archive(let url, let innerPath):
            if innerPath.isEmpty {
                return NestedArchiveCache.containingEntryName(for: url) ?? url.lastPathComponent
            }
            return (innerPath as NSString).lastPathComponent
        case .remote(_, let path):
            return (path as NSString).lastPathComponent
        }
    }
    private func navigate(_ action: NavigationAction) {
        do {
            let origin = navigation.location
            guard let plan = try navigation.prepare(action) else { return }
            loadDirectory(using: plan, selecting: navigationSelectionName(for: plan, from: origin))
        } catch {
            setStatus(error.localizedDescription)
        }
    }

    private func updatePathDisplay() {
        guard isViewLoaded else { return }
        pathField.stringValue = router.displayString(for: navigation.location)
        rebuildLocationMenu()
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === locationMenu.menu else { return }
        refreshMountedNetworkVolumeMenu()
    }

    private func refreshMountedNetworkVolumeMenu() {
        guard mountedNetworkVolumesTask == nil else {
            needsMountedNetworkVolumesRefresh = true
            return
        }
        mountedNetworkVolumesTask = Task { [weak self] in
            let volumes = await Task.detached(priority: .utility) {
                NetworkVolumeMounter.mountedNetworkVolumes()
            }.value
            guard let self else { return }
            mountedNetworkVolumes = volumes
            let shouldRefreshAgain = needsMountedNetworkVolumesRefresh
            needsMountedNetworkVolumesRefresh = false
            mountedNetworkVolumesTask = nil
            rebuildLocationMenu()
            if shouldRefreshAgain { refreshMountedNetworkVolumeMenu() }
        }
    }

    private func rebuildLocationMenu() {
        guard isViewLoaded else { return }
        locationMenu.removeAllItems()
        let display = router.displayString(for: navigation.location)
        let currentTitle: String
        let currentImage: NSImage?
        let currentNetworkVolume: NetworkVolumeInfo?
        if case .local(let url) = navigation.location {
            let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeNameKey, .volumeAvailableCapacityKey], options: [.skipHiddenVolumes]) ?? []
            let volume = mounted.first { url.path == $0.path || url.path.hasPrefix($0.path.hasSuffix("/") ? $0.path : $0.path + "/") } ?? url
            let values = try? volume.resourceValues(forKeys: [.volumeNameKey])
            currentTitle = values?.volumeName ?? volume.lastPathComponent
            currentNetworkVolume = networkVolume(containing: url)
            currentImage = currentNetworkVolume == nil
                ? NSWorkspace.shared.icon(forFile: volume.path)
                : NSImage(systemSymbolName: "network", accessibilityDescription: "Network volume")
        } else {
            currentTitle = display
            currentNetworkVolume = nil
            let imageName: String
            if case .archive = navigation.location { imageName = "archivebox" } else { imageName = "network" }
            currentImage = NSImage(systemSymbolName: imageName, accessibilityDescription: nil)
        }
        let current = NSMenuItem(title: currentTitle.isEmpty ? display : currentTitle, action: #selector(chooseRecent(_:)), keyEquivalent: "")
        current.target = self
        current.representedObject = navigation.location
        current.image = currentImage
        current.toolTip = currentNetworkVolume?.serverURL?.absoluteString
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
            let networkPaths = Set(mountedNetworkVolumes.map { $0.url.standardizedFileURL.path })
            let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeNameKey, .volumeAvailableCapacityKey], options: [.skipHiddenVolumes]) ?? []
            for volume in volumes where !networkPaths.contains(volume.standardizedFileURL.path) {
                let capacity = try? volume.resourceValues(forKeys: [.volumeNameKey, .volumeAvailableCapacityKey])
                let available = capacity?.volumeAvailableCapacity.map { displayBytes(Int64($0)) } ?? "?"
                let name = capacity?.volumeName ?? volume.lastPathComponent
                addLocationMenuItem(title: "\(name) · \(available) free", location: .local(volume))
            }
            if !mountedNetworkVolumes.isEmpty {
                locationMenu.menu?.addItem(.separator())
                let networkHeader = NSMenuItem(title: "Network Volumes", action: nil, keyEquivalent: "")
                networkHeader.isEnabled = false
                locationMenu.menu?.addItem(networkHeader)
                for volume in mountedNetworkVolumes {
                    let item = addLocationMenuItem(title: volume.name, location: .local(volume.url))
                    item.image = NSImage(systemSymbolName: "network", accessibilityDescription: "Network volume")
                    item.toolTip = volume.serverURL?.absoluteString ?? volume.url.path
                }
            }
        }
    }

    private func networkVolume(containing url: URL) -> NetworkVolumeInfo? {
        let path = url.standardizedFileURL.path
        return mountedNetworkVolumes.first { volume in
            let root = volume.url.standardizedFileURL.path
            return path == root || path.hasPrefix(root == "/" ? "/" : root + "/")
        }
    }

    @discardableResult
    private func addLocationMenuItem(title: String, location: PaneLocation) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(chooseRecent(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = location
        locationMenu.menu?.addItem(item)
        return item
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
            button.setContentHuggingPriority(.defaultLow, for: .horizontal)
            button.setContentCompressionResistancePriority(.fittingSizeCompression, for: .horizontal)
            button.cell?.lineBreakMode = .byTruncatingTail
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
        if branchState != nil {
            if plan == nil {
                restartBranchView()
                return
            }
            cancelBranchView()
        }
        visibleRowsTask?.cancel()
        visibleRowsTask = nil
        visibleRowsRequestID = UUID()
        listingTask?.cancel()
        recursiveSizeRequest = UUID()
        recursiveSizeTask?.cancel()
        recursiveSizeTask = nil
        let listingRequest = plan.map { listingModel.begin($0) } ?? listingModel.beginRefresh()
        self.listingRequest = listingRequest
        let isNavigation = listingRequest.destination != navigation.location
        if isNavigation { stopWatching() }
        isListing = true
        pendingListingPublication = false
        let request = UUID()
        generation = request
        for task in metadataTasks.values { task.cancel() }
        metadataTasks.removeAll()
        metadataKeyByEntry.removeAll()
        metadataKeyByEntryOrder.removeAll()
        let destination = listingRequest.destination
        refreshVolumeCapacity(for: destination)
        status.stringValue = statusMessage ?? (isNavigation ? "Loading \(router.displayString(for: destination))…" : "Loading…")
        listingTask = Task { [weak self] in
            guard let self else { return }
            let interval = signposter.beginInterval("Directory Listing")
            defer { signposter.endInterval("Directory Listing", interval) }
            if case .remote(let profileID, _) = destination {
                connectionState = await router.remote.connectionState(profileID: profileID)
                guard connectionState == .connected else {
                    guard !Task.isCancelled, generation == request else { return }
                    isListing = false
                    pendingListingPublication = false
                    listingModel.cancel(listingRequest)
                    self.listingRequest = nil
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
                let didCommitListing = listingModel.commit(listingRequest, listing: listing)
                guard didCommitListing else {
                    isListing = false
                    pendingListingPublication = false
                    self.listingRequest = nil
                    return
                }
                let didChangeLocation = listingModel.navigation.location != tabs.activeNavigation.location
                tabs.activeNavigation = listingModel.navigation
                if didChangeLocation {
                    configureTableColumns()
                    refreshVolumeCapacity(for: navigation.location)
                    updatePathDisplay()
                    updateTabStrip()
                    onNavigationChanged?()
                }
                pendingListingPublication = true
                self.listingRequest = nil
                connectionState = listing.connectionState
                currentCapabilities = listing.capabilities
                sourceEntries = listing.entries
                if currentCapabilities.contains(.watch), watchToken == nil { startWatching(navigation.location) }
                else if !currentCapabilities.contains(.watch) { stopWatching() }
                if let selectionName { pendingSelectionName = selectionName }
                updateVisibleRows()
            } catch is CancellationError {
                guard generation == request else { return }
                isListing = false
                pendingListingPublication = false
                listingModel.cancel(listingRequest)
                self.listingRequest = nil
                return
            } catch {
                guard !Task.isCancelled, generation == request else { return }
                isListing = false
                pendingListingPublication = false
                listingModel.cancel(listingRequest)
                self.listingRequest = nil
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

@MainActor
private final class CommanderPaneCollectionView: NSCollectionView {
    var mode: PaneViewMode = .full
    var onActivate: (() -> Void)?
    var onForwardKey: ((NSEvent) -> Void)?
    override var acceptsFirstResponder: Bool { true }


    override func mouseDown(with event: NSEvent) {
        onActivate?()
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        onActivate?()
        let isArrow = AppKitKeyBindingAdapter.binding(for: event, scope: .pane).map {
            if case .arrow = $0.key { true } else { false }
        } ?? false
        if mode == .thumbnails, isArrow {
            super.keyDown(with: event)
        } else if let onForwardKey {
            onForwardKey(event)
        } else {
            super.keyDown(with: event)
        }
    }
}

@MainActor
private final class PaneCollectionViewItem: NSCollectionViewItem {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("pane-entry-collection-item")
    private let stack = NSStackView()
    private let thumbnailImageView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private var paneID = ""
    private var entryName = ""
    var entryID: PaneEntryID?
    private var thumbnailWidthConstraint: NSLayoutConstraint?
    private var thumbnailHeightConstraint: NSLayoutConstraint?

    override func loadView() {
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        thumbnailImageView.imageScaling = .scaleProportionallyDown
        titleLabel.lineBreakMode = .byTruncatingTail
        let width = thumbnailImageView.widthAnchor.constraint(equalToConstant: 96)
        let height = thumbnailImageView.heightAnchor.constraint(equalToConstant: 96)
        NSLayoutConstraint.activate([width, height])
        thumbnailWidthConstraint = width
        thumbnailHeightConstraint = height
        titleLabel.maximumNumberOfLines = 2
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stack.addArrangedSubview(thumbnailImageView)
        stack.addArrangedSubview(titleLabel)
        view = stack
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        entryID = nil
        thumbnailImageView.image = nil
        thumbnailImageView.isHidden = false
    }

    func configure(entry: PaneEntry, mode: PaneViewMode, thumbnailSize: CGFloat, paneID: String) {
        self.entryID = entry.id
        self.paneID = paneID
        entryName = entry.name
        titleLabel.stringValue = entry.name
        stack.orientation = mode == .thumbnails ? .vertical : .horizontal
        stack.alignment = mode == .thumbnails ? .centerX : .centerY
        stack.spacing = mode == .thumbnails ? 6 : 4
        thumbnailImageView.isHidden = mode == .brief
        titleLabel.maximumNumberOfLines = mode == .brief ? 1 : 2
        titleLabel.alignment = mode == .thumbnails ? .center : .left
        titleLabel.setAccessibilityLabel(entry.name)
        thumbnailImageView.setAccessibilityLabel("Icon for \(entry.name)")
        thumbnailImageView.setAccessibilityIdentifier("thumbnail-icon-\(paneID)-\(entry.name)")
        let icon: String
        switch entry.reference {
        case .local:
            icon = entry.isDirectory ? "folder" : "doc"
        case .archive:
            icon = "archivebox"
        case .remote:
            icon = "network"
        }
        thumbnailImageView.image = NSImage(systemSymbolName: icon, accessibilityDescription: "Icon for \(entry.name)")
        thumbnailWidthConstraint?.constant = thumbnailSize
        thumbnailHeightConstraint?.constant = thumbnailSize

        view.setAccessibilityIdentifier("pane-\(paneID)-item-\(entry.name)")
    }

    func showThumbnail(_ image: NSImage, paneID: String) {
        thumbnailImageView.image = image
        thumbnailImageView.setAccessibilityIdentifier("thumbnail-real-\(paneID)-\(entryName)")
    }
}

private struct ThumbnailRequest {
    let id: UUID
    let request: QLThumbnailGenerator.Request
}

private struct BranchViewRoot: Sendable {
    let url: URL
    let relativePrefix: String
}

private struct BranchViewState {
    let selectedOnly: Bool
    let roots: [BranchViewRoot]
    let requestID: UUID
    var entryCount = 0
    var isLoading = true
    var cancelled = false
    var truncated = false
    var inaccessibleDirectories: [URL] = []
}

private struct BranchViewCompletion: Sendable {
    let entryCount: Int
    let truncated: Bool
    let inaccessibleDirectories: [URL]
}

private struct PaneEntryStatistics: Sendable {
    var entryCount = 0
    var fileCount = 0
    var folderCount = 0
    var totalSize: Int64 = 0

    init(entries: [PaneEntry] = [], recursiveSizes: [PaneEntryID: Int64] = [:]) {
        for entry in entries { add(entry, recursiveSize: recursiveSizes[entry.id] ?? 0) }
    }

    mutating func add(_ entry: PaneEntry, recursiveSize: Int64) {
        guard entry.name != ".." else { return }
        entryCount += 1
        if entry.isDirectory {
            folderCount += 1
            totalSize = saturatedAdd(totalSize, recursiveSize)
        } else {
            fileCount += 1
            totalSize = saturatedAdd(totalSize, Int64(clamping: entry.size ?? 0))
        }
    }

    mutating func remove(_ entry: PaneEntry, recursiveSize: Int64) {
        guard entry.name != ".." else { return }
        entryCount = max(0, entryCount - 1)
        if entry.isDirectory {
            folderCount = max(0, folderCount - 1)
            totalSize = max(0, totalSize - recursiveSize)
        } else {
            fileCount = max(0, fileCount - 1)
            totalSize = max(0, totalSize - Int64(clamping: entry.size ?? 0))
        }
    }

    private func saturatedAdd(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let (result, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? Int64.max : result
    }
}

private struct VisibleRowsInput: Sendable {
    let sourceEntries: [PaneEntry]
    let showHiddenFiles: Bool
    let showOnlySelected: Bool
    let selectedIDs: Set<PaneEntryID>
    let query: String
    let sort: DirectorySort
    let locale: Locale
    let recursiveSizes: [PaneEntryID: Int64]
    let metadataSortValues: [PaneEntryID: String]
    let directoriesFirst: Bool
    let sortCaseSensitive: Bool
    let preserveInputOrder: Bool
}

private struct PreparedVisibleRows: Sendable {
    let entries: [PaneEntry]
    let statistics: PaneEntryStatistics
}

private func metadataSortColumn(_ sort: DirectorySort) -> PaneColumn? {
    switch sort.column {
    case .name, .extension, .size, .date, .attributes: nil
    default: PaneColumn(rawValue: sort.column.rawValue)
    }
}
private func prepareVisibleRows(_ input: VisibleRowsInput) -> PreparedVisibleRows {
    var entries: [PaneEntry] = []
    entries.reserveCapacity(input.sourceEntries.count)
    for entry in input.sourceEntries {
        if Task.isCancelled { return PreparedVisibleRows(entries: [], statistics: PaneEntryStatistics()) }
        guard (input.showHiddenFiles || !entry.name.hasPrefix(".")),
              (!input.showOnlySelected || input.selectedIDs.contains(entry.id)),
              (input.query.isEmpty || entry.name.range(of: input.query, options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX")) != nil) else { continue }
        entries.append(entry)
    }
    if !input.preserveInputOrder {
        if input.sort.column == .extension {
            var decorated = entries.map { ($0, ($0.name as NSString).pathExtension) }
            decorated.sort {
                comparePaneEntries($0.0, $1.0, sort: input.sort, locale: input.locale,
                                   directoriesFirst: input.directoriesFirst, caseSensitive: input.sortCaseSensitive,
                                   leftExtension: $0.1, rightExtension: $1.1)
            }
            entries = decorated.map(\.0)
        } else {
            entries.sort {
                comparePaneEntries($0, $1, sort: input.sort, locale: input.locale,
                                   directoriesFirst: input.directoriesFirst, caseSensitive: input.sortCaseSensitive,
                                   leftSortValue: input.metadataSortValues[$0.id], rightSortValue: input.metadataSortValues[$1.id])
            }
        }
    }
    return PreparedVisibleRows(entries: entries,
                              statistics: PaneEntryStatistics(entries: entries, recursiveSizes: input.recursiveSizes))
}

private func comparePaneEntries(_ lhs: PaneEntry, _ rhs: PaneEntry, sort: DirectorySort,
                                locale: Locale, directoriesFirst: Bool, caseSensitive: Bool,
                                leftExtension: String? = nil, rightExtension: String? = nil,
                                leftSortValue: String? = nil, rightSortValue: String? = nil) -> Bool {
    if directoriesFirst && lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
    if metadataSortColumn(sort) != nil {
        switch (leftSortValue, rightSortValue) {
        case (nil, nil): return lhs.name < rhs.name
        case (nil, _?): return false
        case (_?, nil): return true
        default: break
        }
    }
    let options: String.CompareOptions = caseSensitive ? [.numeric] : [.caseInsensitive, .numeric]
    let comparison: ComparisonResult
    switch sort.column {
    case .name:
        comparison = lhs.name.compare(rhs.name, options: options, locale: locale)
    case .extension:
        comparison = (leftExtension ?? "").compare(rightExtension ?? "", options: options, locale: locale)
    case .size:
        let left = lhs.size ?? 0, right = rhs.size ?? 0
        comparison = left == right ? .orderedSame : (left < right ? .orderedAscending : .orderedDescending)
    case .date:
        let left = lhs.modifiedAt ?? .distantPast, right = rhs.modifiedAt ?? .distantPast
        comparison = left == right ? .orderedSame : (left < right ? .orderedAscending : .orderedDescending)
    case .attributes:
        comparison = (lhs.attributes ?? "").compare(rhs.attributes ?? "", options: caseSensitive ? [] : [.caseInsensitive], locale: locale)
    default:
        comparison = (leftSortValue ?? "").compare(rightSortValue ?? "", options: options, locale: locale)
    }
    if comparison == .orderedSame {
        return lhs.name < rhs.name
    }
    return sort.ascending ? comparison == .orderedAscending : comparison == .orderedDescending
}

private func pngData(from image: CGImage) -> Data? {
    let mutableData = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(
        mutableData,
        UTType.png.identifier as CFString,
        1,
        nil
    ) else { return nil }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return mutableData as Data
}

private struct PaneMetadataResult: Sendable {
    let key: LocalMetadataCacheKey
    let values: [PaneColumn: String]
}

private func loadPaneMetadata(url: URL, columns: Set<PaneColumn>) -> PaneMetadataResult {
    let path = url.standardizedFileURL.path
    let attributes = try? FileManager.default.attributesOfItem(atPath: path)
    var fileStat = stat()
    _ = lstat(path, &fileStat)
    let modificationTime = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970
        ?? TimeInterval(fileStat.st_mtimespec.tv_sec) + TimeInterval(fileStat.st_mtimespec.tv_nsec) / 1_000_000_000
    let key = LocalMetadataCacheKey(path: path, inode: UInt64(fileStat.st_ino), modificationTime: modificationTime)
    if Task.isCancelled { return PaneMetadataResult(key: key, values: [:]) }
    let inICloudDrive = UbiquitousContainerPath.isInside(path: path, homeDirectory: NSHomeDirectory())
    var resourceKeys: Set<URLResourceKey> = []
    if columns.contains(.created) { resourceKeys.insert(.creationDateKey) }
    if columns.contains(.accessed) { resourceKeys.insert(.contentAccessDateKey) }
    if columns.contains(.dateAdded) { resourceKeys.insert(.addedToDirectoryDateKey) }
    if columns.contains(.kind) { resourceKeys.insert(.localizedTypeDescriptionKey) }
    if columns.contains(.finderTags) { resourceKeys.insert(.tagNamesKey) }
    if inICloudDrive && columns.contains(.iCloudStatus) {
        resourceKeys.formUnion([.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey,
                                .ubiquitousItemIsDownloadingKey, .ubiquitousItemIsUploadedKey,
                                .ubiquitousItemHasUnresolvedConflictsKey])
    }
    let resources = resourceKeys.isEmpty ? nil : try? url.resourceValues(forKeys: resourceKeys)
    if Task.isCancelled { return PaneMetadataResult(key: key, values: [:]) }
    var values: [PaneColumn: String] = [:]
    if columns.contains(.modified) { values[.modified] = (attributes?[.modificationDate] as? Date).map(metadataDate) ?? "—" }
    if columns.contains(.created) { values[.created] = resources?.creationDate.map(metadataDate) ?? "—" }
    if columns.contains(.accessed) { values[.accessed] = resources?.contentAccessDate.map(metadataDate) ?? "—" }
    if columns.contains(.dateAdded) { values[.dateAdded] = resources?.addedToDirectoryDate.map(metadataDate) ?? "—" }
    if columns.contains(.kind) {
        let kindType: UTType? = fileStat.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
            ? .folder : UTType(filenameExtension: url.pathExtension)
        values[.kind] = kindType?.localizedDescription ?? resources?.localizedTypeDescription ?? "—"
    }
    if columns.contains(.attributes) { values[.attributes] = "" }
    if columns.contains(.permissions) {
        let mode = UInt32(fileStat.st_mode) & 0o7777
        values[.permissions] = String(format: "%04o (%@%@%@%@%@%@%@%@%@)", mode,
                                      mode & 0o400 != 0 ? "r" : "-", mode & 0o200 != 0 ? "w" : "-", mode & 0o100 != 0 ? "x" : "-",
                                      mode & 0o040 != 0 ? "r" : "-", mode & 0o020 != 0 ? "w" : "-", mode & 0o010 != 0 ? "x" : "-",
                                      mode & 0o004 != 0 ? "r" : "-", mode & 0o002 != 0 ? "w" : "-", mode & 0o001 != 0 ? "x" : "-")
    }
    if columns.contains(.owner) { values[.owner] = attributes?[.ownerAccountName] as? String ?? "—" }
    if columns.contains(.group) { values[.group] = attributes?[.groupOwnerAccountName] as? String ?? "—" }
    if columns.contains(.finderTags) {
        let tagNames = resources?.tagNames ?? []
        values[.finderTags] = tagNames.isEmpty ? "—" : tagNames.map { "● \($0)" }.joined(separator: " ")
    }
        if Task.isCancelled { return PaneMetadataResult(key: key, values: [:]) }
    if columns.contains(.dimensions) {
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? Int,
           let height = properties[kCGImagePropertyPixelHeight] as? Int {
            values[.dimensions] = "\(width) × \(height)"
        } else { values[.dimensions] = "—" }
    }
        if Task.isCancelled { return PaneMetadataResult(key: key, values: [:]) }
    if columns.contains(.duration) {
        let duration = metadataDuration(url: url)
        values[.duration] = duration.map { String(format: "%d:%02d", Int($0) / 60, Int($0) % 60) } ?? "—"
    }
        if Task.isCancelled { return PaneMetadataResult(key: key, values: [:]) }
    if columns.contains(.version) {
        let bundle = Bundle(url: url)
        values[.version] = bundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? bundle?.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
    }
    if columns.contains(.itemCount) {
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
           let children = try? FileManager.default.contentsOfDirectory(atPath: path) {
            values[.itemCount] = String(children.count)
        } else { values[.itemCount] = "—" }
    }
    if columns.contains(.iCloudStatus) {
        values[.iCloudStatus] = ubiquitousStatus(resources)
    }
    return PaneMetadataResult(key: key, values: values)
}

private func metadataDate(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.dateStyle = .short
    formatter.timeStyle = .short
    return formatter.string(from: date)
}

private func metadataDuration(url: URL) -> Double? {
    if let item = MDItemCreate(kCFAllocatorDefault, url.path as CFString),
       let value = MDItemCopyAttribute(item, kMDItemDurationSeconds) as? NSNumber,
       value.doubleValue.isFinite {
        return value.doubleValue
    }
    let asset = AVURLAsset(url: url)
    let seconds = asset.duration.seconds
    return seconds.isFinite && seconds > 0 ? seconds : nil
}

private func ubiquitousStatus(_ resources: URLResourceValues?) -> String {
    let downloadingStatus: String?
    switch resources?.ubiquitousItemDownloadingStatus {
    case .current: downloadingStatus = "current"
    case .notDownloaded: downloadingStatus = "notDownloaded"
    case .downloaded: downloadingStatus = "downloaded"
    default: downloadingStatus = nil
    }
    let status = UbiquitousItemStatus.map(
        isUbiquitous: resources?.isUbiquitousItem == true,
        downloadingStatus: downloadingStatus,
        isDownloading: resources?.ubiquitousItemIsDownloading == true,
        isUploaded: resources?.ubiquitousItemIsUploaded ?? true,
        hasUnresolvedConflicts: resources?.ubiquitousItemHasUnresolvedConflicts == true)
    return switch status {
    case .notUbiquitous: "—"
    case .notDownloaded: "Not downloaded"
    case .downloading: "Downloading"
    case .downloaded: "Downloaded"
    case .uploading: "Uploading"
    case .conflict: "Conflict"
    }
}
