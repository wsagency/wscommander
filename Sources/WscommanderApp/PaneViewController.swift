import Darwin
import AppKit
import WscommanderCore
import QuickLookUI
import QuickLookThumbnailing
import ImageIO
import UniformTypeIdentifiers
import os

@MainActor
final class PaneViewController: NSViewController, NSCollectionViewDataSource, NSCollectionViewDelegate, NSTextFieldDelegate, NSSearchFieldDelegate, NSMenuDelegate, @preconcurrency QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    var router: PaneLocationRouter
    var applicationLauncher: any ExternalApplicationLaunching
    private var sourceEntries: [PaneEntry] = []
    private var visibleEntries: [PaneEntry] = []
    private var visibleStatistics = PaneEntryStatistics()
    private var selectedStatistics = PaneEntryStatistics()
    private var trackedSelectedRows = IndexSet()
    private var visibleRowsRequestID = UUID()
    private var visibleRowsTask: Task<PaneVisibleRowsResult, Never>?
    private let volumeStatusAdapter = PaneVolumeStatusAdapter()
    private var listingModel: PaneListingModel!
    private var listingRequest: PaneListingRequest?
    private var isListing = false
    private var pendingListingPublication = false
    private var listingObservers: [UUID: (PaneListingSnapshot) -> Void] = [:]
    private var listingTask: Task<Void, Never>?
    private var recursiveSizeTask: Task<Void, Never>?
    private var recursiveSizes: [PaneEntryID: Int64] = [:]
    private var metadataLoader: PaneMetadataLoader!
    private var selectionModel = PaneSelectionModel()
    private var selectedIDs: Set<PaneEntryID> {
        get { selectionModel.selectedIDs }
        set { selectionModel.replaceSelection(with: newValue) }
    }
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
    private let fullPresentation = FullPanePresentationAdapter()
    private var table: CommanderTableView { fullPresentation.tableView }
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
    private var scrollView: NSScrollView { fullPresentation.scrollView }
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
    private var panelSettings = PanelSettings()
    private var quickSearchMode = QuickSearchMode.typeToFilter
    private func displayBytes(_ value: Int64) -> String {
        PaneStatusModel.formatSize(value, format: panelSettings.sizeFormat)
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
    var onDropEntries: (([PaneEntryReference], PaneLocation, Bool) -> Void)?
    var onOpenInNewTab: ((PaneLocation, Bool) -> Void)?
    var onViewModeChanged: (() -> Void)?
    var onCursorChanged: (() -> Void)?
    var onSortChanged: (() -> Void)?
    var onReconnectRemote: ((String) -> Void)?
    func setTableNextFocusView(_ view: NSView?) {
        fullPresentation.setNextFocusView(view)
        collectionView.nextKeyView = view
    }
    var focusView: NSView { usesCollectionPresentation ? collectionView : fullPresentation.focusView }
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
        volumeStatusAdapter.onChange = { [weak self] in self?.updateStatus() }
        fullPresentation.onColumnsChanged = { [weak self] columns in
            guard let self else { return }
            if self.paneID == "left" { self.panelSettings.leftColumns = columns }
            else { self.panelSettings.rightColumns = columns }
            self.onColumnsChanged?(columns)
        }
        fullPresentation.onSort = { [weak self] column in
            guard let self else { return }
            self.sort = self.sort.toggled(for: column)
        }
        fullPresentation.onSelectionChanged = { [weak self] indexes in self?.tableSelectionDidChange(indexes) }
        fullPresentation.onWriteRows = { [weak self] indexes, pasteboard in
            guard let self else { return false }
            return self.tableView(self.table, writeRowsWith: indexes, to: pasteboard)
        }
        fullPresentation.onValidateDrop = { [weak self] info, row, operation in
            guard let self else { return [] }
            return self.tableView(self.table, validateDrop: info, proposedRow: row, proposedDropOperation: operation)
        }
        fullPresentation.onAcceptDrop = { [weak self] info, row, operation in
            guard let self else { return false }
            return self.tableView(self.table, acceptDrop: info, row: row, dropOperation: operation)
        }
        tabs.restoreRecentLocations(recents)
        listingModel = PaneListingModel(navigation: tabs.activeNavigation)
        metadataLoader = PaneMetadataLoader()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func applySettings(panels: PanelSettings, quickSearchMode: QuickSearchMode) {
        panelSettings = panels
        self.quickSearchMode = quickSearchMode
        guard isViewLoaded else { return }
        updatePresentation()
        updateVisibleRows()
    }
    private func rowHeight(for density: RowDensity) -> CGFloat {
        switch density {
        case .compact: 18
        case .regular: 20
        case .comfortable: 24
        }
    }
    private func presentationSnapshot() -> PanePresentationSnapshot {
        PanePresentationSnapshot(paneID: paneID, location: navigation.location,
                                 entries: visibleEntries, selectedIDs: selectedIDs,
                                 cursorID: selectionModel.cursorID,
                                 recursiveSizes: recursiveSizes, branchPaths: branchPaths,
                                 cutEntryIDs: cutEntryIDs, settings: panelSettings,
                                 isBranchView: branchState != nil,
                                 rowHeight: rowHeight(for: panelSettings.rowDensity),
                                 metadataValue: { [weak self] entry, column in
                                     self?.metadataValue(for: entry, column: column) ?? "?"
                                 })
    }
    private func refreshFullPresentation() {
        fullPresentation.render(presentationSnapshot())
    }
    private func configureTableColumns() {
        guard isViewLoaded else { return }
        refreshFullPresentation()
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
        fullPresentation.render(presentationSnapshot())
        let useCollection = usesCollectionPresentation
        scrollView.isHidden = useCollection
        collectionScrollView.isHidden = !useCollection
        thumbnailControls.isHidden = !useCollection || tabs.activeViewMode != .thumbnails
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
        refreshFullPresentation()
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
        guard isViewLoaded else { return }
        fullPresentation.updateResponsiveColumns(windowWidth: view.window?.frame.width ?? .greatestFiniteMagnitude)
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
        fullPresentation.sortByClickedColumn(tableColumn)
    }

    private func metadataValue(for entry: PaneEntry, column: PaneColumn) -> String {
        let columns = Set(panelSettings.columns(forPaneID: paneID)).subtracting([.name, .extension, .size, .modified])
        return metadataLoader.value(
            for: entry,
            column: column,
            columns: columns,
            generation: generation,
            currentGeneration: { [weak self] in self?.generation ?? UUID() },
            visibleEntryIDs: { [weak self] in self?.visibleTableEntryIDs() ?? [] },
            didLoad: { [weak self] id, values in
                guard let self, let row = self.visibleEntries.firstIndex(where: { $0.id == id }) else { return }
                if let sortColumn = PaneVisibleRows.metadataSortColumn(for: self.sort),
                   values[sortColumn] != nil {
                    self.updateVisibleRows()
                } else {
                    self.table.reloadData(forRowIndexes: IndexSet(integer: row),
                                          columnIndexes: IndexSet(integersIn: 0..<self.table.numberOfColumns))
                }
            }
        )
    }

    private func visibleTableEntryIDs() -> Set<PaneEntryID>? {
        guard !table.isHidden, table.numberOfRows > 0 else { return nil }
        let visibleRows = table.rows(in: table.visibleRect)
        guard visibleRows.location >= 0, visibleRows.length > 0 else { return nil }
        let lower = min(visibleRows.location, visibleEntries.count)
        let upper = min(visibleRows.location + visibleRows.length, visibleEntries.count)
        return Set(visibleEntries[lower..<max(lower, upper)].map(\.id))
    }

    @objc private func visibleTableRowsDidChange(_ notification: Notification) {
        guard let visibleEntryIDs = visibleTableEntryIDs() else { return }
        metadataLoader.cancelOffscreenEntries(visibleEntryIDs)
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
    private func tableSelectionDidChange(_ indexes: IndexSet) {
        guard !isUpdatingVisibleRows, !isUpdatingCollectionSelection else { return }
        let cursorIndex = indexes.last ?? -1
        selectionModel.setCursor(visibleEntries.indices.contains(cursorIndex) ? visibleEntries[cursorIndex].id : nil)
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
        refreshFullPresentation()
        collectionView.reloadData()
    }

    func clearCutEntries() {
        cutEntryIDs.removeAll()
        refreshFullPresentation()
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
        metadataLoader.invalidateRequests()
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
        refreshFullPresentation()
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
        if let column = PaneVisibleRows.metadataSortColumn(for: sort) {
            sortValues = metadataLoader.sortValues(for: column)
        } else {
            sortValues = [:]
        }
        let input = PaneVisibleRowsInput(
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
        if branchState == nil && (sourceEntries.count >= 1_000 || PaneVisibleRows.metadataSortColumn(for: sort) != nil) {
            let task = Task.detached(priority: .userInitiated) { PaneVisibleRows.prepare(input) }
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
        installVisibleRows(PaneVisibleRows.prepare(input), requestID: requestID)
    }

    private func installVisibleRows(_ prepared: PaneVisibleRowsResult, requestID: UUID) {
        guard visibleRowsRequestID == requestID, !isUpdatingVisibleRows else { return }
        isUpdatingVisibleRows = true
        defer { isUpdatingVisibleRows = false }
        visibleEntries = prepared.entries
        visibleStatistics = prepared.statistics
        if branchState == nil, let parent = parentEntry() { visibleEntries.insert(parent, at: 0) }
        if branchState != nil { visibleStatistics = PaneEntryStatistics(entries: visibleEntries) }
        if usesCollectionPresentation { cancelThumbnailRequests() }
        refreshFullPresentation()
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
        volumeStatusAdapter.refresh(for: location ?? navigation.location,
                                    activeLocation: navigation.location,
                                    force: force)
    }
    func updateStatus() {
        let branch = branchState.map {
            PaneBranchStatus(selectedOnly: $0.selectedOnly, entryCount: $0.entryCount,
                             isLoading: $0.isLoading, cancelled: $0.cancelled,
                             truncated: $0.truncated,
                             inaccessiblePaths: $0.inaccessibleDirectories.map(\.path))
        }
        let summary = PaneStatusModel.summary(visible: visibleStatistics, selected: selectedStatistics,
                                              location: navigation.location,
                                              connectionMessage: connectionState.message,
                                              sizeFormat: panelSettings.sizeFormat,
                                              capacityText: volumeStatusAdapter.capacityText(sizeFormat: panelSettings.sizeFormat),
                                              showOnlySelected: showOnlySelected,
                                              watcherWarning: watcherWarning, branch: branch)
        status.stringValue = summary.text
        status.toolTip = summary.toolTip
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
        metadataLoader.invalidateRequests()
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

