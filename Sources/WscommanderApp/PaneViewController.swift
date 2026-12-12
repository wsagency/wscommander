import AppKit
import WscommanderCore
import os

@MainActor
final class PaneViewController: NSViewController, NSTextFieldDelegate, NSSearchFieldDelegate {
    private struct PendingSelection {
        let id = UUID()
        enum Target {
            case name(String)
            case entry(PaneEntryID)

            func matches(_ entry: PaneEntry) -> Bool {
                switch self {
                case .name(let name): entry.name == name
                case .entry(let id): entry.id == id
                }
            }
        }
        let target: Target
        let origin: PaneViewChangeOrigin
    }

    var router: PaneLocationRouter
    var applicationLauncher: any ExternalApplicationLaunching
    private var sourceEntries: [PaneEntry] = []
    private var visibleEntries: [PaneEntry] = []
    private var displayedLocation: PaneLocation?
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
    private var displayedRecursiveSizes: [PaneEntryID: Int64] = [:]
    private var calculatingRecursiveSizeIDs: Set<PaneEntryID> = []
    private var displayedCalculatingRecursiveSizeIDs: Set<PaneEntryID> = []
    private var recursiveSizeProgress: [PaneEntryID: Int64] = [:]
    var isCalculatingRecursiveSizes: Bool { !calculatingRecursiveSizeIDs.isEmpty }
    var recursiveSizeMeasurer: @Sendable (URL, () -> Bool, @escaping @Sendable (Int64) -> Void) -> Int64? = { url, isCancelled, onProgress in
        DirectorySizeCalculator.recursiveSize(
            of: url,
            isCancelled: isCancelled,
            progressIntervalNanoseconds: 150_000_000,
            onProgress: onProgress
        )
    }
    private var metadataLoader: PaneMetadataLoader!
    private var selectionModel = PaneSelectionModel()
    private var selectedIDs: Set<PaneEntryID> {
        get { selectionModel.selectedIDs }
        set { selectionModel.replaceSelection(with: newValue) }
    }
    private var pendingSelection: PendingSelection?
    /// The origin of the most recent listing or row update.
    private var pendingChangeOrigin: PaneViewChangeOrigin?
    /// Who moved this pane's cursor last, for the preview that follows it (`PreviewProvenance`).
    private(set) var previewProvenance = PreviewProvenance()
    private let directoryWatcher: any DirectoryWatching = FSEventsDirectoryWatcher()
    private var recursiveSizeRequest = UUID()
    private var watchState = DirectoryWatchState()
    private var watchToken: DirectoryWatchToken?
    private var watchSession: DirectoryWatchSession?
    private var watchTask: Task<Void, Never>?
    private var watchRefreshTask: Task<Void, Never>?
    private var watchRefreshToken: DirectoryWatchToken?
    private var watcherWarning: String?
    private var restoreTracker: PaneRestoreTracker
    private var restoreNotice: String?
    /// The last listing's failure; the status keeps showing it, across capacity and selection updates, until the next listing starts.
    private var listingError: String?
    private var generation = UUID()
    private var connectionState: PaneConnectionState = .notApplicable
    private var promptRemoteOnListing = false
    var currentCapabilities: PaneCapabilities = []
    private let paneID: String
    private let pathField = NSTextField()
    private let filterField = NSSearchField()
    private let fullPresentation = FullPanePresentationAdapter()
    private var table: CommanderTableView { fullPresentation.tableView }
    private let collectionPresentation = CollectionPanePresentationAdapter()
    private var collectionScrollView: NSScrollView { collectionPresentation.scrollView }
    private let contentHost = NSView()
    private var thumbnailControls: NSStackView { collectionPresentation.thumbnailControls }
    private var branchViewAdapter: PaneBranchViewAdapter!
    private var searchResultsByTab: [UUID: SearchPaneResults] = [:]
    private var searchResults: SearchPaneResults? { searchResultsByTab[tabs.activeID] }
    private var searchPaths: [PaneEntryID: String] = [:]
    private let exitSearchButton = NSButton(title: String(localized: "Exit Search"), target: nil, action: nil)
    var isShowingSearchResults: Bool { searchResults != nil }
    private var usesFlatTable: Bool { isShowingSearchResults || branchViewAdapter.isActive }
    private let dragDropAdapter = PaneDragDropAdapter()
    private let quickLookAdapter = PaneQuickLookPreviewAdapter()
    private(set) lazy var contextMenuController = PaneContextMenuController { [weak self] in
        self?.applicationLauncher ?? WorkspaceApplicationLauncher()
    }
    private var locationMenuAdapter: PaneLocationMenuAdapter!
    private let pathAutocomplete = PathAutocompletePopupController()
    private var tabStripAdapter: PaneTabStripAdapter!
    private var tabStripWidthConstraint: NSLayoutConstraint?
    private var thumbnailControlsWidthConstraint: NSLayoutConstraint?
    private var isUpdatingCollectionSelection = false
    private var dragMarkTargetState = true
    private var dragSessionBaseMarks: Set<PaneEntryID> = []
    private var dragSessionRestoreMarks: Set<PaneEntryID> = []
    private var dragSessionStartRow: Int = -1
    private var dragSessionPreviousCursorID: PaneEntryID?
    private var shiftAnchorID: PaneEntryID?
    private var shiftSessionBaseMarks: Set<PaneEntryID>?
    private var dragSessionPreviousShiftAnchorID: PaneEntryID?
    private var dragSessionPreviousShiftBaseMarks: Set<PaneEntryID>?
    private let status = NSTextField(labelWithString: "")
    private let fullDiskAccessButton = NSButton(frame: .zero)
    private var showsFullDiskAccessPrompt = false
    private let transferPauseButton = NSButton(frame: .zero)
    private let transferCancelButton = NSButton(frame: .zero)
    var onOpenFullDiskAccessSettings: (() -> Void)?
    var fullDiskAccessStatusProvider: () -> FullDiskAccessStatus = { FullDiskAccessInspector.checkStatus() }
    private var scrollView: NSScrollView { fullPresentation.scrollView }
    private var isActive = false
    private var showOnlySelected = false
    private var cutEntryIDs: Set<PaneEntryID> = []
    private var isUpdatingVisibleRows = false
    private var panelSettings = PanelSettings()
    private var columnLayouts = PaneColumnLayouts()
    private var cachedMountedVolumes: [MountedVolume] = []
    private var cachedLocalVolumeNames: [URL: String] = [:]
    private var quickSearchMode = QuickSearchMode.typeToFilter
    private let signposter = OSSignposter(subsystem: "com.wscommander.app", category: "Directory Listing")

    var tabs: PaneTabs
    var navigation: PaneNavigation {
        get { tabs.activeNavigation }
        set {
            tabs.activeNavigation = newValue
            listingModel?.setNavigation(newValue)
        }
    }
    var listingSnapshot: PaneListingSnapshot { listingModel.snapshot }
    /// Changes when a location or tab is requested, including a request that eventually fails.
    private(set) var navigationRequestID = UUID()
    var isListingInProgress: Bool { isListing }
    var hasPendingLocationChange: Bool {
        guard let listingRequest else { return false }
        return listingRequest.destination != navigation.location
    }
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
    var viewMode: PaneViewMode { isShowingSearchResults ? .full : tabs.activeViewMode }
    var isBranchViewActive: Bool { branchViewAdapter.isActive }
    var isSelectedBranchViewActive: Bool { branchViewAdapter.isSelectedOnly }
    var isShowingOnlySelected: Bool { showOnlySelected }
    var canCancelBranchListing: Bool { branchViewAdapter.isLoading }
    var canShowBranchView: Bool { if case .local = navigation.location { !isShowingSearchResults } else { false } }
    var canShowSelectedBranchView: Bool {
        canShowBranchView && selectedEntries.contains { $0.isDirectory && $0.name != ".." }
    }
    var cursorEntry: PaneEntry? {
        let index = currentCursorIndex
        return visibleEntries.indices.contains(index) ? visibleEntries[index] : nil
    }
    var showHiddenFiles: Bool
    var onSwitchPane: (() -> Void)?
    var onActivate: (() -> Void)?
    var onOpenNetworkVolumes: (() -> Void)?
    var onConnectNetworkServer: ((URL) -> Void)?
    var recentNetworkServersProvider: (() -> [NetworkServerAddress])?
    var onRouteCommand: ((NSEvent) -> Bool)?
    var onNavigationChanged: (() -> Void)?
    var onColumnLayoutEdit: ((SettingsMutation) -> Bool)?
    var onDropEntries: (([PaneEntryReference], PaneLocation, Bool, SearchSourcePins) -> Void)?
    var onOpenInNewTab: ((PaneLocation, Bool) -> Void)?
    var onViewModeChanged: (() -> Void)?
    var onCursorChanged: (() -> Void)?

    /// A refresh or row rebuild can carry an in-flight request's navigation forward.
    private var pendingAutomationOrigin: PaneViewChangeOrigin? {
        guard pendingChangeOrigin == .automation, isListing || visibleRowsTask != nil else { return nil }
        return .automation
    }
    /// Records who changed the cursor, the selection, or the location, before the app is told.
    private func cursorChanged(origin: PaneViewChangeOrigin? = nil) {
        previewProvenance.record(ViewChangeTurn.origin(ofPendingWork: origin))
        onCursorChanged?()
    }
    private func navigationChanged(origin: PaneViewChangeOrigin? = nil) {
        previewProvenance.record(ViewChangeTurn.origin(ofPendingWork: origin))
        onNavigationChanged?()
    }
    /// The user asked for the preview: what is under the cursor now is theirs to see.
    func userRequestedPreview() { previewProvenance.resumePreview() }
    var onSortChanged: (() -> Void)?
    var onTogglePaneTransfers: (() -> Void)?
    var onCancelPaneTransfers: (() -> Void)?
    var onReconnectRemote: ((String) -> Void)?
    func setTableNextFocusView(_ view: NSView?) {
        fullPresentation.setNextFocusView(view)
        collectionPresentation.setNextFocusView(view)
    }
    var focusView: NSView { usesCollectionPresentation ? collectionPresentation.focusView : fullPresentation.focusView }
    var onCreateFilePromise: ((PaneEntryReference, String, Bool) -> NSPasteboardWriting?)?

    var selectedEntries: [PaneEntry] {
        selectionModel.effectiveSelectedEntries(in: visibleEntries)
    }
    /// Explicitly marked entries (excluding cursor fallback).
    var markedEntries: [PaneEntry] {
        selectionModel.selectedEntries(in: visibleEntries)
    }
    /// The entries the pane shows, in display order, without the `..` row.
    var displayedEntries: [PaneEntry] { visibleEntries.filter { $0.name != ".." } }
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
        let initialTabs = PaneTabs(locations: tabLocations, activeIndex: activeTabIndex,
                                   home: .local(URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)),
                                   viewModes: tabViewModes)
        self.tabs = initialTabs
        self.sort = sort
        self.showHiddenFiles = showHidden
        self.router = router
        self.applicationLauncher = applicationLauncher ?? WorkspaceApplicationLauncher()
        self.restoreTracker = PaneRestoreTracker(tabIDs: initialTabs.ids)
        super.init(nibName: nil, bundle: nil)
        branchViewAdapter = PaneBranchViewAdapter(paneID: paneID)
        locationMenuAdapter = PaneLocationMenuAdapter(paneID: paneID)
        tabStripAdapter = PaneTabStripAdapter(paneID: paneID)
        branchViewAdapter.onStart = { [weak self] in
            guard let self else { return }
            self.cancelRecursiveSizeCalculation(notifyStatus: false)
            self.recursiveSizes.removeAll()
            self.displayedRecursiveSizes.removeAll()
            listingError = nil
            displayedLocation = nil
            sourceEntries = []
            visibleEntries = []
            visibleStatistics = PaneEntryStatistics()
            selectedStatistics = PaneEntryStatistics()
            trackedSelectedRows = []
            selectedIDs = []
            updatePresentation()
            updateVisibleRows()
        }
        branchViewAdapter.onBatch = { [weak self] entries, _ in
            guard let self else { return }
            self.sourceEntries.append(contentsOf: entries)
            let query = self.filterField.stringValue
            self.visibleEntries.append(contentsOf: entries.filter {
                (self.showHiddenFiles || !$0.name.hasPrefix(".")) &&
                (query.isEmpty || $0.name.range(of: query, options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX")) != nil)
            })
            self.refreshFullPresentation()
            self.updateStatus()
            self.selectPendingEntryIfAvailable()
        }
        branchViewAdapter.onStateChange = { [weak self] in
            guard let self else { return }
            if !branchViewAdapter.isLoading, case .entry = pendingSelection?.target { pendingSelection = nil }
            updateStatus()
        }
        branchViewAdapter.onFailure = { [weak self] error in self?.setStatus(String(localized: "Branch view failed: \(error.localizedDescription)")) }
        locationMenuAdapter.onBeforeOpen = { [weak self] in self?.onActivate?() }
        locationMenuAdapter.onDismissToPane = { [weak self] in self?.focusTable() }
        locationMenuAdapter.onSelectLocation = { [weak self] in
            self?.navigate(.openLocation($0))
            self?.focusTable()
        }
        locationMenuAdapter.onOpenNetworkVolumes = { [weak self] in self?.onOpenNetworkVolumes?() }
        locationMenuAdapter.onConnectNetworkServer = { [weak self] url in self?.onConnectNetworkServer?(url) }
        locationMenuAdapter.recentNetworkServersProvider = { [weak self] in self?.recentNetworkServersProvider?() ?? [] }
        pathAutocomplete.onCommit = { [weak self] item in
            guard let self else { return }
            self.pathField.stringValue = item.displayPath
            self.navigate(.openLocation(.local(item.url)))
            self.focusTable()
        }
        tabStripAdapter.onCreateTab = { [weak self] in self?.createTab() }
        tabStripAdapter.onCloseActiveTab = { [weak self] in self?.closeTab() }
        tabStripAdapter.onSelectTab = { [weak self] in self?.selectTab(at: $0) }
        tabStripAdapter.onCloseTab = { [weak self] in self?.closeTab(at: $0) }
        tabStripAdapter.onReorderTab = { [weak self] in self?.reorderTab(from: $0, to: $1) }
        quickLookAdapter.onEndPreview = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, isActive else { return }
                focusTable()
            }
        }
        dragDropAdapter.setCallbacks(PaneDragDropCallbacks(
            visibleEntries: { [weak self] in self?.visibleEntries ?? [] },
            location: { [weak self] in self?.navigation.location ?? .local(FileManager.default.homeDirectoryForCurrentUser) },
            capabilities: { [weak self] in self?.isShowingSearchResults == true ? [] : self?.currentCapabilities ?? [] },
            childLocation: { [weak self] entry, location in self?.router.childLocation(for: entry, in: location) },
            navigate: { [weak self] location in self?.navigate(.openLocation(location)) },
            onDropEntries: { [weak self] entries, location, move, pins in self?.onDropEntries?(entries, location, move, pins) },
            onCreateFilePromise: { [weak self] reference, name, isDirectory in
                self?.onCreateFilePromise?(reference, name, isDirectory)
            },
            setStatus: { [weak self] message in self?.setStatus(message) }
        ))
        volumeStatusAdapter.onChange = { [weak self] in self?.updateStatus() }
        fullPresentation.onColumnLayoutEdit = { [weak self] edit in
            self?.onColumnLayoutEdit?(edit) ?? false
        }
        fullPresentation.onSort = { [weak self] column in
            guard let self else { return }
            self.sort = self.sort.toggled(for: column)
        }
        fullPresentation.onSelectionChanged = { [weak self] indexes in self?.tableSelectionDidChange(indexes) }
        fullPresentation.onWriteRows = { [weak self] indexes, pasteboard in
            guard let self else { return false }
            return self.dragDropAdapter.writeRows(indexes, to: pasteboard)
        }
        fullPresentation.onValidateDrop = { [weak self] info, row, operation in
            guard let self else { return [] }
            return self.dragDropAdapter.validateDrop(info: info, proposedRow: row, operation: operation)
        }
        fullPresentation.onAcceptDrop = { [weak self] info, row, operation in
            guard let self else { return false }
            return self.dragDropAdapter.acceptDrop(info, row: row, operation: operation)
        }
        collectionPresentation.onSelectionChanged = { [weak self] indexes in
            self?.collectionSelectionDidChange(indexes)
        }
        collectionPresentation.onBeginCommandDrag = { [weak self] row in
            self?.beginCommandOrSpaceDrag(at: row) ?? false
        }
        collectionPresentation.onUpdateCommandDrag = { [weak self] row in
            self?.updateCommandOrSpaceDrag(to: row)
        }
        collectionPresentation.onBeginShiftDrag = { [weak self] row in
            self?.beginShiftDrag(at: row) ?? false
        }
        collectionPresentation.onUpdateShiftDrag = { [weak self] row in
            self?.updateShiftDrag(to: row)
        }
        collectionPresentation.onCancelDragSelection = { [weak self] in
            self?.cancelDragSelection()
        }
        collectionPresentation.onEndDragMark = { [weak self] in
            self?.endDragMark()
        }
        collectionPresentation.onActivate = { [weak self] in self?.onActivate?() }
        fullPresentation.onContextMenu = { [weak self] row in self?.contextMenu(forRow: row) }
        collectionPresentation.onContextMenu = { [weak self] row in self?.contextMenu(forRow: row) }
        contextMenuController.onStatus = { [weak self] in self?.setStatus($0) }
        collectionPresentation.onForwardKey = { [weak self] event in self?.table.keyDown(with: event) }
        collectionPresentation.onForwardKeyUp = { [weak self] event in self?.table.keyUp(with: event) }
        collectionPresentation.onThumbnailSizeChanged = { [weak self] in self?.updatePresentation() }
        tabs.restoreRecentLocations(recents)
        listingModel = PaneListingModel(navigation: tabs.activeNavigation)
        metadataLoader = PaneMetadataLoader()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func applyColumnLayouts(_ layouts: PaneColumnLayouts) {
        columnLayouts = layouts
        if isViewLoaded {
            refreshLocationContext()
            fullPresentation.updateColumnLayouts(layouts)
        }
    }

    func applySettings(panels: PanelSettings, quickSearchMode: QuickSearchMode) {
        let previous = panelSettings
        panelSettings = panels
        self.quickSearchMode = quickSearchMode
        guard isViewLoaded, previous != panels else { return }
        if previous.workspaceAppearance != panels.workspaceAppearance || previous.fontSize != panels.fontSize ||
            previous.uiFontName != panels.uiFontName || previous.uiFontSize != panels.uiFontSize ||
            previous.uiFontWeight != panels.uiFontWeight || previous.uiFontItalic != panels.uiFontItalic {
            updateThemeChrome()
        }
        if previous.directoriesFirst != panels.directoriesFirst || previous.sortCaseSensitive != panels.sortCaseSensitive ||
            previous.columns(forPaneID: paneID) != panels.columns(forPaneID: paneID) {
            updatePresentation()
            updateVisibleRows()
        } else {
            refreshAppearancePreservingSelection()
            if previous.sizeFormat != panels.sizeFormat { updateStatus() }
        }
    }

    private func refreshAppearancePreservingSelection() {
        let cursor = currentCursorIndex
        let wasVisible = cursor >= 0 && (usesCollectionPresentation
            ? collectionPresentation.isItemVisible(at: cursor) : table.visibleRect.intersects(table.rect(ofRow: cursor)))
        let snapshot = presentationSnapshot()
        if usesCollectionPresentation {
            collectionPresentation.render(snapshot)
        } else {
            fullPresentation.render(snapshot)
        }
        syncPresentationSelectionAndCursor(scrollTo: wasVisible ? cursor : nil)
    }

    private func updateThemeChrome() {
        let appearance = panelSettings.workspaceAppearance
        let native = appearance.theme.usesNativeStyle
        let uiTypography = UITypography(panelSettings)
        (view as? PaneRootView)?.workspaceAppearance = appearance
        pathField.font = uiTypography.regular
        locationMenuAdapter.control.font = uiTypography.medium
        filterField.font = uiTypography.regular
        status.font = uiTypography.small
        headerHeightConstraint?.constant = max(native ? 36 : 28, pathField.intrinsicContentSize.height + 6)
        filterWidthConstraint?.constant = filterWidth
        status.textColor = appearance.palette.statusText
        tabStripAdapter.applyTheme(appearance.theme)
    }

    private var headerHeightConstraint: NSLayoutConstraint?
    private var filterWidthConstraint: NSLayoutConstraint?
    private var filterWidth: CGFloat {
        isShowingSearchResults ? 100 : (panelSettings.workspaceAppearance.theme.usesNativeStyle ? 130 : 180)
    }

    private func rowHeight(for density: RowDensity) -> CGFloat {
        let base: CGFloat
        switch density {
        case .compact: base = 18
        case .regular: base = 20
        case .comfortable: base = 24
        }
        // A compact row reserves two points for padding. Keep the density differences for taller fonts.
        let extraFontHeight = max(0, PaneTypography(panelSettings).lineHeight + 2 - 18)
        let nativePadding: CGFloat = panelSettings.theme.usesNativeStyle ? 3 : 0
        return base + extraFontHeight + nativePadding
    }
    private func refreshLocationContext() {
        let volumes = NetworkVolumeMounter.mountedVolumes()
        cachedMountedVolumes = volumes
        var names: [URL: String] = [:]
        for volume in volumes where volume.isLocal {
            let root = volume.url.standardizedFileURL
            if let value = try? root.resourceValues(forKeys: [.volumeNameKey]).volumeName, !value.isEmpty {
                names[root] = value
            }
        }
        cachedLocalVolumeNames = names
    }

    private func locationDisplay(for entry: PaneEntry) -> PaneEntryLocationDisplay {
        let remoteProfile: RemoteConnectionProfile?
        if case .remote(let profileID, _) = entry.reference {
            remoteProfile = router.remote.profile(profileID: profileID)
        } else {
            remoteProfile = nil
        }
        return PaneEntryLocationFormatter.format(
            entry: entry,
            paneLocation: navigation.location,
            mountedVolumes: cachedMountedVolumes,
            localVolumeNames: cachedLocalVolumeNames,
            remoteProfile: remoteProfile,
            homeDirectory: NSHomeDirectory()
        )
    }

    private func presentationSnapshot() -> PanePresentationSnapshot {
        refreshLocationContext()
        return PanePresentationSnapshot(paneID: paneID, location: navigation.location,
                                        entries: visibleEntries, selectedIDs: selectedIDs,
                                        cursorID: selectionModel.cursorID,
                                        recursiveSizes: recursiveSizes,
                                        calculatingRecursiveSizeIDs: calculatingRecursiveSizeIDs,
                                        recursiveSizeProgress: recursiveSizeProgress,
                                        branchPaths: isShowingSearchResults ? searchPaths : branchViewAdapter.paths,
                                        cutEntryIDs: cutEntryIDs, settings: panelSettings,
                                        mode: viewMode,
                                        isBranchView: branchViewAdapter.isActive,
                                        isSearchResults: isShowingSearchResults,
                                        rowHeight: rowHeight(for: panelSettings.rowDensity),
                                        columnLayouts: columnLayouts,
                                        metadataValue: { [weak self] entry, column in
                                            self?.metadataValue(for: entry, column: column) ?? "?"
                                        },
                                        locationValue: { [weak self] entry in
                                            self?.locationDisplay(for: entry) ?? PaneEntryLocationDisplay(text: "", toolTip: nil)
                                        })
    }
    private func refreshFullPresentation() {
        fullPresentation.render(presentationSnapshot())
    }
    private func refreshCollectionPresentation() {
        collectionPresentation.render(presentationSnapshot())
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
        root.wantsLayer = true
        root.onEffectiveAppearanceChanged = { [weak self] in
            self?.table.headerView?.needsDisplay = true
            self?.table.headerView?.displayIfNeeded()
        }
        let header = NSStackView()
        header.orientation = .horizontal
        header.spacing = 6
        pathField.setAccessibilityIdentifier("pane-\(paneID)-path")
        pathField.setAccessibilityLabel(String(localized: "Pane path"))
        pathField.setAccessibilityHelp(String(localized: "Enter a folder path and press Return"))
        pathField.cell?.lineBreakMode = .byTruncatingHead
        pathField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        pathField.setContentCompressionResistancePriority(.fittingSizeCompression, for: .horizontal)
        pathField.delegate = self
        pathField.target = self
        pathField.action = #selector(commitPath(_:))
        filterField.placeholderString = String(localized: "Filter")
        filterField.setAccessibilityLabel(String(localized: "Filter"))
        filterField.setAccessibilityHelp(String(localized: "Filter the current pane's items"))
        filterField.sendsSearchStringImmediately = true
        filterField.delegate = self
        filterField.target = self
        filterField.action = #selector(filterChanged(_:))
        let controls = [locationMenuAdapter.control, pathField, filterField, branchViewAdapter.cancelButton]
        controls.forEach { $0.controlSize = .regular }
        locationMenuAdapter.control.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        locationMenuAdapter.control.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        let filterWidth = filterField.widthAnchor.constraint(equalToConstant: 180)
        filterWidthConstraint = filterWidth
        filterWidth.isActive = true
        header.addArrangedSubview(locationMenuAdapter.control)
        header.addArrangedSubview(pathField)
        header.addArrangedSubview(filterField)
        header.addArrangedSubview(branchViewAdapter.cancelButton)
        exitSearchButton.target = self
        exitSearchButton.action = #selector(exitSearch)
        exitSearchButton.setAccessibilityIdentifier("pane-\(paneID)-exit-search")
        exitSearchButton.setAccessibilityLabel(exitSearchButton.title)
        exitSearchButton.isHidden = true
        header.addArrangedSubview(exitSearchButton)
        table.onSwitchPane = { [weak self] in self?.onSwitchPane?() }
        status.setAccessibilityIdentifier("pane-\(paneID)-status")
        status.setAccessibilityLabel(String(localized: "Pane status"))
        fullDiskAccessButton.bezelStyle = .inline
        fullDiskAccessButton.controlSize = .small
        fullDiskAccessButton.title = String(localized: "Grant Full Disk Access…", comment: "Button shown in pane status bar when a local folder listing is denied by macOS permissions.")
        fullDiskAccessButton.image = NSImage(systemSymbolName: "lock.shield", accessibilityDescription: nil)
        fullDiskAccessButton.imagePosition = .imageLeading
        fullDiskAccessButton.isHidden = true
        fullDiskAccessButton.setAccessibilityIdentifier("pane-\(paneID)-grant-fda")
        fullDiskAccessButton.toolTip = String(localized: "Open macOS Privacy & Security settings to grant Full Disk Access", comment: "Tooltip for pane Full Disk Access button.")
        fullDiskAccessButton.target = self
        fullDiskAccessButton.action = #selector(openFullDiskAccessSettings(_:))
        fullDiskAccessButton.setContentHuggingPriority(.required, for: .horizontal)
        fullDiskAccessButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        transferPauseButton.bezelStyle = .inline
        transferPauseButton.isBordered = false
        transferPauseButton.controlSize = .small
        transferPauseButton.setAccessibilityIdentifier("pane-\(paneID)-transfer-pause")
        transferPauseButton.target = self
        transferPauseButton.action = #selector(togglePaneTransfers(_:))
        transferCancelButton.bezelStyle = .inline
        transferCancelButton.isBordered = false
        transferCancelButton.controlSize = .small
        transferCancelButton.setAccessibilityIdentifier("pane-\(paneID)-transfer-cancel")
        transferCancelButton.target = self
        transferCancelButton.action = #selector(cancelPaneTransfers(_:))
        let statusRow = NSStackView(views: [status, fullDiskAccessButton, transferPauseButton, transferCancelButton])
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = 4
        table.setAccessibilityLabel(accessibilityPaneLabel)
        table.setAccessibilityIdentifier("pane-\(paneID)-table")
        table.onActivate = { [weak self] in self?.onActivate?() }
        table.onRouteCommand = { [weak self] event in self?.onRouteCommand?(event) ?? false }
        table.onArrowNavigation = { [weak self] keyCode, modifiers in
            self?.handleTableArrowNavigation(keyCode: keyCode, modifiers: modifiers) ?? false
        }
        table.onCanDragRow = { [weak self] row in
            guard let self, self.visibleEntries.indices.contains(row) else { return false }
            return self.visibleEntries[row].name != ".."
        }
        table.onPlainClickRow = { [weak self] row in
            guard let self else { return }
            self.resetShiftSession()
            self.setCursorRow(row, clearMarks: true)
        }
        table.onClearMarks = { [weak self] in
            guard let self else { return }
            self.resetShiftSession()
            self.selectionModel.clearMarks()
            self.syncPresentationSelectionAndCursor(scrollTo: nil, notifyCursorChanged: true)
            self.announceMarkedSelection()
        }
        table.onBeginCommandOrSpaceDrag = { [weak self] row in
            self?.beginCommandOrSpaceDrag(at: row) ?? false
        }
        table.onUpdateCommandOrSpaceDrag = { [weak self] row in
            self?.updateCommandOrSpaceDrag(to: row)
        }
        table.onBeginShiftDrag = { [weak self] row in
            self?.beginShiftDrag(at: row) ?? false
        }
        table.onUpdateShiftDrag = { [weak self] row in
            self?.updateShiftDrag(to: row)
        }
        table.onBeginMarquee = { [weak self] mode in
            self?.beginMarqueeSelection(mode: mode)
        }
        table.onUpdateMarquee = { [weak self] rows, cursorRow, mode in
            self?.updateMarqueeSelection(rows: rows, cursorRow: cursorRow, mode: mode)
        }
        table.onCancelDragSelection = { [weak self] in
            self?.cancelDragSelection()
        }
        table.onEndDragMark = { [weak self] in
            self?.endDragMark()
        }
        table.onPaneNavigation = { [weak self] event in self?.handlePaneNavigation(event) ?? false }
        table.onQuickSearch = { [weak self] event in self?.handleQuickSearch(event) ?? false }
        dragDropAdapter.install(on: table)
        table.doubleAction = #selector(openSelected(_:))
        table.target = self
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(visibleTableRowsDidChange(_:)),
                                               name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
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
        let stack = NSStackView(views: [tabStripAdapter.view, header, thumbnailControls, contentHost, statusRow])

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 7
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        root.addSubview(stack)
        let tabStripWidth = tabStripAdapter.view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -16)
        let thumbnailControlsWidth = thumbnailControls.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -16)
        tabStripWidthConstraint = tabStripWidth
        thumbnailControlsWidthConstraint = thumbnailControlsWidth
        let headerHeight = header.heightAnchor.constraint(equalToConstant: 28)
        headerHeightConstraint = headerHeight
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            tabStripAdapter.view.heightAnchor.constraint(equalToConstant: 26),
            tabStripWidth,
            header.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -16),
            headerHeight,
            thumbnailControlsWidth,
            contentHost.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -16),
            statusRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -16),
            statusRow.heightAnchor.constraint(equalToConstant: 18),
            thumbnailControls.heightAnchor.constraint(equalToConstant: 26),
            locationMenuAdapter.control.widthAnchor.constraint(greaterThanOrEqualToConstant: 110),
            locationMenuAdapter.control.widthAnchor.constraint(lessThanOrEqualToConstant: 240)
        ])
        view = root
        updateThemeChrome()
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
        activateVisibleRowWidthConstraints()
    }
    private func activateVisibleRowWidthConstraints() {
        if !tabStripAdapter.view.isHidden {
            activateWidthConstraint(tabStripWidthConstraint, for: tabStripAdapter.view)
        }
        if !thumbnailControls.isHidden {
            activateWidthConstraint(thumbnailControlsWidthConstraint, for: thumbnailControls)
        }
    }
    private func activateWidthConstraint(_ constraint: NSLayoutConstraint?, for view: NSView) {
        guard view.superview != nil else { return }
        constraint?.isActive = true
    }


    private var usesCollectionPresentation: Bool { !usesFlatTable && tabs.activeViewMode != .full }
    private var currentSelectedIndexes: IndexSet {
        IndexSet(visibleEntries.indices.filter {
            visibleEntries[$0].name != ".." && selectedIDs.contains(visibleEntries[$0].id)
        })
    }
    private var currentCursorIndex: Int {
        if let cursorID = selectionModel.cursorID,
           let index = visibleEntries.firstIndex(where: { $0.id == cursorID }) {
            return index
        }
        return usesCollectionPresentation ? (collectionPresentation.selectedIndexes.min() ?? -1) : table.selectedRow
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
        if isShowingSearchResults {
            tabs.activeViewMode = mode
            exitSearch()
            onViewModeChanged?()
            return
        }
        let wasBranchView = branchViewAdapter.isActive
        if wasBranchView { cancelBranchView() }
        guard tabs.activeViewMode != mode || wasBranchView else { return }
        tabs.activeViewMode = mode
        displayedLocation = nil
        updatePresentation()
        if wasBranchView { loadDirectory(origin: .ambient) } else { updateVisibleRows(origin: .ambient) }
        // Switching presentation does not make the current selection a new user selection.
        onNavigationChanged?()
        onViewModeChanged?()
    }
    private func updatePresentation() {
        guard isViewLoaded else { return }
        cancelThumbnailRequests()
        let snapshot = presentationSnapshot()
        let useCollection = usesCollectionPresentation
        if useCollection {
            collectionPresentation.render(snapshot)
        } else {
            fullPresentation.render(snapshot)
        }
        scrollView.isHidden = useCollection
        collectionScrollView.isHidden = !useCollection
        thumbnailControls.isHidden = !useCollection || tabs.activeViewMode != .thumbnails
        if !thumbnailControls.isHidden {
            activateWidthConstraint(thumbnailControlsWidthConstraint, for: thumbnailControls)
        }
        applySelectionFromIDs()
    }
    private func cancelThumbnailRequests() {
        collectionPresentation.cancelAll()
    }
    private func cancelBranchView() { branchViewAdapter.cancelView() }
    func cancelPendingDirectoryListing() {
        visibleRowsTask?.cancel()
        visibleRowsTask = nil
        visibleRowsRequestID = UUID()
        listingTask?.cancel()
        listingTask = nil
        if let listingRequest {
            listingModel.cancel(listingRequest)
            self.listingRequest = nil
        }
        generation = UUID()
        isListing = false
        pendingListingPublication = false
    }
    func showSearchResults(_ results: SearchPaneResults) -> Bool {
        guard case .local = navigation.location, !results.isEmpty else { return false }
        searchResultsByTab[tabs.activeID] = results
        displayActiveTab()
        return true
    }

    @objc private func exitSearch() {
        searchResultsByTab[tabs.activeID] = nil
        displayActiveTab()
    }

    func recordSearchRenames(_ replacements: [String: URL]) {
        guard !replacements.isEmpty else { return }
        for id in searchResultsByTab.keys {
            searchResultsByTab[id]?.recordRenames(replacements)
        }
        // The request is cleared before row preparation and cursor placement finish.
        // Restart either stage so an older snapshot cannot publish displaced marks.
        if isShowingSearchResults, pendingListingPublication || listingRequest?.isNavigation == false {
            loadDirectory(origin: .ambient)
        }
    }

    func toggleBranchView(selectedOnly: Bool) {
        guard !isShowingSearchResults else { return }
        if branchViewAdapter.isActive {
            cancelBranchView()
            sourceEntries = []
            visibleEntries = []
            selectedIDs = []
            updatePresentation()
            loadDirectory()
            return
        }
        guard case .local(let rootURL) = navigation.location else {
            setStatus(String(localized: "Branch view is available only for local locations."))
            return
        }
        let roots: [PaneBranchRoot]
        if selectedOnly {
            let selectedDirectories = selectedEntries.filter { $0.isDirectory && $0.name != ".." }
            roots = selectedDirectories.compactMap { PaneBranchViewAdapter.root(for: $0, under: rootURL) }
            guard !roots.isEmpty else {
                setStatus(String(localized: "Select one or more local directories for selected-only branch view."))
                return
            }
        } else {
            roots = [PaneBranchRoot(url: rootURL.standardizedFileURL, relativePrefix: "")]
        }
        cancelPendingDirectoryListing()
        branchViewAdapter.start(selectedOnly: selectedOnly, roots: roots)
    }
    private func restartBranchView() {
        // Watcher reconciliation can follow the rename refresh. Keep its exact selection
        // in the flat listing, where files in several folders can have the same name.
        if pendingSelection == nil, selectedIDs.count == 1, let id = selectedIDs.first {
            pendingSelection = PendingSelection(target: .entry(id), origin: .ambient)
        }
        branchViewAdapter.restart()
    }
    @discardableResult
    func cancelBranchListing() -> Bool { branchViewAdapter.cancelListing() }
    
    private func syncPresentationSelectionAndCursor(scrollTo scrollRow: Int?, origin: PaneViewChangeOrigin? = nil,
                                                  notifyCursorChanged: Bool = false) {
        let validIDs = Set(visibleEntries.lazy.filter { $0.name != ".." }.map(\.id))
        let reconciledMarks = selectedIDs.intersection(validIDs)
        if reconciledMarks != selectedIDs {
            selectedIDs = reconciledMarks
        }
        if selectionModel.cursorID == nil || !visibleEntries.contains(where: { $0.id == selectionModel.cursorID }) {
            selectionModel.setCursor(visibleEntries.first?.id)
        }
        let markedIndexes = IndexSet(visibleEntries.indices.filter {
            visibleEntries[$0].name != ".." && selectedIDs.contains(visibleEntries[$0].id)
        })
        let cursorRow = selectionModel.cursorID.flatMap { id in
            visibleEntries.firstIndex(where: { $0.id == id })
        }
        let visualIndexes = !markedIndexes.isEmpty ? markedIndexes : (cursorRow.map { IndexSet(integer: $0) } ?? IndexSet())
        isUpdatingCollectionSelection = true
        if usesCollectionPresentation {
            collectionPresentation.applySelection(visualIndexes)
            if let scrollRow, visibleEntries.indices.contains(scrollRow) {
                collectionPresentation.scrollToItem(at: scrollRow)
            }
        } else {
            if table.selectedRowIndexes != visualIndexes {
                table.selectRowIndexes(visualIndexes, byExtendingSelection: false)
            }
            if let scrollRow, visibleEntries.indices.contains(scrollRow) {
                table.scrollRowToVisible(scrollRow)
            }
        }
        isUpdatingCollectionSelection = false
        fullPresentation.updateSelectionState(markedIDs: selectedIDs, cursorID: selectionModel.cursorID)
        collectionPresentation.updateSelectionState(markedIDs: selectedIDs, cursorID: selectionModel.cursorID)
        recomputeSelectedStatistics(for: markedIndexes)
        updateStatus()
        if notifyCursorChanged {
            cursorChanged(origin: origin)
        }
    }

    private func applySelectionFromIDs(neighborFallback: (previousEntries: [PaneEntry], previousCursorIndex: Int)? = nil) {
        let matching = IndexSet(visibleEntries.indices.filter { selectedIDs.contains(visibleEntries[$0].id) })
        var scrollRow: Int?
        if let fallback = neighborFallback, matching.isEmpty {
            if let targetID = PaneSelectionModel.neighborEntryID(
                afterRemovalFrom: fallback.previousEntries,
                previousCursorIndex: fallback.previousCursorIndex,
                remainingEntries: visibleEntries
            ), let row = visibleEntries.firstIndex(where: { $0.id == targetID }) {
                selectedIDs = []
                selectionModel.moveCursor(to: targetID, in: visibleEntries)
                scrollRow = row
            } else {
                selectedIDs = []
                selectionModel.setCursor(visibleEntries.first?.id)
                scrollRow = visibleEntries.isEmpty ? nil : 0
            }
        } else if selectionModel.cursorID == nil || !visibleEntries.contains(where: { $0.id == selectionModel.cursorID }) {
            let fallbackRow = matching.last ?? (visibleEntries.isEmpty ? nil : 0)
            selectionModel.setCursor(fallbackRow.flatMap { visibleEntries[$0].id })
        }
        if let anchor = shiftAnchorID, !visibleEntries.contains(where: { $0.id == anchor }) {
            resetShiftSession()
        }
        syncPresentationSelectionAndCursor(scrollTo: scrollRow)
    }

    private func resetShiftSession() {
        shiftAnchorID = nil
        shiftSessionBaseMarks = nil
    }

    private func setSelectedRows(_ indexes: IndexSet, extending: Bool = false, origin: PaneViewChangeOrigin? = nil) {
        resetShiftSession()
        var desired = extending ? currentSelectedIndexes : IndexSet()
        if extending { desired.formUnion(indexes) } else { desired = indexes }
        selectedIDs = Set(desired.compactMap { row in
            guard visibleEntries.indices.contains(row), visibleEntries[row].name != ".." else { return nil }
            return visibleEntries[row].id
        })
        if let lastRow = indexes.last, visibleEntries.indices.contains(lastRow) {
            selectionModel.moveCursor(to: visibleEntries[lastRow].id, in: visibleEntries)
        }
        syncPresentationSelectionAndCursor(scrollTo: indexes.last, origin: origin, notifyCursorChanged: true)
    }

    private func setCursorRow(_ row: Int, clearMarks: Bool = false, origin: PaneViewChangeOrigin? = nil) {
        guard visibleEntries.indices.contains(row) else { return }
        resetShiftSession()
        if clearMarks {
            selectionModel.clearMarks()
        }
        selectionModel.moveCursor(to: visibleEntries[row].id, in: visibleEntries)
        syncPresentationSelectionAndCursor(scrollTo: row, origin: origin, notifyCursorChanged: true)
    }

    private func handleTableArrowNavigation(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard !usesCollectionPresentation, !visibleEntries.isEmpty else { return false }
        return movePaneCursor(keyCode: keyCode, extendingMarks: modifiers.contains(.shift))
    }

    private func beginCommandOrSpaceDrag(at row: Int) -> Bool {
        guard visibleEntries.indices.contains(row) else { return false }
        dragSessionRestoreMarks = selectionModel.selectedIDs
        dragSessionPreviousCursorID = selectionModel.cursorID
        dragSessionPreviousShiftAnchorID = shiftAnchorID
        dragSessionPreviousShiftBaseMarks = shiftSessionBaseMarks
        resetShiftSession()
        let entry = visibleEntries[row]
        dragSessionBaseMarks = selectionModel.selectedIDs
        dragSessionStartRow = row
        dragMarkTargetState = entry.name == ".." ? true : !dragSessionBaseMarks.contains(entry.id)
        selectionModel.applyBrushRange(
            baseMarks: dragSessionBaseMarks,
            from: dragSessionStartRow,
            to: row,
            markState: dragMarkTargetState,
            in: visibleEntries
        )
        syncPresentationSelectionAndCursor(scrollTo: row)
        return true
    }

    private func updateCommandOrSpaceDrag(to row: Int) {
        guard visibleEntries.indices.contains(row), dragSessionStartRow >= 0 else { return }
        selectionModel.applyBrushRange(
            baseMarks: dragSessionBaseMarks,
            from: dragSessionStartRow,
            to: row,
            markState: dragMarkTargetState,
            in: visibleEntries
        )
        syncPresentationSelectionAndCursor(scrollTo: row)
    }

    private func beginShiftDrag(at row: Int) -> Bool {
        guard visibleEntries.indices.contains(row) else { return false }
        dragSessionRestoreMarks = selectionModel.selectedIDs
        dragSessionPreviousCursorID = selectionModel.cursorID
        dragSessionPreviousShiftAnchorID = shiftAnchorID
        dragSessionPreviousShiftBaseMarks = shiftSessionBaseMarks

        if let existingAnchor = shiftAnchorID,
           let anchorIndex = visibleEntries.firstIndex(where: { $0.id == existingAnchor }),
           let existingBase = shiftSessionBaseMarks {
            dragSessionBaseMarks = existingBase
            dragSessionStartRow = anchorIndex
        } else {
            let initialBase = selectionModel.selectedIDs
            let anchorIndex: Int
            if let cursor = cursorEntry,
               let cursorIndex = visibleEntries.firstIndex(where: { $0.id == cursor.id }),
               !(cursor.name == ".." && initialBase.isEmpty) {
                anchorIndex = cursorIndex
            } else {
                anchorIndex = row
            }
            shiftAnchorID = visibleEntries[anchorIndex].id
            shiftSessionBaseMarks = initialBase
            dragSessionBaseMarks = initialBase
            dragSessionStartRow = anchorIndex
        }

        dragMarkTargetState = true
        selectionModel.applyBrushRange(
            baseMarks: dragSessionBaseMarks,
            from: dragSessionStartRow,
            to: row,
            markState: true,
            in: visibleEntries
        )
        syncPresentationSelectionAndCursor(scrollTo: row)
        return true
    }

    private func updateShiftDrag(to row: Int) {
        guard visibleEntries.indices.contains(row), dragSessionStartRow >= 0 else { return }
        selectionModel.applyBrushRange(
            baseMarks: dragSessionBaseMarks,
            from: dragSessionStartRow,
            to: row,
            markState: true,
            in: visibleEntries
        )
        syncPresentationSelectionAndCursor(scrollTo: row)
    }

    private func beginMarqueeSelection(mode _: MarqueeSelectionMode) {
        dragSessionRestoreMarks = selectionModel.selectedIDs
        dragSessionPreviousCursorID = selectionModel.cursorID
        dragSessionPreviousShiftAnchorID = shiftAnchorID
        dragSessionPreviousShiftBaseMarks = shiftSessionBaseMarks
        resetShiftSession()
        dragSessionBaseMarks = selectionModel.selectedIDs
        dragSessionStartRow = -1
    }

    private func updateMarqueeSelection(rows: IndexSet, cursorRow: Int?, mode: MarqueeSelectionMode) {
        selectionModel.applyMarqueeSelection(
            baseMarks: dragSessionBaseMarks,
            intersectingRows: rows,
            cursorRow: cursorRow,
            mode: mode,
            in: visibleEntries
        )
        syncPresentationSelectionAndCursor(scrollTo: cursorRow)
    }

    private func cancelDragSelection() {
        selectionModel.replaceSelection(with: dragSessionRestoreMarks)
        selectionModel.setCursor(dragSessionPreviousCursorID)
        shiftAnchorID = dragSessionPreviousShiftAnchorID
        shiftSessionBaseMarks = dragSessionPreviousShiftBaseMarks
        syncPresentationSelectionAndCursor(scrollTo: nil)
    }

    private func endDragMark() {
        cursorChanged()
        announceMarkedSelection()
        if showOnlySelected && !isUpdatingVisibleRows {
            updateVisibleRows()
        }
    }

    private func toggleMark(at row: Int) -> Bool {
        guard visibleEntries.indices.contains(row) else { return false }
        resetShiftSession()
        let entry = visibleEntries[row]
        if entry.name != ".." {
            selectionModel.toggle(entry.id)
        }
        selectionModel.moveCursor(to: entry.id, in: visibleEntries)
        syncPresentationSelectionAndCursor(scrollTo: row, notifyCursorChanged: true)
        announceMarkedSelection()
        return true
    }

    var canUseBriefNavigation: Bool { tabs.activeViewMode == .brief && !usesFlatTable }
    var canUseThumbnailNavigation: Bool { tabs.activeViewMode == .thumbnails && !usesFlatTable }
    var commandBindingScope: BindingScope { canUseBriefNavigation ? .paneBrief : .pane }
    func moveBriefCursor(_ direction: KeyDirection, modifiers: KeyModifiers) -> Bool {
        guard canUseBriefNavigation else { return false }
        let current = currentCursorIndex >= 0 ? currentCursorIndex : 0
        let rowsPerColumn = collectionPresentation.rowsPerColumn
        let next: Int
        switch direction {
        case .left: next = current - rowsPerColumn
        case .right: next = current + rowsPerColumn
        case .down: next = current + 1
        case .up: next = current - 1
        }
        return applyDirectionalMove(from: current, to: next, modifiers: modifiers)
    }

    func moveThumbnailCursor(_ direction: KeyDirection, modifiers: KeyModifiers) -> Bool {
        guard canUseThumbnailNavigation, !visibleEntries.isEmpty else { return false }
        let current = currentCursorIndex >= 0 ? currentCursorIndex : 0
        let columns = collectionPresentation.columnsPerRow
        let next: Int
        switch direction {
        case .left: next = current - 1
        case .right: next = current + 1
        case .up: next = current - columns
        case .down:
            if current + columns < visibleEntries.count {
                next = current + columns
            } else if current < visibleEntries.count - 1 {
                next = visibleEntries.count - 1
            } else {
                next = current
            }
        }
        guard next != current else { return true }
        return applyDirectionalMove(from: current, to: next, modifiers: modifiers)
    }

    private func applyDirectionalMove(from current: Int, to next: Int, modifiers: KeyModifiers) -> Bool {
        guard visibleEntries.indices.contains(next) else { return true }
        if modifiers.contains(.command) {
            _ = toggleMark(at: next)
        } else if modifiers.contains(.shift) {
            let originID = visibleEntries.indices.contains(current) ? visibleEntries[current].id : nil
            selectionModel.shiftMoveCursor(from: originID, to: visibleEntries[next].id, in: visibleEntries)
            syncPresentationSelectionAndCursor(scrollTo: next, notifyCursorChanged: true)
            announceMarkedSelection()
        } else {
            setCursorRow(next)
        }
        return true
    }

    private func updateResponsiveColumns() {
        guard isViewLoaded else { return }
        fullPresentation.updateResponsiveColumns(windowWidth: view.window?.frame.width ?? .greatestFiniteMagnitude)
    }

    func setActive(_ active: Bool) {
        isActive = active
        (view as? PaneRootView)?.isActivePane = active
        view.setAccessibilityLabel(String(localized: active ? "Active pane" : "Inactive pane"))
    }

    func focusTable() { view.window?.makeFirstResponder(focusView) }
    func focusTabStrip() { tabStripAdapter.focusActiveTab() }
    func openVolumeMenu() {
        onActivate?()
        locationMenuAdapter.openPicker()
    }
    var isVolumeMenuVisible: Bool { locationMenuAdapter.isMenuOpen }
    func dismissVolumeMenu() { locationMenuAdapter.dismissPicker(restoreFocus: false) }
    func hotlistMenuAnchor() -> (view: NSView, point: NSPoint)? {
        let control = locationMenuAdapter.control
        guard control.window != nil else { return nil }
        let y = control.isFlipped ? control.bounds.maxY + 2 : control.bounds.minY - 2
        return (control, NSPoint(x: control.bounds.minX, y: y))
    }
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
        guard !selected.isEmpty else { setStatus(String(localized: "Select one or more items to preview.")); return }
        let urls = localURLs(for: selected)
        guard urls.count == selected.count else {
            setStatus(String(localized: "Quick Look is available only for local files."))
            return
        }
        quickLookAdapter.show(urls)
    }
    func toggleQuickLook() {
        if quickLookAdapter.isVisible {
            quickLookAdapter.dismiss()
            focusTable()
            return
        }
        let directories = DirectorySizeCalculator.selectedDirectories(in: selectedEntries)
        if !directories.isEmpty { calculateRecursiveSizes(of: directories) }
        else { showQuickLook() }
    }

    func cancelRecursiveSizeCalculation(notifyStatus: Bool = false) {
        recursiveSizeRequest = UUID()
        recursiveSizeTask?.cancel()
        recursiveSizeTask = nil
        let cleared = calculatingRecursiveSizeIDs
        calculatingRecursiveSizeIDs.removeAll()
        displayedCalculatingRecursiveSizeIDs.removeAll()
        recursiveSizeProgress.removeAll()
        if !cleared.isEmpty, !usesCollectionPresentation {
            fullPresentation.updateRecursiveSizeProgress(
                recursiveSizes: recursiveSizes,
                calculatingIDs: [],
                progress: [:],
                affectedIDs: cleared
            )
        }
        if notifyStatus {
            displayStatus(String(localized: "Folder size calculation cancelled."))
        } else {
            updateStatus()
        }
    }

    private func handleRecursiveSizeProgress(entryID: PaneEntryID, bytes: Int64, request: UUID) {
        guard !Task.isCancelled,
              request == recursiveSizeRequest,
              calculatingRecursiveSizeIDs.contains(entryID) else { return }
        recursiveSizeProgress[entryID] = bytes
        if !usesCollectionPresentation {
            fullPresentation.updateRecursiveSizeProgress(
                recursiveSizes: recursiveSizes,
                calculatingIDs: calculatingRecursiveSizeIDs,
                progress: recursiveSizeProgress,
                affectedIDs: [entryID]
            )
        }
    }

    private nonisolated static func measureRecursiveSize(
        target: LocalDirectoryTarget,
        measurer: @escaping @Sendable (URL, () -> Bool, @escaping @Sendable (Int64) -> Void) -> Int64?,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async -> (PaneEntryID, Int64?) {
        let worker = Task.detached(priority: .userInitiated) {
            measurer(target.url, { Task.isCancelled }, onProgress)
        }
        let size = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
        return (target.entry.id, size)
    }

    private func calculateRecursiveSizes(of entries: [PaneEntry]) {
        let targets = DirectorySizeCalculator.localDirectoryTargets(in: entries)
        guard !targets.isEmpty else {
            setStatus(String(localized: "Recursive size is available only for local directories."))
            return
        }
        recursiveSizeTask?.cancel()
        let request = UUID()
        recursiveSizeRequest = request
        let targetIDs = Set(targets.map(\.entry.id))
        for id in targetIDs {
            recursiveSizes.removeValue(forKey: id)
            displayedRecursiveSizes.removeValue(forKey: id)
        }
        calculatingRecursiveSizeIDs = targetIDs
        displayedCalculatingRecursiveSizeIDs = targetIDs
        recursiveSizeProgress.removeAll()
        if !usesCollectionPresentation {
            fullPresentation.updateRecursiveSizeProgress(
                recursiveSizes: recursiveSizes,
                calculatingIDs: calculatingRecursiveSizeIDs,
                progress: recursiveSizeProgress,
                affectedIDs: targetIDs
            )
        }
        updateStatus()

        let isNetwork = MountedVolume.containing(targets[0].url, among: NetworkVolumeMounter.mountedVolumes())?.isLocal == false
        let maxConcurrency = min(isNetwork ? 2 : 4, targets.count)
        let measurer = recursiveSizeMeasurer

        recursiveSizeTask = Task { @MainActor [weak self] in
            var lastRefresh = Date()
            var iterator = targets.makeIterator()
            await withTaskGroup(of: (PaneEntryID, Int64?).self) { group in
                let progressForTarget: (LocalDirectoryTarget) -> @Sendable (Int64) -> Void = { [weak self] target in
                    let targetID = target.entry.id
                    return { [weak self] bytes in
                        Task { @MainActor [weak self] in
                            self?.handleRecursiveSizeProgress(entryID: targetID, bytes: bytes, request: request)
                        }
                    }
                }
                for _ in 0..<maxConcurrency {
                    guard let nextTarget = iterator.next() else { break }
                    let onProgress = progressForTarget(nextTarget)
                    group.addTask {
                        await Self.measureRecursiveSize(target: nextTarget, measurer: measurer, onProgress: onProgress)
                    }
                }
                for await (entryID, size) in group {
                    guard let self, !Task.isCancelled, request == self.recursiveSizeRequest else { break }
                    self.calculatingRecursiveSizeIDs.remove(entryID)
                    self.recursiveSizeProgress.removeValue(forKey: entryID)
                    if let size {
                        self.recursiveSizes[entryID] = size
                    }
                    let isLast = self.calculatingRecursiveSizeIDs.isEmpty
                    if targets.count <= 10 || isLast || Date().timeIntervalSince(lastRefresh) >= 0.15 {
                        lastRefresh = Date()
                        self.updateVisibleRows(origin: .ambient, showsProgress: false)
                    } else if !self.usesCollectionPresentation {
                        self.fullPresentation.updateRecursiveSizeProgress(
                            recursiveSizes: self.recursiveSizes,
                            calculatingIDs: self.calculatingRecursiveSizeIDs,
                            progress: self.recursiveSizeProgress,
                            affectedIDs: [entryID]
                        )
                        self.updateStatus()
                    }
                    if let nextTarget = iterator.next(), !Task.isCancelled, request == self.recursiveSizeRequest {
                        let onProgress = progressForTarget(nextTarget)
                        group.addTask {
                            await Self.measureRecursiveSize(target: nextTarget, measurer: measurer, onProgress: onProgress)
                        }
                    }
                }
            }
            guard let self, request == self.recursiveSizeRequest, !Task.isCancelled else { return }
            self.recursiveSizeTask = nil
            if !self.calculatingRecursiveSizeIDs.isEmpty {
                let leftover = self.calculatingRecursiveSizeIDs
                self.calculatingRecursiveSizeIDs.removeAll()
                self.displayedCalculatingRecursiveSizeIDs.removeAll()
                self.recursiveSizeProgress.removeAll()
                if !self.usesCollectionPresentation {
                    self.fullPresentation.updateRecursiveSizeProgress(
                        recursiveSizes: self.recursiveSizes,
                        calculatingIDs: [],
                        progress: [:],
                        affectedIDs: leftover
                    )
                }
                self.updateStatus()
            }
        }
    }

    func presentSharePicker() {
        let urls = localURLs(for: selectedEntries)
        guard !urls.isEmpty else { setStatus(String(localized: "Sharing is available only for local files.")); return }
        let picker = NSSharingServicePicker(items: urls)
        picker.show(relativeTo: table.bounds, of: table, preferredEdge: .minY)
    }
    /// Builds the right-click menu for a visible row (nil for empty space). Right-clicking an unmarked
    /// row moves the cursor and selection to it; right-clicking inside the current selection keeps it,
    /// so the menu acts on the whole marked set.
    func contextMenu(forRow row: Int?) -> NSMenu? {
        onActivate?()
        var target = PaneContextMenuTarget.emptyArea
        if let row, visibleEntries.indices.contains(row) {
            if !currentSelectedIndexes.contains(row) {
                if currentSelectedIndexes.isEmpty {
                    setCursorRow(row)
                } else {
                    setSelectedRows(IndexSet(integer: row))
                }
            } else {
                setCursorRow(row)
            }
            if visibleEntries[row].name != ".." { target = .entries(PaneContextMenuSelection(entries: selectedEntries)) }
        }
        return contextMenuController.menu(for: target, location: navigation.location, capabilities: currentCapabilities,
                                          selectedLocalURLs: target == .emptyArea ? [] : localURLs(for: selectedEntries),
                                          showsHiddenFiles: showHiddenFiles)
    }
    func focusPathField() { view.window?.makeFirstResponder(pathField); pathField.selectText(nil) }
    func setStatus(_ message: String) { status.stringValue = String(localized: String.LocalizationValue(message)) }
    func setTransferControls(visible: Bool, paused: Bool) {
        let label = String(localized: paused ? "Resume transfers to this pane" : "Pause transfers to this pane")
        transferPauseButton.image = NSImage(systemSymbolName: paused ? "play.fill" : "pause.fill", accessibilityDescription: label)
        transferPauseButton.setAccessibilityLabel(label)
        transferPauseButton.toolTip = label
        let cancelLabel = String(localized: "Cancel transfers to this pane")
        transferCancelButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: cancelLabel)
        transferCancelButton.setAccessibilityLabel(cancelLabel)
        transferCancelButton.toolTip = cancelLabel
        transferPauseButton.isHidden = !visible
        transferCancelButton.isHidden = !visible
    }

    @objc private func openFullDiskAccessSettings(_ sender: Any?) { onOpenFullDiskAccessSettings?() }
    @objc private func togglePaneTransfers(_ sender: Any?) { onTogglePaneTransfers?() }
    @objc private func cancelPaneTransfers(_ sender: Any?) { onCancelPaneTransfers?() }

    func refreshPermissionPrompt() {
        guard showsFullDiskAccessPrompt, fullDiskAccessStatusProvider() == .granted else { return }
        showsFullDiskAccessPrompt = false
        fullDiskAccessButton.isHidden = true
        if listingError != nil {
            loadDirectory()
        }
    }
    func toggleCurrentMarkAndAdvance() {
        resetShiftSession()
        let row = currentCursorIndex >= 0 ? currentCursorIndex : 0
        guard visibleEntries.indices.contains(row) else { return }
        let current = visibleEntries[row]
        if current.name != ".." {
            selectionModel.toggle(current.id)
        }
        let nextRow = row + 1 < visibleEntries.count ? row + 1 : row
        selectionModel.moveCursor(to: visibleEntries[nextRow].id, in: visibleEntries)
        syncPresentationSelectionAndCursor(scrollTo: nextRow, notifyCursorChanged: true)
        announceMarkedSelection()
    }
    private func announceMarkedSelection() {
        let count = Int64(selectedStatistics.entryCount)
        let size = PaneStatusModel.formatSize(selectedStatistics.totalSize, format: panelSettings.sizeFormat)
        let announcement = String.localizedStringWithFormat(
            String(localized: "%1$lld marked items · %2$@"), count, size
        )
        NSAccessibility.post(element: table, notification: .announcementRequested,
                             userInfo: [.announcement: announcement,
                                        .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
    func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
        fullPresentation.sortByClickedColumn(tableColumn)
    }

    private func metadataValue(for entry: PaneEntry, column: PaneColumn) -> String {
        var columns = fullPresentation.metadataColumns
        if let sortColumn = PaneVisibleRows.metadataSortColumn(for: sort), sortColumn != .location, !branchViewAdapter.isActive {
            columns.insert(sortColumn)
        }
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
                    self.displayedLocation = nil
                    self.updateVisibleRows(origin: .ambient, showsProgress: false)
                } else {
                    if let sortColumn = PaneVisibleRows.metadataSortColumn(for: self.sort),
                       !columns.contains(sortColumn), !self.branchViewAdapter.isActive {
                        // The sort may have changed while the other metadata was loading.
                        _ = self.metadataValue(for: self.visibleEntries[row], column: sortColumn)
                    }
                    self.table.reloadData(forRowIndexes: IndexSet(integer: row),
                                          columnIndexes: IndexSet(integersIn: 0..<self.table.numberOfColumns))
                }
            }
        )
    }

    private func visibleTableEntryIDs() -> Set<PaneEntryID>? {
        visibleTableRowRange().map { Set(visibleEntries[$0].map(\.id)) }
    }

    private func visibleTableRowRange() -> Range<Int>? {
        guard !table.isHidden, table.numberOfRows > 0 else { return nil }
        let visibleRows = table.rows(in: table.visibleRect)
        guard visibleRows.location >= 0, visibleRows.length > 0 else { return nil }
        let lower = min(visibleRows.location, visibleEntries.count)
        let upper = min(visibleRows.location + visibleRows.length, visibleEntries.count)
        return lower..<max(lower, upper)
    }

    @objc private func visibleTableRowsDidChange(_ notification: Notification) {
        guard let rows = visibleTableRowRange() else { return }
        metadataLoader.cancelOffscreenEntries(Set(visibleEntries[rows].map(\.id)))
        // A folder can hide the sort column. Load its metadata for visible entries independently of the header.
        guard !branchViewAdapter.isActive,
              let sortColumn = PaneVisibleRows.metadataSortColumn(for: sort),
              !fullPresentation.metadataColumns.contains(sortColumn),
              case .local = navigation.location else { return }
        for entry in visibleEntries[rows] where entry.name != ".." {
            _ = metadataValue(for: entry, column: sortColumn)
        }
    }

    private func tableSelectionDidChange(_ indexes: IndexSet) {
        guard !isUpdatingVisibleRows, !isUpdatingCollectionSelection else { return }
        if indexes.count <= 1 {
            resetShiftSession()
            selectionModel.clearMarks()
            let cursorIndex = indexes.last ?? -1
            selectionModel.setCursor(visibleEntries.indices.contains(cursorIndex) ? visibleEntries[cursorIndex].id : nil)
            syncPresentationSelectionAndCursor(scrollTo: nil)
        } else {
            let marked = Set(indexes.compactMap { row in
                visibleEntries.indices.contains(row) && visibleEntries[row].name != ".." ? visibleEntries[row].id : nil
            })
            selectionModel.replaceSelection(with: marked)
            if let last = indexes.last, visibleEntries.indices.contains(last) {
                selectionModel.moveCursor(to: visibleEntries[last].id, in: visibleEntries)
            }
            syncPresentationSelectionAndCursor(scrollTo: nil)
        }
        cursorChanged()
        if showOnlySelected && !isUpdatingVisibleRows { updateVisibleRows() }
    }
    private func collectionSelectionDidChange(_ indexes: IndexSet) {
        guard usesCollectionPresentation, !isUpdatingCollectionSelection else { return }
        if indexes.isEmpty {
            resetShiftSession()
            selectionModel.clearMarks()
            syncPresentationSelectionAndCursor(scrollTo: nil)
        } else if indexes.count == 1 && NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty {
            resetShiftSession()
            selectionModel.clearMarks()
            let cursorIndex = indexes.min() ?? -1
            selectionModel.setCursor(visibleEntries.indices.contains(cursorIndex) ? visibleEntries[cursorIndex].id : nil)
            syncPresentationSelectionAndCursor(scrollTo: nil)
        } else {
            let marked = Set(indexes.compactMap { row in
                visibleEntries.indices.contains(row) && visibleEntries[row].name != ".." ? visibleEntries[row].id : nil
            })
            selectionModel.replaceSelection(with: marked)
            if let last = indexes.max(), visibleEntries.indices.contains(last) {
                selectionModel.moveCursor(to: visibleEntries[last].id, in: visibleEntries)
            }
            syncPresentationSelectionAndCursor(scrollTo: nil)
        }
        cursorChanged()
        if showOnlySelected && !isUpdatingVisibleRows { updateVisibleRows() }
    }

    func controlTextDidBeginEditing(_ notification: Notification) {
        onActivate?()
    }
    func controlTextDidEndEditing(_ notification: Notification) {
        if notification.object as? NSTextField === pathField {
            pathAutocomplete.dismiss()
            updatePathDisplay()
        }
    }
    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSSearchField === filterField {
            updateVisibleRows()
        } else if notification.object as? NSTextField === pathField {
            pathAutocomplete.update(for: pathField.stringValue, showHiddenFiles: showHiddenFiles,
                                    anchoredTo: pathField, paneID: paneID)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if control === pathField {
            switch commandSelector {
            case #selector(NSResponder.moveDown(_:)):
                if pathAutocomplete.isVisible {
                    return pathAutocomplete.moveSelection(delta: 1)
                }
                pathAutocomplete.update(for: pathField.stringValue, showHiddenFiles: showHiddenFiles,
                                        anchoredTo: pathField, paneID: paneID)
                return true
            case #selector(NSResponder.moveUp(_:)):
                if pathAutocomplete.isVisible {
                    return pathAutocomplete.moveSelection(delta: -1)
                }
                return false
            case #selector(NSResponder.insertTab(_:)):
                if let completion = pathAutocomplete.preferredCompletionItem {
                    pathField.stringValue = completion.displayPath
                    textView.string = completion.displayPath
                    textView.setSelectedRange(NSRange(location: (completion.displayPath as NSString).length, length: 0))
                    pathAutocomplete.update(for: completion.displayPath, showHiddenFiles: showHiddenFiles,
                                            anchoredTo: pathField, paneID: paneID)
                    return true
                }
                return false
            case #selector(NSResponder.insertNewline(_:)):
                if let selected = pathAutocomplete.selectedItem {
                    pathAutocomplete.dismiss()
                    pathField.stringValue = selected.displayPath
                    navigate(.openLocation(.local(selected.url)))
                    focusTable()
                    return true
                }
                pathAutocomplete.dismiss()
                commitPath(nil)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                if pathAutocomplete.isVisible {
                    pathAutocomplete.dismiss()
                    return true
                }
                updatePathDisplay()
                focusTable()
                return true
            default:
                return false
            }
        }
        guard control === filterField else { return false }
        switch commandSelector {
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
            focusTable()
            return movePaneCursor(keyCode: commandSelector == #selector(NSResponder.moveUp(_:)) ? 126 : 125)
        case #selector(NSResponder.insertNewline(_:)):
            focusTable()
            openSelectedEntry()
            return true
        case #selector(NSResponder.insertTab(_:)):
            focusTable()
            onSwitchPane?()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            if !filterField.stringValue.isEmpty { filterField.stringValue = ""; filterChanged(nil) }
            focusTable()
            return true
        default: return false
        }
    }

    private func movePaneCursor(keyCode: UInt16, extendingMarks: Bool = false) -> Bool {
        guard !visibleEntries.isEmpty else { return true }
        let current = currentCursorIndex >= 0 ? currentCursorIndex : 0
        let visibleRows = usesCollectionPresentation
            ? max(1, collectionPresentation.rowsPerColumn)
            : max(1, table.rows(in: table.visibleRect).length)
        let destination: Int
        switch keyCode {
        case 115: destination = 0
        case 119: destination = visibleEntries.count - 1
        case 116: destination = max(0, current - visibleRows)
        case 121: destination = min(visibleEntries.count - 1, current + visibleRows)
        case 126: destination = max(0, current - 1)
        case 125: destination = min(visibleEntries.count - 1, current + 1)
        default: return false
        }
        if extendingMarks {
            let originID = visibleEntries.indices.contains(current) ? visibleEntries[current].id : nil
            selectionModel.shiftMoveCursor(from: originID, to: visibleEntries[destination].id, in: visibleEntries)
            syncPresentationSelectionAndCursor(scrollTo: destination, notifyCursorChanged: true)
            announceMarkedSelection()
        } else {
            setCursorRow(destination)
        }
        return true
    }

    private func handlePaneNavigation(_ event: NSEvent) -> Bool {
        let extending = event.modifierFlags.contains(.shift)
        switch event.keyCode {
        case 115, 119, 116, 121: return movePaneCursor(keyCode: event.keyCode, extendingMarks: extending)
        case 123, 124, 125, 126:
            guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
            let direction: KeyDirection = switch event.keyCode {
            case 123: .left
            case 124: .right
            case 125: .down
            default: .up
            }
            if canUseBriefNavigation {
                return moveBriefCursor(direction, modifiers: extending ? [.shift] : [])
            }
            if canUseThumbnailNavigation {
                return moveThumbnailCursor(direction, modifiers: extending ? [.shift] : [])
            }
            return false
        case 53:
            guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                  isCalculatingRecursiveSizes else { return false }
            cancelRecursiveSizeCalculation(notifyStatus: true)
            return true
        default: return false
        }
    }

    override func cancelOperation(_ sender: Any?) {
        if isCalculatingRecursiveSizes {
            cancelRecursiveSizeCalculation(notifyStatus: true)
            return
        }
        if isShowingSearchResults && filterField.stringValue.isEmpty {
            exitSearch()
            return
        }
        super.cancelOperation(sender)
    }

    @objc private func filterChanged(_ sender: Any?) { updateVisibleRows() }
    private func handleQuickSearch(_ event: NSEvent) -> Bool {
        if filterField.stringValue.isEmpty,
           event.characters == "/",
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            beginPathEntry(prefilledWith: "/")
            return true
        }
        guard quickSearchMode == .typeToFilter else { return false }
        switch QuickFilterKeyClassifier.classify(
            characters: event.characters ?? "",
            charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
            keyCode: event.keyCode,
            modifierFlagsRawValue: event.modifierFlags.rawValue,
            filterText: filterField.stringValue
        ) {
        case .append(let text):
            filterField.stringValue.append(contentsOf: text)
            filterChanged(nil)
            return true
        case .deleteLast:
            filterField.stringValue = String(filterField.stringValue.dropLast())
            filterChanged(nil)
            return true
        case .clear:
            filterField.stringValue = ""
            filterChanged(nil)
            return true
        case .passThrough:
            return false
        }
    }

    func beginPathEntry(prefilledWith text: String) {
        onActivate?()
        pathField.stringValue = text
        view.window?.makeFirstResponder(pathField)
        if let editor = pathField.currentEditor() {
            editor.string = text
            editor.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        }
        pathAutocomplete.update(for: text, showHiddenFiles: showHiddenFiles, anchoredTo: pathField, paneID: paneID)
    }

    @objc private func commitPath(_ sender: Any?) {
        pathAutocomplete.dismiss()
        let path = pathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else {
            updatePathDisplay()
            focusTable()
            return
        }
        let expanded = NSString(string: path).expandingTildeInPath
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory), !isDirectory.boolValue {
            let fileURL = URL(fileURLWithPath: expanded)
            if ArchiveFormat.isArchiveFilename(fileURL) {
                navigate(.openLocation(.archive(archiveURL: fileURL, innerPath: "")))
            } else {
                reveal(fileURL)
            }
            focusTable()
            return
        }
        navigate(.openLocation(.local(URL(fileURLWithPath: expanded, isDirectory: true))))
        focusTable()
    }


    func openSelectedEntry() { openSelected(nil) }

    @objc private func openSelected(_ sender: Any?) {
        guard let entry = selectedEntries.first ?? cursorEntry else { return }
        if entry.name == ".." { goUp(); return }
        if entry.isDirectory {
            if let child = router.childLocation(for: entry, in: navigation.location) { navigate(.openLocation(child)) }
            else { setStatus(String(localized: "Cannot open this entry in its current location.")) }
            return
        }
        if case .archive(let archiveURL, let path) = entry.reference,
           ArchiveFormat.isArchiveFilename(URL(fileURLWithPath: entry.name)) {
            setStatus(String(localized: "Opening nested archive \(entry.name)…"))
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
            setStatus(String(localized: "Use F3 to inspect or materialize remote/archive files."))
            return
        }
        if ArchiveFormat.isArchiveFilename(url) {
            navigate(.openLocation(.archive(archiveURL: url, innerPath: "")))
        } else if applicationLauncher.open(url) {
            setStatus(String(localized: "Opened \(entry.name)"))
        } else {
            setStatus(String(localized: "Could not open \(entry.name)"))
        }
    }

    func exchangeContents(with other: PaneViewController) {
        let previousTabs = tabs
        let previousSearchResults = searchResultsByTab
        searchResultsByTab = other.searchResultsByTab
        other.searchResultsByTab = previousSearchResults
        let previousSort = sort
        let previousRestoreTracker = restoreTracker
        tabs = other.tabs
        other.tabs = previousTabs
        restoreTracker = other.restoreTracker
        other.restoreTracker = previousRestoreTracker
        sort = other.sort
        other.sort = previousSort
        displayActiveTab()
        other.displayActiveTab()
    }
    func goUp() { if isShowingSearchResults { exitSearch() } else { navigate(.up) } }
    func goHome() { navigate(.home) }
    func goToLocation(_ location: PaneLocation) { navigate(.openLocation(location)) }
    func reveal(_ fileURL: URL) {
        let file = fileURL.standardizedFileURL
        pendingSelection = nil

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
        pendingSelection = nil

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
    func goBack() { if isShowingSearchResults { exitSearch() } else { navigate(.back) } }
    func goForward() { navigate(.forward) }
    func refresh(selecting name: String? = nil, origin: PaneViewChangeOrigin? = nil) {
        let selectionOrigin = ViewChangeTurn.origin(ofPendingWork: pendingAutomationOrigin ?? origin)
        // A plain refresh while a listing is loading or awaiting its cursor placement keeps that listing's target.
        if let name {
            pendingSelection = PendingSelection(target: .name(name), origin: selectionOrigin)
        } else if !isListing, !branchViewAdapter.isActive {
            pendingSelection = nil
        }
        refreshVolumeCapacity(force: true)
        loadDirectory(selecting: name, origin: origin)
    }

    func hasAmbiguousName(in names: Set<String>) -> Bool {
        guard usesFlatTable, !names.isEmpty else { return false }
        var seen = Set<String>()
        return sourceEntries.contains { names.contains($0.name) && !seen.insert($0.name).inserted }
    }

    private func selectPendingEntryIfAvailable() {
        if case .name(let name) = pendingSelection?.target, hasAmbiguousName(in: [name]) {
            pendingSelection = nil
            return
        }
        guard let selection = pendingSelection,
              let row = visibleEntries.firstIndex(where: selection.target.matches) else { return }
        pendingSelection = nil
        let clearMarks: Bool = switch selection.target {
        case .entry: !isShowingSearchResults
        case .name: true
        }
        setCursorRow(row, clearMarks: clearMarks, origin: selection.origin)
    }
    func selectEntry(named name: String) {
        let selection = PendingSelection(target: .name(name), origin: ViewChangeTurn.origin())
        requestSelection(selection)
    }

    func showsRenameOrigin(tab: UUID, location: PaneLocation) -> Bool {
        tabs.activeID == tab && navigation.location == location
            && (listingRequest?.destination ?? location) == location
    }

    func refreshAfterRename(selecting reference: PaneEntryReference) {
        let id: PaneEntryID = switch reference {
        case .local(let url): .local(url.standardizedFileURL.path)
        case .archive(let url, let path): .archive(url.standardizedFileURL.path, path)
        case .remote(let profile, let path): .remote(profile, path)
        }
        pendingSelection = PendingSelection(target: .entry(id), origin: .user)
        loadDirectory(origin: .user)
    }

    private func requestSelection(_ selection: PendingSelection) {
        pendingSelection = selection
        selectPendingEntryIfAvailable()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.pendingSelection?.id == selection.id else { return }
            self.pendingSelection = nil
        }
    }
    var recentLocations: [PaneLocation] {
        tabs.navigations.flatMap(\.recentLocations)
    }

    func createTab() {
        onActivate?()
        filterField.stringValue = ""
        filterChanged(nil)
        _ = tabs.createTab(at: navigation.location)
        displayActiveTab()
    }
    func createTab(at location: PaneLocation) {
        onActivate?()
        filterField.stringValue = ""
        filterChanged(nil)
        _ = tabs.createTab(at: location)
        displayActiveTab()
    }

    func closeTab() {
        onActivate?()
        let closedID = tabs.activeID
        guard tabs.closeActiveTab() else { return }
        searchResultsByTab[closedID] = nil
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

    func selectTab(at index: Int) {
        onActivate?()
        guard tabs.navigations.indices.contains(index), index != tabs.activeIndex else { return }
        guard tabs.switchToTab(at: index) else { return }
        displayActiveTab()
    }
    func reorderTab(from source: Int, to destination: Int) {
        guard tabs.moveTab(from: source, to: destination) else { return }
        updateTabStrip()
        navigationChanged()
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
        refreshCollectionPresentation()
    }

    func clearCutEntries() {
        cutEntryIDs.removeAll()
        refreshFullPresentation()
        refreshCollectionPresentation()
    }
    func markEntries(named names: Set<String>) {
        guard !hasAmbiguousName(in: names) else { return }
        let ids = Set(sourceEntries.filter { names.contains($0.name) && $0.name != ".." }.map(\.id))
        selectedIDs.formUnion(ids)
        updateVisibleRows()
    }


    private func displayActiveTab() {
        cancelPendingDirectoryListing()
        dragDropAdapter.cancelSpringLoad()
        if isShowingSearchResults || !exitSearchButton.isHidden {
            showOnlySelected = false
            filterField.stringValue = ""
            selectionModel = PaneSelectionModel()
            searchPaths.removeAll()
        }
        pathAutocomplete.dismiss()
        locationMenuAdapter.dismissPicker(restoreFocus: false)
        navigationRequestID = UUID()
        pendingSelection = nil
        cancelBranchView()
        cancelThumbnailRequests()
        metadataLoader.invalidateRequests()
        refreshFullPresentation()
        listingTask?.cancel()
        stopWatching()
        if listingModel.navigation.location != tabs.activeNavigation.location {
            filterField.stringValue = ""
            filterChanged(nil)
        }
        listingModel.setNavigation(tabs.activeNavigation)
        cancelRecursiveSizeCalculation(notifyStatus: false)
        recursiveSizes.removeAll()
        displayedRecursiveSizes.removeAll()
        generation = UUID()
        restoreNotice = nil
        promptRemoteOnListing = true
        selectedIDs = []
        displayedLocation = nil
        connectionState = .disconnected
        currentCapabilities = []
        sourceEntries = []
        visibleEntries = []
        visibleStatistics = PaneEntryStatistics()
        selectedStatistics = PaneEntryStatistics()
        trackedSelectedRows = []
        table.deselectAll(nil)
        refreshFullPresentation()
        collectionPresentation.applySelection(IndexSet())
        updatePresentation()
        updatePathDisplay()
        updateTabStrip()
        navigationChanged()
        loadDirectory()
        focusTable()
    }

    func updateVisibleRows(origin: PaneViewChangeOrigin? = nil, showsProgress: Bool = true) {
        guard !isUpdatingVisibleRows else { return }
        let origin = ViewChangeTurn.origin(ofPendingWork: pendingAutomationOrigin ?? origin)
        pendingChangeOrigin = origin
        visibleRowsTask?.cancel()
        visibleRowsTask = nil
        let requestID = UUID()
        visibleRowsRequestID = requestID
        let query = filterField.stringValue
        let sortValues: [PaneEntryID: String]
        if let column = PaneVisibleRows.metadataSortColumn(for: sort) {
            if column == .location && isShowingSearchResults {
                sortValues = searchPaths
            } else if column == .location {
                refreshLocationContext()
                sortValues = Dictionary(uniqueKeysWithValues: sourceEntries.map { ($0.id, locationDisplay(for: $0).text) })
            } else {
                sortValues = metadataLoader.sortValues(for: column)
            }
        } else {
            sortValues = [:]
        }
        let effectiveFilterIDs = (showOnlySelected && selectedIDs.isEmpty)
            ? Set(selectedEntries.map(\.id))
            : selectedIDs
        let input = PaneVisibleRowsInput(
            sourceEntries: sourceEntries,
            showHiddenFiles: isShowingSearchResults || showHiddenFiles,
            showOnlySelected: showOnlySelected && !branchViewAdapter.isActive,
            selectedIDs: effectiveFilterIDs,
            query: query,
            sort: sort,
            locale: Locale.current,
            recursiveSizes: recursiveSizes,
            metadataSortValues: sortValues,
            directoriesFirst: panelSettings.directoriesFirst,
            sortCaseSensitive: panelSettings.sortCaseSensitive,
            preserveInputOrder: branchViewAdapter.isActive
        )
        if !branchViewAdapter.isActive && (sourceEntries.count >= 1_000 || PaneVisibleRows.metadataSortColumn(for: sort) != nil) {
            let task = Task.detached(priority: .userInitiated) { PaneVisibleRows.prepare(input) }
            visibleRowsTask = task
            if showsProgress { displayStatus(String(localized: "Preparing view…")) }
            Task { @MainActor [weak self] in
                let prepared = await task.value
                guard let self, self.visibleRowsRequestID == requestID else { return }
                self.visibleRowsTask = nil
                self.installVisibleRows(prepared, requestID: requestID, origin: origin)
            }
            return
        }
        installVisibleRows(PaneVisibleRows.prepare(input), requestID: requestID, origin: origin)
    }

    private func installVisibleRows(_ prepared: PaneVisibleRowsResult, requestID: UUID, origin: PaneViewChangeOrigin) {
        guard visibleRowsRequestID == requestID, !isUpdatingVisibleRows else { return }
        isUpdatingVisibleRows = true
        defer { isUpdatingVisibleRows = false }
        let previousEntries = visibleEntries
        let cursorBefore = cursorEntry?.id
        let previousCursorIndex = selectionModel.cursorID.flatMap { id in
            previousEntries.firstIndex { $0.id == id }
        } ?? currentCursorIndex
        let sameLocationReload = displayedLocation == navigation.location && !branchViewAdapter.isActive
        let sourceIDs = Set(sourceEntries.map(\.id))
        let shouldSelectNeighborAfterRemoval = sameLocationReload
            && pendingSelection == nil
            && !previousEntries.isEmpty
            && !selectedIDs.isEmpty
            && selectedIDs.allSatisfy { !sourceIDs.contains($0) }
        visibleEntries = prepared.entries
        visibleStatistics = prepared.statistics
        if !usesFlatTable, let parent = parentEntry() { visibleEntries.insert(parent, at: 0) }
        if branchViewAdapter.isActive { visibleStatistics = PaneEntryStatistics(entries: visibleEntries, recursiveSizes: recursiveSizes) }
        let entriesUnchanged = sameLocationReload
            && !branchViewAdapter.isActive
            && origin == .ambient
            && visibleEntries == previousEntries
            && displayedRecursiveSizes == recursiveSizes
            && displayedCalculatingRecursiveSizeIDs == calculatingRecursiveSizeIDs
            && pendingSelection == nil
        displayedLocation = branchViewAdapter.isActive ? nil : navigation.location
        displayedRecursiveSizes = recursiveSizes
        displayedCalculatingRecursiveSizeIDs = calculatingRecursiveSizeIDs
        if entriesUnchanged {
            updateStatus()
            publishCommittedListingIfReady()
            return
        }
        if usesCollectionPresentation {
            cancelThumbnailRequests()
            refreshCollectionPresentation()
        } else {
            refreshFullPresentation()
            visibleTableRowsDidChange(Notification(name: NSView.boundsDidChangeNotification))
        }
        applySelectionFromIDs(
            neighborFallback: shouldSelectNeighborAfterRemoval ? (previousEntries, previousCursorIndex) : nil
        )
        if cursorEntry?.id != cursorBefore { cursorChanged(origin: origin) }
        updateStatus()
        table.tableColumns.forEach { column in
            let identifier = column.identifier.rawValue
            let label = PaneColumn(rawValue: identifier)?.title ?? (identifier == "path" ? String(localized: "Path") : identifier)
            let isSortColumn = isShowingSearchResults && sort.column == .location
                ? identifier == "path"
                : (identifier == "modified" ? sort.column == .date : sort.column.rawValue == identifier)
            column.title = label + (isSortColumn ? (sort.ascending ? " ▲" : " ▼") : "")
        }
        if let selection = pendingSelection {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.visibleRowsRequestID == requestID else { return }
                if self.pendingSelection?.id == selection.id {
                    self.selectPendingEntryIfAvailable()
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
    private func statusText(from summary: PaneStatusSummary) -> String {
        if let branch = summary.branch {
            let label = String(localized: branch.selectedOnly ? "Selected branch view" : "Branch view")
            let count = String.localizedStringWithFormat(String(localized: "%1$lld entries"), Int64(branch.entryCount))
            let loading = branch.isLoading ? String(localized: " scanned…") : (branch.cancelled ? String(localized: " cancelled") : "")
            let truncated = branch.truncated ? String(localized: " · Truncated at 100,000 entries") : ""
            let inaccessible = branch.inaccessiblePaths.isEmpty ? "" :
                String.localizedStringWithFormat(String(localized: " · %1$lld inaccessible directories"), Int64(branch.inaccessiblePaths.count))
            return String.localizedStringWithFormat(
                String(localized: "%1$@: %2$@%3$@%4$@%5$@"), label, count, loading, truncated, inaccessible
            )
        }
        let sizes = String.localizedStringWithFormat(
            String(localized: "Selected %1$@ of %2$@"), summary.selectedSizeText, summary.visibleSizeText
        )
        let selectedFileCount = Int64(summary.selectedFileCount).formatted(.number.locale(.current))
        let selectedFolderCount = Int64(summary.selectedFolderCount).formatted(.number.locale(.current))
        let files = String.localizedStringWithFormat(
            String(localized: "%1$@ of %2$lld files"),
            selectedFileCount, Int64(summary.visibleFileCount)
        )
        let folders = String.localizedStringWithFormat(
            String(localized: "%1$@ of %2$lld folders"),
            selectedFolderCount, Int64(summary.visibleFolderCount)
        )
        let body = String.localizedStringWithFormat(String(localized: "%1$@ · %2$@ · %3$@"), sizes, files, folders)
        let capacityText = volumeStatusAdapter.capacityText(sizeFormat: panelSettings.sizeFormat)
        let capacity = capacityText.isEmpty ? "" : String.localizedStringWithFormat(String(localized: " · %1$@"), capacityText)
        let suffix: String
        if case .archive = navigation.location { suffix = String(localized: " · read-only archive") }
        else if case .remote = navigation.location {
            suffix = String.localizedStringWithFormat(String(localized: " · %1$@"), connectionState.message)
        } else {
            suffix = ""
        }
        let filter = showOnlySelected ? String(localized: " · Showing selected only") : ""
        let notice = restoreNotice.map { String.localizedStringWithFormat(String(localized: " · Saved location unavailable: %1$@"), $0) } ?? ""
        let calculating: String
        if calculatingRecursiveSizeIDs.isEmpty {
            calculating = ""
        } else if calculatingRecursiveSizeIDs.count == 1,
                  let targetID = calculatingRecursiveSizeIDs.first,
                  let targetName = visibleEntries.first(where: { $0.id == targetID })?.name {
            calculating = String(localized: " · Calculating size of \(targetName)… (Esc to cancel)")
        } else {
            calculating = String(localized: " · Calculating size of \(calculatingRecursiveSizeIDs.count) folders… (Esc to cancel)")
        }
        let message = "\(body)\(capacity)\(suffix)\(filter)\(notice)\(calculating)"
        return watcherWarning.map {
            String.localizedStringWithFormat(String(localized: "%1$@ · Watching unavailable: %2$@"), message, $0)
        } ?? message
    }

    private func displayStatus(_ text: String, toolTip: String? = nil) {
        if status.stringValue != text { status.stringValue = text }
        if status.toolTip != toolTip { status.toolTip = toolTip }
    }

    func updateStatus() {
        fullDiskAccessButton.isHidden = !showsFullDiskAccessPrompt
        if let listingError { displayStatus(listingError); return }
        let summary = PaneStatusModel.summary(visible: visibleStatistics, selected: selectedStatistics,
                                              sizeFormat: panelSettings.sizeFormat, branch: branchViewAdapter.status)
        displayStatus(statusText(from: summary), toolTip: summary.toolTip)
    }

    func selectGroup(pattern: String, selecting: Bool) {
        let matcher = FileNamePattern.Matcher(patterns: pattern)
        var indexes = currentSelectedIndexes
        for (row, entry) in visibleEntries.enumerated() where entry.name != ".." && matcher.matches(entry.name) {
            if selecting { indexes.insert(row) } else { indexes.remove(row) }
        }
        setSelectedRows(indexes)
        updateStatus()
        announceMarkedSelection()
    }
    @discardableResult
    func selectEntries(named names: Set<String>, extendSelection: Bool = false) -> [String] {
        guard !hasAmbiguousName(in: names) else { return names.sorted() }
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
            collectionPresentation.scrollToItem(at: firstRow)
        }
        announceMarkedSelection()
        return names.subtracting(foundNames).sorted()
    }

    func deselectEntries(named names: Set<String>) {
        guard !hasAmbiguousName(in: names) else { return }
        var indexes = currentSelectedIndexes
        for (row, entry) in visibleEntries.enumerated() where names.contains(entry.name) { indexes.remove(row) }
        setSelectedRows(indexes)
        announceMarkedSelection()
    }

    func selectAllVisibleEntries() {
        setSelectedRows(IndexSet(visibleEntries.indices.filter { visibleEntries[$0].name != ".." }))
        announceMarkedSelection()
    }
    func deselectAllEntries() {
        resetShiftSession()
        selectionModel.clearMarks()
        syncPresentationSelectionAndCursor(scrollTo: nil, notifyCursorChanged: true)
        if showOnlySelected { updateVisibleRows() }
        announceMarkedSelection()
    }
    func invertSelection() {
        let selected = currentSelectedIndexes
        var indexes = IndexSet()
        for row in visibleEntries.indices where visibleEntries[row].name != ".." && !selected.contains(row) { indexes.insert(row) }
        setSelectedRows(indexes)
        updateStatus()
        announceMarkedSelection()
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
    private func navigate(_ action: NavigationAction, changeOrigin: PaneViewChangeOrigin? = nil) {
        do {
            let origin = navigation.location
            guard let plan = try navigation.prepare(action) else { return }
            if origin != plan.destination {
                let location = router.displayString(for: plan.destination)
                NSAccessibility.post(element: table, notification: .announcementRequested,
                                     userInfo: [.announcement: String(localized: "Location changed to \(location)"),
                                                .priority: NSAccessibilityPriorityLevel.medium.rawValue])
            }
            loadDirectory(using: plan, selecting: navigationSelectionName(for: plan, from: origin), origin: changeOrigin)
        } catch {
            setStatus(error.localizedDescription)
        }
    }

    private var accessibilityPaneLabel: String {
        let side = String(localized: paneID == "left" ? "Left pane" : "Right pane")
        return "\(side), \(router.displayString(for: navigation.location))"
    }
    func searchDisplayTitle(for tabID: UUID) -> String? {
        guard let results = searchResultsByTab[tabID] else { return nil }
        return String(localized: "Search results") + " · " + results.query + " · " + results.roots.map(\.path).joined(separator: ", ")
    }

    private func updatePathDisplay() {
        guard isViewLoaded else { return }
        exitSearchButton.isHidden = !isShowingSearchResults
        filterWidthConstraint?.constant = filterWidth
        let searchTitle = searchDisplayTitle(for: tabs.activeID)
        pathField.cell?.lineBreakMode = isShowingSearchResults ? .byTruncatingTail : .byTruncatingHead
        if pathField.currentEditor() == nil {
            pathField.stringValue = searchTitle ?? displayedPath(for: navigation.location)
            pathField.setAccessibilityValue(pathField.stringValue)
        }
        table.setAccessibilityLabel(searchTitle.map { accessibilityPaneLabel + ", " + $0 } ?? accessibilityPaneLabel)
        let router = self.router
        locationMenuAdapter.render(location: navigation.location,
                                   recentLocations: navigation.recentLocations,
                                   sizeFormat: panelSettings.sizeFormat,
                                   displayString: { router.displayString(for: $0) })
        pathField.toolTip = searchTitle ?? locationMenuAdapter.currentLocationToolTip
    }
    private func displayedPath(for location: PaneLocation) -> String {
        guard case .local(let url) = location else { return router.displayString(for: location) }
        let path = url.standardizedFileURL.path
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        guard path == home || path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
    }



    private func updateTabStrip() {
        guard isViewLoaded else { return }
        let router = self.router
        let browsableVolumes = NetworkVolumeMounter.mountedVolumes().filter(\.isBrowsable)
        let localHost = NetworkVolumeMounter.localHostDisplayName()
        let locationMenu = self.locationMenuAdapter
        tabStripAdapter.render(
            navigations: tabs.navigations,
            activeIndex: tabs.activeIndex,
            titleOverride: { self.searchDisplayTitle(for: self.tabs.ids[$0]) },
            displayString: { router.displayString(for: $0) },
            toolTip: { location in
                locationMenu?.locationToolTip(
                    for: location,
                    displayString: { router.displayString(for: $0) },
                    volumes: browsableVolumes,
                    localHost: localHost
                ) ?? router.displayString(for: location)
            }
        )
        tabStripAdapter.view.isHidden = tabs.navigations.count < 2
        if !tabStripAdapter.view.isHidden {
            activateWidthConstraint(tabStripWidthConstraint, for: tabStripAdapter.view)
        }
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
                  self.watchState.takePending(for: token) != nil else { return }
            self.watchRefreshTask = nil
            self.watchRefreshToken = nil
            self.loadDirectory(origin: .ambient, showsProgress: false)
        }
    }

    private func loadDirectory(using plan: NavigationPlan? = nil, selecting selectionName: String? = nil,
                               origin: PaneViewChangeOrigin? = nil, showsProgress: Bool = true) {
        if plan != nil {
            navigationRequestID = UUID()
            pendingSelection = nil
        }
        // An ambient refresh that restarts a pending user navigation carries that navigation's origin.
        let carriesUserNavigation = hasPendingLocationChange && pendingChangeOrigin == .user && origin != .automation
        let inheritedOrigin = plan == nil ? (carriesUserNavigation ? .user : pendingAutomationOrigin) : nil
        let origin = ViewChangeTurn.origin(ofPendingWork: inheritedOrigin ?? origin)
        pendingChangeOrigin = origin
        if branchViewAdapter.isActive {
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
        let listingRequest = plan.map { listingModel.begin($0, selecting: selectionName) }
            ?? listingModel.beginRefresh(selecting: selectionName)
        self.listingRequest = listingRequest
        let feed = listingRequest.isNavigation ? nil : searchResults
        let isNavigation = listingRequest.destination != navigation.location
        if isNavigation || origin == .user {
            cancelRecursiveSizeCalculation(notifyStatus: false)
            if isNavigation {
                recursiveSizes.removeAll()
                displayedRecursiveSizes.removeAll()
            }
        }
        let tabID = tabs.activeID
        let isRestore = restoreTracker.beginLoad(tab: tabID, destination: listingRequest.destination, isReload: plan == nil)
        if isNavigation, !isRestore { restoreNotice = nil }
        if isNavigation { stopWatching() }
        isListing = true
        pendingListingPublication = false
        let request = UUID()
        generation = request
        metadataLoader.invalidateRequests()
        let destination = listingRequest.destination
        if showsProgress {
            listingError = nil
            showsFullDiskAccessPrompt = false
            fullDiskAccessButton.isHidden = true
        }
        refreshVolumeCapacity(for: destination)
        if showsProgress {
            let loading = isNavigation
                ? String(localized: "Loading \(router.displayString(for: destination))…", comment: "Pane status while a listing loads.")
                : String(localized: "Loading…", comment: "Pane status while a listing loads.")
            displayStatus(loading)
        }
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
                    updateVisibleRows(origin: origin, showsProgress: showsProgress)
                    setStatus(connectionState.message)
                    let shouldPrompt = promptRemoteOnListing
                    promptRemoteOnListing = false
                    if shouldPrompt { onReconnectRemote?(profileID) }
                    return
                }
                promptRemoteOnListing = false
            }
            do {
                let listing: PaneListing
                if let feed { listing = try await feed.listing() }
                else { listing = try await router.list(destination) }
                guard !Task.isCancelled, generation == request else { return }
                let didCommitListing = listingModel.commit(listingRequest, listing: listing)
                guard didCommitListing else {
                    isListing = false
                    pendingListingPublication = false
                    self.listingRequest = nil
                    return
                }
                listingError = nil
                showsFullDiskAccessPrompt = false
                let leavingSearch = isShowingSearchResults && feed == nil
                if leavingSearch {
                    searchResultsByTab[tabID] = nil
                    searchPaths.removeAll()
                    showOnlySelected = false
                    selectionModel = PaneSelectionModel()
                    displayedLocation = nil
                }
                let didChangeLocation = listingModel.navigation.location != tabs.activeNavigation.location || leavingSearch
                tabs.activeNavigation = listingModel.navigation
                if didChangeLocation { filterField.stringValue = "" }
                if didChangeLocation {
                    refreshFullPresentation()
                    refreshVolumeCapacity(for: navigation.location)
                    updatePathDisplay()
                    updateTabStrip()
                    navigationChanged(origin: origin)
                }
                if isRestore { restoreTracker.loadCommitted(tab: tabID) }
                pendingListingPublication = true
                self.listingRequest = nil
                connectionState = listing.connectionState
                currentCapabilities = listing.capabilities
                if feed != nil {
                    let marks = SearchSourcePins(selectionModel.selectedEntries(in: sourceEntries))
                    selectedIDs = searchResultsByTab[tabID]?.recordListing(listing, preserving: marks) ?? []
                    searchPaths = Dictionary(uniqueKeysWithValues: listing.entries.compactMap { entry in
                        guard case .local(let url) = entry.reference else { return nil }
                        return (entry.id, url.deletingLastPathComponent().path)
                    })
                }
                sourceEntries = listing.entries
                if leavingSearch { updatePresentation() }
                if currentCapabilities.contains(.watch), watchToken == nil { startWatching(navigation.location) }
                else if !currentCapabilities.contains(.watch) { stopWatching() }
                if let name = listingRequest.cursorTargetName { pendingSelection = PendingSelection(target: .name(name), origin: origin) }
                updateVisibleRows(origin: origin, showsProgress: showsProgress)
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
                if isRestore, restoreUnavailableLocation(destination, tab: tabID, error: error, origin: origin) { return }
                updatePathDisplay()
                listingError = String.localizedStringWithFormat(
                    String(localized: "%1$@: %2$@"), router.displayString(for: destination), error.localizedDescription
                )
                showsFullDiskAccessPrompt = {
                    if case .local = destination,
                       FullDiskAccessInspector.isPermissionDeniedError(error),
                       fullDiskAccessStatusProvider() == .notGranted {
                        return true
                    }
                    return false
                }()
                updateStatus()
                if !isShowingSearchResults, watchToken == nil { startWatching(navigation.location) }
            }
        }
    }

    /// Moves a pane whose saved location can no longer be listed at launch to the nearest available
    /// location; ordinary navigation failures keep the pane where it was.
    private func restoreUnavailableLocation(_ failed: PaneLocation, tab: UUID, error: Error, origin: PaneViewChangeOrigin) -> Bool {
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let isMissing = PaneRestoreFallback.isLocationMissing(failed, error: error)
        guard let fallback = restoreTracker.loadFailed(tab: tab, location: failed, isMissing: isMissing, home: home)
        else { return false }
        if restoreNotice == nil { restoreNotice = router.displayString(for: failed) }
        navigate(.openLocation(fallback), changeOrigin: origin)
        return true
    }
}

extension PaneEntry {
    var isDirectory: Bool { kind == .directory }
}


private extension PaneConnectionState {
    var message: String {
        switch self {
        case .notApplicable: return ""
        case .disconnected: return String(localized: "Remote location disconnected — reconnect to browse.", comment: "Remote pane connection state.")
        case .connecting: return String(localized: "Connecting to remote location…", comment: "Remote pane connection state.")
        case .connected: return String(localized: "Connected.", comment: "Remote pane connection state.")
        case .failed(let error): return String(localized: "Remote connection failed: \(error)", comment: "Remote pane connection state.")
        }
    }
}


@MainActor
private final class PaneRootView: AppearanceAwareBackgroundView {
    var workspaceAppearance = WorkspaceAppearance() {
        didSet { background = workspaceAppearance.palette.chrome ?? .windowBackgroundColor }
    }
    var onEffectiveAppearanceChanged: (() -> Void)?
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onEffectiveAppearanceChanged?()
    }
    var isActivePane = false {
        didSet { needsDisplay = true }
    }

    override func updateLayer() {
        super.updateLayer()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let native = workspaceAppearance.theme.usesNativeStyle
            layer?.cornerRadius = native ? 8 : 3
            layer?.borderWidth = native ? (isActivePane ? 1 : 0) : (isActivePane ? 2 : 1)
            let accent = workspaceAppearance.palette.accent ?? .controlAccentColor
            layer?.borderColor = (isActivePane ? accent : NSColor.separatorColor).cgColor
        }
    }
}






