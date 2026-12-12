import AppKit
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers
import WscommanderCore

@MainActor
final class CollectionPanePresentationAdapter: NSObject, PanePresentationAdapter,
                                                NSCollectionViewDataSource, NSCollectionViewDelegate {
    private let collectionView = CommanderPaneCollectionView()
    private let layout = NSCollectionViewFlowLayout()
    let scrollView = NSScrollView()
    let thumbnailControls = NSStackView()
    let thumbnailSizeSlider = NSSlider(value: 96, minValue: 64, maxValue: 192, target: nil, action: nil)
    let thumbnailSizeLabel = NSTextField(labelWithString: String(localized: "96 px"))
    var onSelectionChanged: ((IndexSet) -> Void)?
    var onThumbnailSizeChanged: (() -> Void)?
    var onActivate: (() -> Void)?
    var onForwardKey: ((NSEvent) -> Void)?
    var onForwardKeyUp: ((NSEvent) -> Void)?
    var onBeginCommandDrag: ((Int) -> Bool)?
    var onUpdateCommandDrag: ((Int) -> Void)?
    var onBeginShiftDrag: ((Int) -> Bool)?
    var onUpdateShiftDrag: ((Int) -> Void)?
    var onCancelDragSelection: (() -> Void)?
    var onEndDragMark: (() -> Void)?
    /// Called for a right-click with the clicked item index, or nil for empty space.
    var onContextMenu: ((Int?) -> NSMenu?)? {
        get { collectionView.onContextMenu }
        set { collectionView.onContextMenu = newValue }
    }
    var rowsPerColumn: Int {
        max(1, Int(collectionView.bounds.height / max(layout.itemSize.height, 1)))
    }
    var columnsPerRow: Int {
        let width = collectionView.bounds.width
        let itemWidth = max(1, layout.itemSize.width)
        let spacing = max(0, layout.minimumInteritemSpacing)
        return max(1, Int((width + spacing) / (itemWidth + spacing)))
    }

    private var git: GitSnapshot?
    func updateGit(_ value: GitSnapshot?) {
        git = value
        for item in collectionView.visibleItems() {
            guard let item = item as? PaneCollectionViewItem,
                  let row = collectionView.indexPath(for: item)?.item,
                  let snapshot, snapshot.entries.indices.contains(row) else { continue }
            let entry = snapshot.entries[row]
            item.applyGit(value?.badge(for: entry.name), to: entry)
        }
    }

    private var snapshot: PanePresentationSnapshot?
    private var palette: WorkspacePalette?
    private var titleFont = NSFont.systemFont(ofSize: 12)
    private var defaultBackgroundColors: [NSColor] = []
    private var thumbnailCache = ThumbnailLRUCache(maximumEntries: 256)
    private var thumbnailRequests: [PaneEntryID: ThumbnailRequest] = [:]

    override init() {
        super.init()
        defaultBackgroundColors = collectionView.backgroundColors
        collectionView.onActivate = { [weak self] in self?.onActivate?() }
        collectionView.onForwardKey = { [weak self] event in self?.onForwardKey?(event) }
        collectionView.onForwardKeyUp = { [weak self] event in self?.onForwardKeyUp?(event) }
        collectionView.onBeginCommandDrag = { [weak self] item in self?.onBeginCommandDrag?(item) ?? false }
        collectionView.onUpdateCommandDrag = { [weak self] item in self?.onUpdateCommandDrag?(item) }
        collectionView.onBeginShiftDrag = { [weak self] item in self?.onBeginShiftDrag?(item) ?? false }
        collectionView.onUpdateShiftDrag = { [weak self] item in self?.onUpdateShiftDrag?(item) }
        collectionView.onCancelDragSelection = { [weak self] in self?.onCancelDragSelection?() }
        collectionView.onEndDragMark = { [weak self] in self?.onEndDragMark?() }
        collectionView.collectionViewLayout = layout
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = true
        collectionView.register(PaneCollectionViewItem.self,
                                forItemWithIdentifier: PaneCollectionViewItem.reuseIdentifier)
        scrollView.documentView = collectionView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        layout.scrollDirection = .vertical
        layout.minimumLineSpacing = 8
        layout.minimumInteritemSpacing = 8
        layout.itemSize = NSSize(width: 180, height: 20)
        thumbnailControls.orientation = .horizontal
        thumbnailControls.alignment = .centerY
        thumbnailControls.spacing = 8
        thumbnailSizeSlider.controlSize = .small
        thumbnailSizeSlider.isContinuous = true
        thumbnailSizeSlider.setAccessibilityLabel(String(localized: "Thumbnail size"))
        thumbnailSizeSlider.setAccessibilityHelp(String(localized: "Adjust the thumbnail size"))
        thumbnailSizeSlider.target = self
        thumbnailSizeSlider.action = #selector(thumbnailSizeChanged(_:))
        thumbnailControls.addArrangedSubview(NSTextField(labelWithString: String(localized: "Thumbnail size")))
        thumbnailControls.addArrangedSubview(thumbnailSizeSlider)
        thumbnailControls.addArrangedSubview(thumbnailSizeLabel)
        thumbnailControls.isHidden = true
    }

    var rootView: NSView { scrollView }
    var focusView: NSView { collectionView }
    var cursorID: PaneEntryID? {
        snapshot?.cursorID ?? snapshot.flatMap { snap in
            guard let row = collectionView.selectionIndexPaths.map(\.item).min(),
                  snap.entries.indices.contains(row) else { return nil }
            return snap.entries[row].id
        }
    }

    func updateSelectionState(markedIDs: Set<PaneEntryID>, cursorID: PaneEntryID?) {
        guard snapshot != nil else { return }
        snapshot?.selectedIDs = markedIDs
        snapshot?.cursorID = cursorID
        let showCursorHighlight = markedIDs.isEmpty
        for item in collectionView.visibleItems() {
            guard let entryItem = item as? PaneCollectionViewItem, let id = entryItem.entryID else { continue }
            entryItem.isMarked = markedIDs.contains(id)
            entryItem.isCursor = (cursorID == id)
            entryItem.usesCursorFillWhenUnmarked = showCursorHighlight
        }
    }

    func render(_ snapshot: PanePresentationSnapshot) {
        let appearance = snapshot.settings.workspaceAppearance
        if palette != appearance.palette {
            palette = appearance.palette
            collectionView.backgroundColors = appearance.palette.list.map { [$0] } ?? defaultBackgroundColors
        }
        let typography = PaneTypography(snapshot.settings)
        titleFont = typography.regular
        self.snapshot = snapshot
        collectionView.setAccessibilityIdentifier("pane-\(snapshot.paneID)-collection-view")
        collectionView.mode = snapshot.mode
        let brief = snapshot.mode == .brief && !snapshot.isBranchView
        layout.scrollDirection = brief ? .horizontal : .vertical
        if brief {
            layout.itemSize = NSSize(width: 180, height: snapshot.rowHeight)
        } else {
            let size = CGFloat(thumbnailSizeSlider.doubleValue)
            layout.itemSize = NSSize(width: size + 16, height: size + max(48, typography.lineHeight * 2 + 12))
        }
        scrollView.hasVerticalScroller = !brief
        scrollView.hasHorizontalScroller = brief
        if case .local = snapshot.location {
            thumbnailSizeSlider.isEnabled = true
            thumbnailSizeLabel.stringValue = String.localizedStringWithFormat(
                String(localized: "%1$lld px"), Int64(thumbnailSizeSlider.doubleValue)
            )
        } else {
            thumbnailSizeSlider.isEnabled = false
            thumbnailSizeLabel.stringValue = String(localized: "Icons only")
        }
        layout.invalidateLayout()
        collectionView.reloadData()
    }

    var selectedIndexes: IndexSet {
        IndexSet(collectionView.selectionIndexPaths.compactMap { $0.section == 0 ? $0.item : nil })
    }

    func applySelection(_ selection: Set<PaneEntryID>) {
        guard let snapshot else { return }
        let matching = IndexSet(snapshot.entries.indices.filter { selection.contains(snapshot.entries[$0].id) })
        let indexes = matching.isEmpty && !snapshot.entries.isEmpty ? IndexSet(integer: 0) : matching
        applySelection(indexes)
    }

    func applySelection(_ indexes: IndexSet) {
        let target = Set(indexes.map { IndexPath(item: $0, section: 0) })
        if collectionView.selectionIndexPaths != target {
            collectionView.selectionIndexPaths = target
        }
    }

    func scrollToItem(at row: Int) {
        let position: NSCollectionView.ScrollPosition = snapshot?.mode == .brief
            ? .centeredHorizontally : .nearestVerticalEdge
        collectionView.scrollToItems(at: [IndexPath(item: row, section: 0)], scrollPosition: position)
    }

    func isItemVisible(at row: Int) -> Bool {
        guard let attributes = collectionView.layoutAttributesForItem(at: IndexPath(item: row, section: 0)) else { return false }
        return collectionView.visibleRect.intersects(attributes.frame)
    }

    func setNextFocusView(_ view: NSView?) {
        collectionView.nextKeyView = view
    }

    func cancelAll() {
        for request in thumbnailRequests.values { QLThumbnailGenerator.shared.cancel(request.request) }
        thumbnailRequests.removeAll()
    }

    func cancelThumbnail(for id: PaneEntryID) {
        guard let pending = thumbnailRequests.removeValue(forKey: id) else { return }
        QLThumbnailGenerator.shared.cancel(pending.request)
    }

    func numberOfSections(in collectionView: NSCollectionView) -> Int { 1 }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        snapshot?.entries.count ?? 0
    }

    func collectionView(_ collectionView: NSCollectionView,
                        itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: PaneCollectionViewItem.reuseIdentifier,
                                           for: indexPath) as! PaneCollectionViewItem
        guard let snapshot, snapshot.entries.indices.contains(indexPath.item) else { return item }
        item.configure(entry: snapshot.entries[indexPath.item], mode: snapshot.mode,
                       thumbnailSize: CGFloat(thumbnailSizeSlider.doubleValue), paneID: snapshot.paneID,
                       palette: palette, font: titleFont,
                       isMarked: snapshot.selectedIDs.contains(snapshot.entries[indexPath.item].id),
                       isCursor: snapshot.cursorID == snapshot.entries[indexPath.item].id,
                       usesCursorFillWhenUnmarked: snapshot.selectedIDs.isEmpty)
        let entry = snapshot.entries[indexPath.item]
        item.applyGit(git?.badge(for: entry.name), to: entry)
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, willDisplay item: NSCollectionViewItem,
                        forRepresentedObjectAt indexPath: IndexPath) {
        guard let snapshot, snapshot.mode == .thumbnails, !snapshot.isBranchView,
              snapshot.entries.indices.contains(indexPath.item),
              let item = item as? PaneCollectionViewItem else { return }
        requestThumbnail(for: snapshot.entries[indexPath.item], row: indexPath.item, in: item,
                         paneID: snapshot.paneID)
    }

    func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem,
                        forRepresentedObjectAt indexPath: IndexPath) {
        guard let item = item as? PaneCollectionViewItem, let id = item.entryID else { return }
        cancelThumbnail(for: id)
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        onSelectionChanged?(selectedIndexes)
    }

    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        onSelectionChanged?(selectedIndexes)
    }

    @objc private func thumbnailSizeChanged(_ sender: NSSlider) {
        cancelAll()
        onThumbnailSizeChanged?()
    }

    private func requestThumbnail(for entry: PaneEntry, row: Int, in item: PaneCollectionViewItem, paneID: String) {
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
            scale: collectionView.window?.backingScaleFactor ?? 1,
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
                guard let snapshot = self.snapshot, snapshot.mode == .thumbnails, !snapshot.isBranchView,
                      snapshot.entries.indices.contains(row), snapshot.entries[row].id == entry.id,
                      let visibleItem = self.collectionView.item(at: IndexPath(item: row, section: 0)) as? PaneCollectionViewItem,
                      let image = NSImage(data: imageData) else { return }
                visibleItem.showThumbnail(image, paneID: snapshot.paneID)
            }
        }
    }
}

@MainActor
final class CommanderPaneCollectionView: NSCollectionView {
    var mode: PaneViewMode = .full
    var onActivate: (() -> Void)?
    var onForwardKey: ((NSEvent) -> Void)?
    var onForwardKeyUp: ((NSEvent) -> Void)?
    var onContextMenu: ((Int?) -> NSMenu?)?
    var onBeginCommandDrag: ((Int) -> Bool)?
    var onUpdateCommandDrag: ((Int) -> Void)?
    var onBeginShiftDrag: ((Int) -> Bool)?
    var onUpdateShiftDrag: ((Int) -> Void)?
    var onCancelDragSelection: (() -> Void)?
    var onEndDragMark: (() -> Void)?
    override var acceptsFirstResponder: Bool { true }

    override func menu(for event: NSEvent) -> NSMenu? {
        let item = indexPathForItem(at: convert(event.locationInWindow, from: nil))?.item
        return onContextMenu?(item) ?? super.menu(for: event)
    }

    override func mouseDown(with event: NSEvent) {
        onActivate?()
        if window?.firstResponder !== self {
            window?.makeFirstResponder(self)
        }
        let point = convert(event.locationInWindow, from: nil)
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if !modifiers.contains(.control),
           let itemIndex = indexPathForItem(at: point)?.item {
            if modifiers.contains(.command), onBeginCommandDrag?(itemIndex) == true {
                trackItemRangeDrag(startingEvent: event, initialItem: itemIndex) { [weak self] hoveredItem in
                    self?.onUpdateCommandDrag?(hoveredItem)
                }
                return
            }
            if modifiers.contains(.shift), onBeginShiftDrag?(itemIndex) == true {
                trackItemRangeDrag(startingEvent: event, initialItem: itemIndex) { [weak self] hoveredItem in
                    self?.onUpdateShiftDrag?(hoveredItem)
                }
                return
            }
        }
        super.mouseDown(with: event)
    }

    private func trackItemRangeDrag(startingEvent: NSEvent, initialItem: Int, onUpdateItem: (Int) -> Void) {
        var lastItem = initialItem
        var lastEvent = startingEvent
        var cancelled = false

        while true {
            let currentPoint = convert(lastEvent.locationInWindow, from: nil)
            let outsideVisible = !visibleRect.contains(currentPoint)
            let deadline = outsideVisible ? Date(timeIntervalSinceNow: 0.03) : .distantFuture
            guard let nextEvent = window?.nextEvent(
                matching: [.leftMouseDragged, .leftMouseUp, .keyDown],
                until: deadline,
                inMode: .eventTracking,
                dequeue: true
            ) else {
                if lastEvent.timestamp == 0 || (NSEvent.pressedMouseButtons & 1) == 0 {
                    break
                }
                autoscroll(with: lastEvent)
                if let hoveredItem = clampedHoveredItem(for: lastEvent), hoveredItem != lastItem {
                    lastItem = hoveredItem
                    onUpdateItem(hoveredItem)
                }
                continue
            }

            if nextEvent.type == .leftMouseUp {
                break
            }
            if nextEvent.type == .keyDown {
                if nextEvent.keyCode == 53 {
                    cancelled = true
                    break
                }
                continue
            }

            lastEvent = nextEvent
            autoscroll(with: nextEvent)
            if let hoveredItem = clampedHoveredItem(for: nextEvent), hoveredItem != lastItem {
                lastItem = hoveredItem
                onUpdateItem(hoveredItem)
            }
        }

        if cancelled {
            onCancelDragSelection?()
        } else {
            onEndDragMark?()
        }
    }

    private func clampedHoveredItem(for event: NSEvent) -> Int? {
        let point = convert(event.locationInWindow, from: nil)
        let clampedX = min(max(point.x, bounds.minX + 1), max(bounds.minX + 1, bounds.maxX - 1))
        let clampedY = min(max(point.y, bounds.minY + 1), max(bounds.minY + 1, bounds.maxY - 1))
        return indexPathForItem(at: NSPoint(x: clampedX, y: clampedY))?.item
    }

    override func keyDown(with event: NSEvent) {
        onActivate?()
        if let onForwardKey {
            onForwardKey(event)
        } else {
            super.keyDown(with: event)
        }
    }

    override func keyUp(with event: NSEvent) {
        if let onForwardKeyUp {
            onForwardKeyUp(event)
        } else {
            super.keyUp(with: event)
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
    private var palette: WorkspacePalette?
    var isMarked = false {
        didSet { if isMarked != oldValue { updateSelectionAppearance() } }
    }
    var isCursor = false {
        didSet { if isCursor != oldValue { updateSelectionAppearance() } }
    }
    var usesCursorFillWhenUnmarked = true {
        didSet { if usesCursorFillWhenUnmarked != oldValue { updateSelectionAppearance() } }
    }

    override var isSelected: Bool {
        didSet { updateSelectionAppearance() }
    }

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
        palette = nil
        isMarked = false
        isCursor = false
        usesCursorFillWhenUnmarked = true
        updateSelectionAppearance()
        thumbnailImageView.image = nil
        thumbnailImageView.isHidden = false
    }

    func configure(entry: PaneEntry, mode: PaneViewMode, thumbnailSize: CGFloat, paneID: String,
                   palette: WorkspacePalette?, font: NSFont,
                   isMarked: Bool, isCursor: Bool, usesCursorFillWhenUnmarked: Bool) {
        self.entryID = entry.id
        self.paneID = paneID
        entryName = entry.name
        self.palette = palette
        self.isMarked = entry.name != ".." && isMarked
        self.isCursor = isCursor
        self.usesCursorFillWhenUnmarked = usesCursorFillWhenUnmarked
        titleLabel.font = font
        updateSelectionAppearance()
        stack.orientation = mode == .thumbnails ? .vertical : .horizontal
        stack.alignment = mode == .thumbnails ? .centerX : .centerY
        stack.spacing = mode == .thumbnails ? 6 : 4
        thumbnailImageView.isHidden = mode == .brief
        titleLabel.maximumNumberOfLines = mode == .brief ? 1 : 2
        titleLabel.alignment = mode == .thumbnails ? .center : .left
        thumbnailImageView.setAccessibilityLabel(String(localized: "Icon for \(entry.name)"))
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
        thumbnailImageView.image = NSImage(
            systemSymbolName: icon,
            accessibilityDescription: String.localizedStringWithFormat(String(localized: "Icon for %1$@"), entry.name)
        )
        thumbnailWidthConstraint?.constant = thumbnailSize
        thumbnailHeightConstraint?.constant = thumbnailSize
        view.setAccessibilityIdentifier("pane-\(paneID)-item-\(entry.name)")
    }

    func applyGit(_ badge: GitBadge?, to entry: PaneEntry) {
        let color = (entry.isDirectory && entry.name != "..")
            ? (palette?.folderText ?? palette?.text ?? .labelColor)
            : (palette?.text ?? .labelColor)
        titleLabel.textColor = badge == .ignored ? color.withAlphaComponent(0.55) : color
        let prefix = badge.map { $0 == .ignored ? "" : "[" + $0.symbol + "] " } ?? ""
        titleLabel.stringValue = prefix + entry.displayName
        titleLabel.setAccessibilityLabel(entry.displayName)
        titleLabel.setAccessibilityHelp(badge?.label)
        view.toolTip = badge?.label ?? (entry.networkVolumeLabel == nil ? nil : entry.displayName)
    }

    func showThumbnail(_ image: NSImage, paneID: String) {
        thumbnailImageView.image = image
        thumbnailImageView.setAccessibilityIdentifier("thumbnail-real-\(paneID)-\(entryName)")
    }

    private func updateSelectionAppearance() {
        let markColor = palette?.markedRow ?? palette?.accent ?? .controlAccentColor
        let borderColor = palette?.cursorBorder ?? palette?.accent ?? .controlAccentColor
        let fill: CGColor?
        if isMarked || (isSelected && !usesCursorFillWhenUnmarked) {
            fill = markColor.withAlphaComponent(0.30).cgColor
        } else if isCursor && usesCursorFillWhenUnmarked || isSelected {
            fill = (palette?.accent ?? .controlAccentColor).withAlphaComponent(0.24).cgColor
        } else {
            fill = nil
        }
        stack.wantsLayer = fill != nil || isCursor
        stack.layer?.cornerRadius = 6
        stack.layer?.backgroundColor = fill
        stack.layer?.borderWidth = isCursor ? 1.5 : 0
        stack.layer?.borderColor = isCursor ? borderColor.withAlphaComponent(0.90).cgColor : nil
    }
}

private struct ThumbnailRequest {
    let id: UUID
    let request: QLThumbnailGenerator.Request
}

private func pngData(from image: CGImage) -> Data? {
    let mutableData = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(mutableData, UTType.png.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return mutableData as Data
}
