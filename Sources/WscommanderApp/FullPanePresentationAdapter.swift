import AppKit
import UniformTypeIdentifiers
import WscommanderCore

@MainActor
struct PanePresentationSnapshot {
    let paneID: String
    let location: PaneLocation
    let entries: [PaneEntry]
    var selectedIDs: Set<PaneEntryID>
    var cursorID: PaneEntryID?
    var recursiveSizes: [PaneEntryID: Int64]
    var calculatingRecursiveSizeIDs: Set<PaneEntryID> = []
    var recursiveSizeProgress: [PaneEntryID: Int64] = [:]
    let branchPaths: [PaneEntryID: String]
    let cutEntryIDs: Set<PaneEntryID>
    let settings: PanelSettings
    let mode: PaneViewMode
    let isBranchView: Bool
    let rowHeight: CGFloat
    var columnLayouts = PaneColumnLayouts()
    let metadataValue: (PaneEntry, PaneColumn) -> String
    var locationValue: (PaneEntry) -> PaneEntryLocationDisplay = { _ in PaneEntryLocationDisplay(text: "", toolTip: nil) }

    var columnLayout: PaneColumnLayout {
        columnLayouts.layout(for: location, migrationColumns: settings.columns(forPaneID: paneID))
    }

    var hasColumnOverride: Bool { columnLayouts.hasOverride(for: location) }
}

@MainActor
protocol PanePresentationAdapter: AnyObject {
    var rootView: NSView { get }
    var focusView: NSView { get }
    var cursorID: PaneEntryID? { get }
    func render(_ snapshot: PanePresentationSnapshot)
    func applySelection(_ selection: Set<PaneEntryID>)
    func setNextFocusView(_ view: NSView?)
}

@MainActor
final class FullPanePresentationAdapter: NSObject, PanePresentationAdapter, @preconcurrency NSTableViewDataSource, NSTableViewDelegate {
    let tableView = CommanderTableView()
    let scrollView = NSScrollView()
    var onColumnLayoutEdit: ((SettingsMutation) -> Bool)?
    var onSort: ((SortColumn) -> Void)?
    var onSelectionChanged: ((IndexSet) -> Void)?
    var onWriteRows: ((IndexSet, NSPasteboard) -> Bool)?
    var onValidateDrop: ((NSDraggingInfo, Int, NSTableView.DropOperation) -> NSDragOperation)?
    var onAcceptDrop: ((NSDraggingInfo, Int, NSTableView.DropOperation) -> Bool)?
    /// Called for a right-click with the clicked row, or nil for empty space.
    var onContextMenu: ((Int?) -> NSMenu?)? {
        get { tableView.onContextMenu }
        set { tableView.onContextMenu = newValue }
    }

    private var git: GitSnapshot?
    func updateGit(_ value: GitSnapshot?) {
        git = value
        let rows = tableView.rows(in: tableView.visibleRect)
        guard rows.length > 0, let column = tableView.tableColumns.firstIndex(where: { $0.identifier.rawValue == "name" }) else { return }
        tableView.reloadData(forRowIndexes: IndexSet(integersIn: rows.location..<NSMaxRange(rows)),
                             columnIndexes: IndexSet(integer: column))
    }

    private var snapshot: PanePresentationSnapshot?
    private var appearance: WorkspaceAppearance?
    private var palette: WorkspacePalette? { appearance?.palette }
    private var defaultTableBackground: NSColor!
    private var defaultScrollBackground: NSColor!
    private var mountedVolumes: [MountedVolume] = []
    private var configuredLocation: PaneLocation?
    private var configuredLayout: PaneColumnLayout?
    private var configuredBranchView = false
    private var configuredDateFormat: PanelDateFormat?
    private var configuredCustomDateFormat: String?
    private(set) var metadataColumns: Set<PaneColumn> = []
    private var usesDateOnlyFormat = false
    private var isTrackingHeader = false
    private var headerEditInvalidated = false
    private var isRestoringSelection = false
    private let modifiedDateFormatter = DateFormatter()
    private var regularRowFont = NSFont.systemFont(ofSize: 12)
    private var monospacedRowFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private var monospacedDigitRowFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    private var localIconCache: [String: NSImage] = [:]

    override init() {
        super.init()
        defaultTableBackground = tableView.backgroundColor
        defaultScrollBackground = scrollView.backgroundColor
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.contentView.postsBoundsChangedNotifications = true
        tableView.allowsMultipleSelection = true
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        tableView.style = .fullWidth
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.intercellSpacing = NSSize(width: 1, height: 0)
        tableView.selectionHighlightStyle = .regular
        tableView.allowsColumnReordering = true
        let header = PaneColumnHeaderView(frame: tableView.headerView?.frame ?? .zero)
        header.trackEdit = { [weak self] track in
            if let self { self.trackHeaderEdit(track) } else { track() }
        }
        tableView.headerView = header
        scrollView.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(viewportDidResize(_:)),
                                               name: NSView.frameDidChangeNotification, object: scrollView.contentView)
        tableView.dataSource = self
        tableView.delegate = self
    }

    var rootView: NSView { scrollView }
    var focusView: NSView { tableView }
    var cursorID: PaneEntryID? {
        snapshot?.cursorID ?? snapshot.flatMap { snap in
            snap.entries.indices.contains(tableView.selectedRow) ? snap.entries[tableView.selectedRow].id : nil
        }
    }

    func updateSelectionState(markedIDs: Set<PaneEntryID>, cursorID: PaneEntryID?) {
        guard snapshot != nil else { return }
        snapshot?.selectedIDs = markedIDs
        snapshot?.cursorID = cursorID
        let showCursorHighlight = markedIDs.isEmpty
        tableView.enumerateAvailableRowViews { [weak self] rowView, row in
            guard let self, let snapshot = self.snapshot, snapshot.entries.indices.contains(row) else { return }
            let entry = snapshot.entries[row]
            let isMarked = entry.name != ".." && markedIDs.contains(entry.id)
            let isCursor = cursorID == entry.id
            if let paletteRow = rowView as? PaletteTableRowView {
                paletteRow.isMarked = isMarked
                paletteRow.isCursor = isCursor
                paletteRow.usesCursorFillWhenUnmarked = showCursorHighlight
                paletteRow.needsDisplay = true
            }
            if let nameCell = rowView.view(atColumn: 0) as? NSTableCellView {
                let kind = String(localized: entry.isDirectory ? "Folder" : "File")
                let marked = String(localized: isMarked ? "Marked" : "Not marked")
                nameCell.setAccessibilityLabel(String.localizedStringWithFormat(
                    String(localized: "%1$@, %2$@, %3$@"), nameCell.textField?.stringValue ?? entry.name, kind, marked
                ))
            }
        }
    }

    func updateRecursiveSizeProgress(
        recursiveSizes: [PaneEntryID: Int64],
        calculatingIDs: Set<PaneEntryID>,
        progress: [PaneEntryID: Int64],
        affectedIDs: Set<PaneEntryID>
    ) {
        guard var current = snapshot else { return }
        current.recursiveSizes = recursiveSizes
        current.calculatingRecursiveSizeIDs = calculatingIDs
        current.recursiveSizeProgress = progress
        snapshot = current
        guard !affectedIDs.isEmpty,
              let sizeColumn = tableView.tableColumns.firstIndex(where: { $0.identifier.rawValue == "size" }) else { return }
        var rows = IndexSet()
        for (index, entry) in current.entries.enumerated() where affectedIDs.contains(entry.id) {
            rows.insert(index)
        }
        guard !rows.isEmpty else { return }
        tableView.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: sizeColumn))
    }

    func render(_ snapshot: PanePresentationSnapshot) {
        let appearance = snapshot.settings.workspaceAppearance
        if self.appearance != appearance {
            let theme = appearance.theme
            self.appearance = appearance
            tableView.style = theme.usesNativeStyle ? .inset : .fullWidth
            tableView.usesAlternatingRowBackgroundColors = !theme.usesNativeStyle && palette?.list == nil && palette?.alternate == nil
            tableView.backgroundColor = palette?.list ?? defaultTableBackground
            scrollView.backgroundColor = palette?.list ?? defaultScrollBackground
            tableView.marqueeAccentColor = palette?.markedRow ?? palette?.accent ?? .controlAccentColor
            for column in tableView.tableColumns where column.identifier.rawValue != "path" {
                column.headerCell = makeHeader(title: column.title, theme: theme)
            }
        }
        let overrideChanged = self.snapshot?.hasColumnOverride != snapshot.hasColumnOverride
        if isTrackingHeader, self.snapshot?.mode != snapshot.mode { headerEditInvalidated = true }
        self.snapshot = snapshot
        if case .local = snapshot.location {
            mountedVolumes = NetworkVolumeMounter.mountedVolumes()
        } else {
            mountedVolumes = []
        }
        let typography = PaneTypography(snapshot.settings)
        regularRowFont = typography.regular
        monospacedRowFont = typography.monospaced
        monospacedDigitRowFont = typography.monospacedDigits
        tableView.setAccessibilityIdentifier("\(snapshot.paneID)-pane-table")
        tableView.rowHeight = snapshot.rowHeight
        let layout = snapshot.columnLayout
        if configuredLocation != snapshot.location || configuredLayout != layout || configuredBranchView != snapshot.isBranchView {
            configureColumns(snapshot, layout: layout)
        } else {
            if configuredDateFormat != snapshot.settings.dateFormat || configuredCustomDateFormat != snapshot.settings.customDateFormat {
                updateDateFormatter(dateOnly: usesDateOnlyFormat, settings: snapshot.settings)
                configuredDateFormat = snapshot.settings.dateFormat
                configuredCustomDateFormat = snapshot.settings.customDateFormat
            }
            if overrideChanged { tableView.headerView?.menu = buildColumnMenu(snapshot, layout: layout) }
        }
        tableView.reloadData()
    }

    func updateColumnLayouts(_ layouts: PaneColumnLayouts) {
        guard var snapshot else { return }
        let hadOverride = snapshot.hasColumnOverride
        snapshot.columnLayouts = layouts
        self.snapshot = snapshot
        let layout = snapshot.columnLayout
        if configuredLayout != layout {
            preservingSelection { configureColumns(snapshot, layout: layout) }
        } else if hadOverride != snapshot.hasColumnOverride {
            tableView.headerView?.menu = buildColumnMenu(snapshot, layout: layout)
        }
    }

    private func preservingSelection(_ update: () -> Void) {
        let selection = tableView.selectedRowIndexes
        let wasRestoringSelection = isRestoringSelection
        isRestoringSelection = true
        defer { isRestoringSelection = wasRestoringSelection }
        update()
        if tableView.selectedRowIndexes != selection { tableView.selectRowIndexes(selection, byExtendingSelection: false) }
    }

    func applySelection(_ selection: Set<PaneEntryID>) {
        guard let snapshot else { return }
        let matching = IndexSet(snapshot.entries.indices.filter { selection.contains(snapshot.entries[$0].id) })
        let indexes = matching.isEmpty && !snapshot.entries.isEmpty ? IndexSet(integer: 0) : matching
        tableView.selectRowIndexes(indexes, byExtendingSelection: false)
    }

    func setNextFocusView(_ view: NSView?) {
        tableView.nextKeyView = view
    }

    func reloadData(forRowIndexes rowIndexes: IndexSet, columnIndexes: IndexSet) {
        tableView.reloadData(forRowIndexes: rowIndexes, columnIndexes: columnIndexes)
    }



    func updateResponsiveColumns(windowWidth: CGFloat) {
        guard let snapshot, let layout = configuredLayout, !isTrackingHeader else { return }
        let dateOnly = windowWidth <= 760
        if dateOnly != usesDateOnlyFormat {
            updateDateFormatter(dateOnly: dateOnly, settings: snapshot.settings)
            usesDateOnlyFormat = dateOnly
            preservingSelection { tableView.reloadData() }
        }
        fitColumns(layout, in: snapshot.location)
    }

    @objc private func viewportDidResize(_ notification: Notification) {
        updateResponsiveColumns(windowWidth: tableView.window?.frame.width ?? .greatestFiniteMagnitude)
    }

    private func fitColumns(_ layout: PaneColumnLayout, in location: PaneLocation) {
        let width = scrollView.contentView.bounds.width
        let available = PaneColumn.available(in: location)
        let minimumPaneWidths: [PaneColumn: CGFloat] = [.attributes: 432, .extension: 364, .size: 322, .modified: 262]
        for preference in layout.columns {
            guard let column = tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(preference.id.rawValue)) else { continue }
            let hidden = !preference.isVisible || !available.contains(preference.id)
                || (width > 0 && width < (minimumPaneWidths[preference.id] ?? 0))
            if column.isHidden != hidden { column.isHidden = hidden }
        }
        // Name fills spare space until the user gives it a preferred width.
        guard width > 0, layout.columns.first(where: { $0.id == .name })?.width == nil,
              let name = tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(PaneColumn.name.rawValue)) else { return }
        let otherWidths = tableView.tableColumns.filter { !$0.isHidden && $0 !== name }.reduce(0) {
            $0 + $1.width + tableView.intercellSpacing.width
        }
        let fittedWidth = min(name.maxWidth, max(name.minWidth, floor(width - otherWidths - tableView.intercellSpacing.width)))
        if name.width != fittedWidth { name.width = fittedWidth }
    }

    private func configureColumns(_ snapshot: PanePresentationSnapshot, layout: PaneColumnLayout) {
        guard !isTrackingHeader else {
            // AppKit still owns the original columns during its nested mouse loop.
            headerEditInvalidated = true
            return
        }
        let supported = PaneColumn.available(in: snapshot.location)
        if configuredLocation != snapshot.location {
            localIconCache.removeAll(keepingCapacity: true)
        }
        metadataColumns = Set(layout.visibleColumns).intersection(supported).subtracting([.name, .extension, .size, .modified, .location])
        for (index, preference) in layout.columns.enumerated() {
            let paneColumn = preference.id
            let identifier = NSUserInterfaceItemIdentifier(paneColumn.rawValue)
            let column: NSTableColumn
            if let existing = tableView.tableColumn(withIdentifier: identifier) {
                column = existing
                let previous = tableView.column(withIdentifier: identifier)
                if previous != index { tableView.moveColumn(previous, toColumn: index) }
            } else {
                column = NSTableColumn(identifier: identifier)
                column.headerCell = makeHeader(title: paneColumn.title, theme: snapshot.settings.theme)
                column.minWidth = paneColumn == .name ? 110 : (paneColumn == .location ? 80 : 45)
                column.isHidden = true
                tableView.addTableColumn(column)
            }
            let standardWidth: CGFloat = switch paneColumn {
            case .name: 180
            case .location: 160
            case .modified, .created, .accessed, .dateAdded: 130
            case .attributes, .permissions, .finderTags, .dimensions, .duration: 95
            default: 70
            }
            let width = min(column.maxWidth, max(column.minWidth, preference.width.map { CGFloat($0) } ?? standardWidth))
            if column.width != width { column.width = width }
            column.headerToolTip = supported.contains(paneColumn) ? nil : String(localized: "\(paneColumn.title) is unavailable in this location.")
        }
        let pathIdentifier = NSUserInterfaceItemIdentifier("path")
        let pathColumn = tableView.tableColumn(withIdentifier: pathIdentifier) ?? {
            let column = NSTableColumn(identifier: pathIdentifier)
            column.title = String(localized: "Path")
            column.width = 180
            column.minWidth = 100
            tableView.addTableColumn(column)
            return column
        }()
        pathColumn.isHidden = !snapshot.isBranchView
        tableView.headerView?.menu = buildColumnMenu(snapshot, layout: layout)
        configuredLocation = snapshot.location
        configuredLayout = layout
        configuredBranchView = snapshot.isBranchView
        fitColumns(layout, in: snapshot.location)
        updateDateFormatter(dateOnly: usesDateOnlyFormat, settings: snapshot.settings)
        configuredDateFormat = snapshot.settings.dateFormat
        configuredCustomDateFormat = snapshot.settings.customDateFormat
    }

    private func makeHeader(title: String, theme: WorkspaceTheme) -> NSTableHeaderCell {
        theme.usesNativeStyle ? NSTableHeaderCell(textCell: title) : AppearanceAwareTableHeaderCell(textCell: title)
    }

    private func buildColumnMenu(_ snapshot: PanePresentationSnapshot, layout: PaneColumnLayout) -> NSMenu {
        let menu = NSMenu(title: String(localized: "Columns"))
        menu.autoenablesItems = false
        let available = PaneColumn.available(in: snapshot.location)
        let selected = Set(layout.visibleColumns).intersection(available)
        for paneColumn in PaneColumn.allCases {
            let item = NSMenuItem(title: paneColumn.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = paneColumn.rawValue
            item.state = selected.contains(paneColumn) ? .on : .off
            item.isEnabled = paneColumn != .name && available.contains(paneColumn)
            if !available.contains(paneColumn) {
                item.toolTip = String(localized: "\(paneColumn.title) is unavailable in this location.")
            }
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let setDefault = menu.addItem(withTitle: String(localized: "Set as Default"), action: #selector(setDefaultColumnLayout(_:)), keyEquivalent: "")
        setDefault.target = self
        let reset = menu.addItem(withTitle: String(localized: "Reset to Default"), action: #selector(resetColumnLayout(_:)), keyEquivalent: "")
        reset.target = self
        reset.isEnabled = snapshot.hasColumnOverride
        return menu
    }

    @objc private func toggleColumn(_ sender: NSMenuItem) {
        guard let snapshot = snapshot(for: sender), var layout = configuredLayout, let raw = sender.representedObject as? String,
              let paneColumn = PaneColumn(rawValue: raw), paneColumn != .name,
              PaneColumn.available(in: snapshot.location).contains(paneColumn) else { return }
        var visible = Set(layout.visibleColumns)
        if visible.remove(paneColumn) == nil { visible.insert(paneColumn) }
        layout.setVisibleColumns(visible)
        _ = onColumnLayoutEdit?(.setPaneColumnLayout(snapshot.location, layout))
    }

    @objc private func setDefaultColumnLayout(_ sender: NSMenuItem) {
        guard snapshot(for: sender) != nil, let layout = configuredLayout else { return }
        _ = onColumnLayoutEdit?(.setDefaultPaneColumnLayout(layout))
    }

    @objc private func resetColumnLayout(_ sender: NSMenuItem) {
        guard let snapshot = snapshot(for: sender) else { return }
        _ = onColumnLayoutEdit?(.setPaneColumnLayout(snapshot.location, nil))
    }

    private func snapshot(for item: NSMenuItem) -> PanePresentationSnapshot? {
        guard !isTrackingHeader, let menu = item.menu, menu === tableView.headerView?.menu else { return nil }
        return snapshot
    }

    private func trackHeaderEdit(_ track: () -> Void) {
        guard let snapshot, let original = configuredLayout else { track(); return }
        let widths = Dictionary(uniqueKeysWithValues: tableView.tableColumns.map { ($0.identifier, $0.width) })
        let initialOrder = tableView.tableColumns.filter { !$0.isHidden }.map(\.identifier)
        headerEditInvalidated = false
        isTrackingHeader = true
        track()
        isTrackingHeader = false

        guard let current = self.snapshot else { return }
        if headerEditInvalidated || current.location != snapshot.location || current.isBranchView != snapshot.isBranchView {
            preservingSelection { configureColumns(current, layout: current.columnLayout) }
            updateResponsiveColumns(windowWidth: tableView.window?.frame.width ?? .greatestFiniteMagnitude)
            return
        }
        var layout = original
        var displayedOrder: [PaneColumn] = []
        for column in tableView.tableColumns where !column.isHidden {
            guard let id = PaneColumn(rawValue: column.identifier.rawValue) else { continue }
            displayedOrder.append(id)
            if widths[column.identifier] != column.width { layout.setWidth(Double(column.width), for: id) }
        }
        if tableView.tableColumns.filter({ !$0.isHidden }).map(\.identifier) != initialOrder {
            layout.reorderDisplayedColumns(displayedOrder)
        }
        if layout != original, onColumnLayoutEdit?(.setPaneColumnLayout(current.location, layout)) != true {
            preservingSelection { configureColumns(current, layout: original) }
        }
        updateResponsiveColumns(windowWidth: tableView.window?.frame.width ?? .greatestFiniteMagnitude)
    }

    private func updateDateFormatter(dateOnly: Bool, settings: PanelSettings) {
        modifiedDateFormatter.timeZone = .current
        if dateOnly {
            if settings.dateFormat == .custom {
                PanelDateFormatting.configure(modifiedDateFormatter, format: .custom, customPattern: settings.customDateFormat)
            } else {
                PanelDateFormatting.configure(modifiedDateFormatter, format: settings.dateFormat == .locale ? .locale : .shortDateOnly,
                                              customPattern: settings.customDateFormat)
                if settings.dateFormat == .locale {
                    modifiedDateFormatter.timeStyle = .none
                }
            }
        } else {
            PanelDateFormatting.configure(modifiedDateFormatter, format: settings.dateFormat, customPattern: settings.customDateFormat)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { snapshot?.entries.count ?? 0 }

    func tableView(_ tableView: NSTableView, writeRowsWith rowIndexes: IndexSet, to pasteboard: NSPasteboard) -> Bool {
        onWriteRows?(rowIndexes, pasteboard) ?? false
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo,
                   proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        onValidateDrop?(info, row, operation) ?? []
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo,
                   row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        onAcceptDrop?(info, row, dropOperation) ?? false
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isRestoringSelection else { return }
        onSelectionChanged?(tableView.selectedRowIndexes)
    }

    func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
        sortByClickedColumn(tableColumn)
    }

    func sortByClickedColumn(_ tableColumn: NSTableColumn) {
        let key = tableColumn.identifier.rawValue
        let sortKey = key == "modified" ? SortColumn.date.rawValue : key
        guard let column = SortColumn(rawValue: sortKey) else { return }
        onSort?(column)
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        guard let snapshot, let tableColumn, tableColumn.identifier.rawValue == "name",
              snapshot.entries.indices.contains(row) else { return nil }
        return snapshot.entries[row].name
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let snapshot, snapshot.entries.indices.contains(row) else { return nil }
        let entry = snapshot.entries[row]
        let columnID = tableColumn?.identifier ?? NSUserInterfaceItemIdentifier("name")
        let cell: NSTableCellView
        if columnID.rawValue == "size" {
            cell = (tableView.makeView(withIdentifier: columnID, owner: self) as? SizeTableCellView) ?? {
                let result = SizeTableCellView()
                result.identifier = columnID
                return result
            }()
        } else {
            cell = tableView.makeView(withIdentifier: columnID, owner: self) as? NSTableCellView ?? {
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
                    image.leadingAnchor.constraint(equalTo: result.leadingAnchor, constant: columnID.rawValue == "name" ? 14 : 3),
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
        }
        switch columnID.rawValue {
        case "name":
            let displayName = entry.displayName
            cell.textField?.stringValue = displayName
            let gitBadge = git?.badge(for: entry.name)
            if let badge = cell.subviews.first(where: { $0.identifier?.rawValue == "gitBadge" }) as? NSTextField {
                badge.removeFromSuperview()
            }
            if let gitBadge, gitBadge != .ignored {
                let badge = NSTextField(labelWithString: gitBadge.symbol)
                badge.identifier = .init("gitBadge")
                badge.font = .monospacedSystemFont(ofSize: 10, weight: .bold)
                badge.alignment = .center
                badge.textColor = gitBadge == .conflict ? .systemRed : (palette?.accent ?? .controlAccentColor)
                badge.setAccessibilityLabel(gitBadge.label)
                badge.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(badge)
                NSLayoutConstraint.activate([
                    badge.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
                    badge.widthAnchor.constraint(equalToConstant: 13),
                    badge.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
                ])
            }
            cell.setAccessibilityHelp(gitBadge?.label)
            cell.toolTip = gitBadge?.label ?? (entry.networkVolumeLabel == nil ? nil : displayName)
            cell.textField?.font = regularRowFont
            cell.imageView?.image = snapshot.settings.iconsEnabled ? icon(for: entry) : nil
            cell.imageView?.isHidden = !snapshot.settings.iconsEnabled
        case "extension":
            cell.textField?.stringValue = entry.isDirectory ? "" : URL(fileURLWithPath: entry.name).pathExtension
            cell.textField?.font = regularRowFont
        case "size":
            let isCalculating = snapshot.calculatingRecursiveSizeIDs.contains(entry.id)
            if isCalculating {
                if let partial = snapshot.recursiveSizeProgress[entry.id], partial > 0 {
                    cell.textField?.stringValue = PaneStatusModel.formatSize(partial, format: snapshot.settings.sizeFormat) + "…"
                } else {
                    cell.textField?.stringValue = String(localized: "Calculating…")
                }
                cell.toolTip = String(localized: "Calculating folder size… Press Esc to cancel")
            } else {
                cell.toolTip = nil
                if let size = snapshot.recursiveSizes[entry.id] { cell.textField?.stringValue = PaneStatusModel.formatSize(size, format: snapshot.settings.sizeFormat) }
                else if entry.isDirectory { cell.textField?.stringValue = String(localized: "Folder") }
                else if let size = entry.size { cell.textField?.stringValue = PaneStatusModel.formatSize(Int64(clamping: size), format: snapshot.settings.sizeFormat) }
                else { cell.textField?.stringValue = String(localized: "Unknown") }
            }
            (cell as? SizeTableCellView)?.setCalculating(isCalculating)
            cell.textField?.alignment = .right
            cell.textField?.font = monospacedDigitRowFont
        case "modified":
            cell.textField?.stringValue = entry.modifiedAt.map(modifiedDateFormatter.string(from:)) ?? ""
            cell.textField?.font = monospacedDigitRowFont
        case "path":
            cell.textField?.stringValue = snapshot.branchPaths[entry.id] ?? ""
            cell.textField?.font = regularRowFont
        case "attributes":
            cell.textField?.stringValue = entry.attributes ?? ""
            cell.textField?.font = monospacedRowFont
        case "location":
            let info = snapshot.locationValue(entry)
            cell.textField?.stringValue = info.text
            cell.toolTip = info.toolTip
            cell.textField?.font = regularRowFont
        default:
            if let column = PaneColumn(rawValue: columnID.rawValue) {
                let value = snapshot.metadataValue(entry, column)
                cell.textField?.stringValue = value
                cell.textField?.font = column == .permissions ? monospacedRowFont : regularRowFont
            } else {
                cell.textField?.stringValue = ""
                cell.textField?.font = regularRowFont
            }
        }
        if columnID.rawValue == PaneColumn.finderTags.rawValue {
            cell.textField?.attributedStringValue = finderTagText(cell.textField?.stringValue ?? "")
        } else if snapshot.cutEntryIDs.contains(entry.id) || (columnID.rawValue == "name" && git?.badge(for: entry.name) == .ignored) {
            cell.textField?.textColor = palette?.text?.withAlphaComponent(0.55) ?? .secondaryLabelColor
        } else if columnID.rawValue == "name", entry.isDirectory, entry.name != ".." {
            cell.textField?.textColor = palette?.folderText ?? palette?.text ?? .labelColor
        } else if columnID.rawValue == "size", snapshot.calculatingRecursiveSizeIDs.contains(entry.id) {
            cell.textField?.textColor = palette?.accent ?? .controlAccentColor
        } else if columnID.rawValue != "name", columnID.rawValue != "path" {
            cell.textField?.textColor = palette?.secondaryText ?? palette?.text?.withAlphaComponent(0.78) ?? .secondaryLabelColor
        } else {
            cell.textField?.textColor = palette?.text ?? .labelColor
        }
        if columnID.rawValue == "name" {
            let kind = String(localized: entry.isDirectory ? "Folder" : "File")
            let marked = String(localized: snapshot.selectedIDs.contains(entry.id) ? "Marked" : "Not marked")
            cell.setAccessibilityLabel(String.localizedStringWithFormat(
                String(localized: "%1$@, %2$@, %3$@"), cell.textField?.stringValue ?? entry.name, kind, marked
            ))
        } else {
            let columnTitle = tableColumn?.title ?? columnID.rawValue
            cell.setAccessibilityLabel(String.localizedStringWithFormat(
                String(localized: "%1$@: %2$@"), columnTitle, cell.textField?.stringValue ?? ""
            ))
        }
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let alternate = palette?.alternate ?? (palette?.list != nil && appearance?.theme.usesNativeStyle == false
            ? NSColor.alternatingContentBackgroundColors.last : nil)
        let fill = palette == nil ? nil : (row.isMultiple(of: 2) ? palette?.list : alternate)
        let rowView = PaletteTableRowView(
            fillColor: fill,
            accent: palette?.accent,
            markedColor: palette?.markedRow ?? palette?.accent ?? .controlAccentColor,
            cursorBorderColor: palette?.cursorBorder ?? palette?.accent ?? .controlAccentColor
        )
        if let snapshot, snapshot.entries.indices.contains(row) {
            let entry = snapshot.entries[row]
            rowView.isMarked = entry.name != ".." && snapshot.selectedIDs.contains(entry.id)
            rowView.isCursor = snapshot.cursorID == entry.id
            rowView.usesCursorFillWhenUnmarked = snapshot.selectedIDs.isEmpty
        }
        return rowView
    }

    private func icon(for entry: PaneEntry) -> NSImage? {
        if entry.name == ".." {
            return NSImage(systemSymbolName: "arrow.turn.up.left", accessibilityDescription: String(localized: "Parent folder"))
        }
        switch entry.reference {
        case .local(let url):
            if entry.networkVolumeLabel != nil {
                return NSImage(systemSymbolName: "network", accessibilityDescription: String(localized: "Network volume"))
            }
            // A per-file icon lookup can read custom icon metadata over the network.
            guard MountedVolume.containing(url, among: mountedVolumes)?.isLocal == false else {
                let path = url.path
                if let cached = localIconCache[path] {
                    return cached
                }
                let image = NSWorkspace.shared.icon(forFile: path)
                if localIconCache.count >= 512 {
                    localIconCache.removeAll(keepingCapacity: true)
                }
                localIconCache[path] = image
                return image
            }
            let type: UTType
            switch entry.kind {
            case .directory: type = .folder
            case .symbolicLink: type = .symbolicLink
            case .file: type = UTType(filenameExtension: url.pathExtension) ?? .data
            }
            return NSWorkspace.shared.icon(for: type)
        case .archive:
            return NSImage(systemSymbolName: "archivebox", accessibilityDescription: String(localized: "Archive entry"))
        case .remote:
            return NSImage(systemSymbolName: "network", accessibilityDescription: String(localized: "Remote entry"))
        }
    }

    private func finderTagText(_ value: String) -> NSAttributedString {
        let result = NSMutableAttributedString(string: value)
        let labels = NSWorkspace.shared.fileLabels
        let colors = NSWorkspace.shared.fileLabelColors
        let fullRange = NSRange(value.startIndex..<value.endIndex, in: value)
        if let text = palette?.text { result.addAttribute(.foregroundColor, value: text, range: fullRange) }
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
}

@MainActor
final class PaletteTableRowView: NSTableRowView {
    let fillColor: NSColor?
    private let accent: NSColor?
    private let markedColor: NSColor
    private let cursorBorderColor: NSColor
    var isMarked = false
    var isCursor = false
    var usesCursorFillWhenUnmarked = true

    init(fillColor: NSColor?, accent: NSColor?, markedColor: NSColor = .controlAccentColor,
         cursorBorderColor: NSColor = .controlAccentColor) {
        self.fillColor = fillColor
        self.accent = accent
        self.markedColor = markedColor
        self.cursorBorderColor = cursorBorderColor
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override func drawBackground(in dirtyRect: NSRect) {
        if let fillColor {
            fillColor.setFill()
            dirtyRect.fill()
        } else {
            super.drawBackground(in: dirtyRect)
        }
        if isMarked {
            markedColor.withAlphaComponent(isEmphasized ? 0.34 : 0.20).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 1), xRadius: 4, yRadius: 4).fill()
        } else if isCursor && usesCursorFillWhenUnmarked {
            (accent ?? .controlAccentColor).withAlphaComponent(isEmphasized ? 0.24 : 0.13).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 1), xRadius: 4, yRadius: 4).fill()
        }
        if isCursor {
            cursorBorderColor.withAlphaComponent(isEmphasized ? 0.92 : 0.52).setStroke()
            let strokePath = NSBezierPath(roundedRect: bounds.insetBy(dx: 2.5, dy: 1.5), xRadius: 4, yRadius: 4)
            strokePath.lineWidth = 1.5
            strokePath.stroke()
        }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        // Marked rows and cursor border are painted consistently in drawBackground(in:).
    }
}

@MainActor
private final class PaneColumnHeaderView: NSTableHeaderView {
    var trackEdit: ((() -> Void) -> Void)?

    override func mouseDown(with event: NSEvent) {
        if let trackEdit {
            trackEdit { super.mouseDown(with: event) }
        } else {
            super.mouseDown(with: event)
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
private final class SizeTableCellView: NSTableCellView {
    private let progressIndicator = NSProgressIndicator()
    private var textTrailingConstraint: NSLayoutConstraint!

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let text = NSTextField(labelWithString: "")
        text.lineBreakMode = .byTruncatingMiddle
        text.translatesAutoresizingMaskIntoConstraints = false
        textField = text
        addSubview(text)

        progressIndicator.style = .spinning
        progressIndicator.controlSize = .mini
        progressIndicator.isDisplayedWhenStopped = false
        progressIndicator.isHidden = true
        progressIndicator.translatesAutoresizingMaskIntoConstraints = false
        progressIndicator.setAccessibilityElement(false)
        addSubview(progressIndicator)

        let trailing = text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4)
        textTrailingConstraint = trailing
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            trailing,
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
            progressIndicator.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            progressIndicator.centerYAnchor.constraint(equalTo: centerYAnchor),
            progressIndicator.widthAnchor.constraint(equalToConstant: 12),
            progressIndicator.heightAnchor.constraint(equalToConstant: 12)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func prepareForReuse() {
        super.prepareForReuse()
        setCalculating(false)
        toolTip = nil
    }

    func setCalculating(_ calculating: Bool) {
        textTrailingConstraint.constant = calculating ? -20 : -4
        if calculating {
            if progressIndicator.isHidden { progressIndicator.isHidden = false }
            progressIndicator.startAnimation(nil)
        } else {
            progressIndicator.stopAnimation(nil)
            if !progressIndicator.isHidden { progressIndicator.isHidden = true }
        }
    }
}
