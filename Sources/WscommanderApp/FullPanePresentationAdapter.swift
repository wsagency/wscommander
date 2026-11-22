import AppKit
import UniformTypeIdentifiers
import WscommanderCore

@MainActor
struct PanePresentationSnapshot {
    let paneID: String
    let location: PaneLocation
    let entries: [PaneEntry]
    let selectedIDs: Set<PaneEntryID>
    let cursorID: PaneEntryID?
    let recursiveSizes: [PaneEntryID: Int64]
    let branchPaths: [PaneEntryID: String]
    let cutEntryIDs: Set<PaneEntryID>
    let settings: PanelSettings
    let mode: PaneViewMode
    let isBranchView: Bool
    let rowHeight: CGFloat
    let metadataValue: (PaneEntry, PaneColumn) -> String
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
    var onColumnsChanged: (([PaneColumn]) -> Void)?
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

    private var snapshot: PanePresentationSnapshot?
    private var appearance: WorkspaceAppearance?
    private var palette: WorkspacePalette? { appearance?.palette }
    private var defaultTableBackground: NSColor!
    private var defaultScrollBackground: NSColor!
    private var mountedVolumes: [MountedVolume] = []
    private var configuredPaneID: String?
    private var configuredLocation: PaneLocation?
    private var configuredColumns: [PaneColumn] = []
    private var configuredBranchView = false
    private var configuredDateFormat: PanelDateFormat?
    private var usesDateOnlyFormat = false
    private let modifiedDateFormatter = DateFormatter()
    private var regularRowFont = NSFont.systemFont(ofSize: 12)
    private var monospacedRowFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private var monospacedDigitRowFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)

    override init() {
        super.init()
        defaultTableBackground = tableView.backgroundColor
        defaultScrollBackground = scrollView.backgroundColor
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.contentView.postsBoundsChangedNotifications = true
        tableView.allowsMultipleSelection = true
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.style = .fullWidth
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.intercellSpacing = NSSize(width: 1, height: 0)
        tableView.selectionHighlightStyle = .regular
        tableView.allowsColumnReordering = true
        NotificationCenter.default.addObserver(self, selector: #selector(tableColumnsDidMove(_:)),
                                               name: NSTableView.columnDidMoveNotification, object: tableView)
        tableView.dataSource = self
        tableView.delegate = self
    }

    var rootView: NSView { scrollView }
    var focusView: NSView { tableView }
    var cursorID: PaneEntryID? {
        guard let snapshot, snapshot.entries.indices.contains(tableView.selectedRow) else { return nil }
        return snapshot.entries[tableView.selectedRow].id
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
            for column in tableView.tableColumns where column.identifier.rawValue != "path" {
                column.headerCell = makeHeader(title: column.title, theme: theme)
            }
        }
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
        let columns = snapshot.settings.columns(forPaneID: snapshot.paneID)
        if configuredPaneID != snapshot.paneID || configuredLocation != snapshot.location ||
            configuredColumns != columns || configuredBranchView != snapshot.isBranchView {
            configureColumns(snapshot)
        } else if configuredDateFormat != snapshot.settings.dateFormat {
            updateDateFormatter(dateOnly: usesDateOnlyFormat, settings: snapshot.settings)
            configuredDateFormat = snapshot.settings.dateFormat
        }
        tableView.reloadData()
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
        guard let snapshot else { return }
        let width = scrollView.contentView.bounds.width
        guard width > 0 else { return }
        let dateOnly = windowWidth <= 760
        if dateOnly != usesDateOnlyFormat {
            updateDateFormatter(dateOnly: dateOnly, settings: snapshot.settings)
            usesDateOnlyFormat = dateOnly
            tableView.reloadData()
        }
        let visibility: [(String, Bool)] = [
            ("attributes", width < 432),
            ("extension", width < 364),
            ("size", width < 322),
            ("modified", width < 262)
        ]
        for (identifier, hidden) in visibility {
            guard let column = tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(identifier)),
                  column.isHidden != hidden else { continue }
            column.isHidden = hidden
        }
    }

    private func configureColumns(_ snapshot: PanePresentationSnapshot) {
        for column in tableView.tableColumns { tableView.removeTableColumn(column) }
        let selected = Set(snapshot.settings.columns(forPaneID: snapshot.paneID))
        let supported = PaneColumn.available(in: snapshot.location)
        let orderedColumns = snapshot.settings.columns(forPaneID: snapshot.paneID) + PaneColumn.allCases.filter { !selected.contains($0) }
        for paneColumn in orderedColumns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(paneColumn.rawValue))
            column.headerCell = makeHeader(title: paneColumn.title, theme: snapshot.settings.theme)
            column.width = switch paneColumn {
            case .name: 180
            case .modified, .created, .accessed, .dateAdded: 130
            case .attributes, .permissions, .finderTags, .dimensions, .duration: 95
            default: 70
            }
            column.minWidth = paneColumn == .name ? 110 : 45
            column.headerToolTip = supported.contains(paneColumn) ? nil : String(localized: "\(paneColumn.title) is unavailable in this location.")
            column.isHidden = !selected.contains(paneColumn) || !supported.contains(paneColumn)
            tableView.addTableColumn(column)
        }
        let pathColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("path"))
        pathColumn.title = String(localized: "Path")
        pathColumn.width = 180
        pathColumn.minWidth = 100
        pathColumn.isHidden = !snapshot.isBranchView
        tableView.addTableColumn(pathColumn)
        tableView.headerView?.menu = buildColumnMenu(snapshot)
        configuredPaneID = snapshot.paneID
        configuredLocation = snapshot.location
        configuredColumns = snapshot.settings.columns(forPaneID: snapshot.paneID)
        configuredBranchView = snapshot.isBranchView
        updateDateFormatter(dateOnly: usesDateOnlyFormat, settings: snapshot.settings)
        configuredDateFormat = snapshot.settings.dateFormat
    }

    private func makeHeader(title: String, theme: WorkspaceTheme) -> NSTableHeaderCell {
        theme.usesNativeStyle ? NSTableHeaderCell(textCell: title) : AppearanceAwareTableHeaderCell(textCell: title)
    }

    private func buildColumnMenu(_ snapshot: PanePresentationSnapshot) -> NSMenu {
        let menu = NSMenu(title: String(localized: "Columns"))
        let available = PaneColumn.available(in: snapshot.location)
        for paneColumn in PaneColumn.allCases {
            let item = NSMenuItem(title: paneColumn.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = paneColumn.rawValue
            item.state = snapshot.settings.columns(forPaneID: snapshot.paneID).contains(paneColumn) ? .on : .off
            item.isEnabled = available.contains(paneColumn)
            if !available.contains(paneColumn) {
                item.toolTip = String(localized: "\(paneColumn.title) is unavailable in this location.")
            }
            menu.addItem(item)
        }
        return menu
    }

    @objc private func toggleColumn(_ sender: NSMenuItem) {
        guard let snapshot, let raw = sender.representedObject as? String,
              let paneColumn = PaneColumn(rawValue: raw), paneColumn != .name else { return }
        var columns = snapshot.settings.columns(forPaneID: snapshot.paneID)
        if columns.contains(paneColumn) { columns.removeAll { $0 == paneColumn } }
        else { columns.append(paneColumn) }
        columns = PanelSettings.normalized(columns)
        onColumnsChanged?(columns)
        var settings = snapshot.settings
        if snapshot.paneID == "left" { settings.leftColumns = columns } else { settings.rightColumns = columns }
        self.snapshot = PanePresentationSnapshot(paneID: snapshot.paneID, location: snapshot.location,
                                                 entries: snapshot.entries, selectedIDs: snapshot.selectedIDs,
                                                 cursorID: snapshot.cursorID, recursiveSizes: snapshot.recursiveSizes,
                                                 branchPaths: snapshot.branchPaths, cutEntryIDs: snapshot.cutEntryIDs,
                                                 settings: settings, mode: snapshot.mode,
                                                 isBranchView: snapshot.isBranchView,
                                                 rowHeight: snapshot.rowHeight, metadataValue: snapshot.metadataValue)
        configureColumns(self.snapshot!)
        tableView.reloadData()
    }

    @objc private func tableColumnsDidMove(_ notification: Notification) {
        guard let snapshot else { return }
        let ordered = tableView.tableColumns.compactMap { column -> PaneColumn? in
            guard column.identifier.rawValue != "path", !column.isHidden else { return nil }
            return PaneColumn(rawValue: column.identifier.rawValue)
        }
        let oldColumns = snapshot.settings.columns(forPaneID: snapshot.paneID)
        let hidden = oldColumns.filter { !ordered.contains($0) }
        let columns = PanelSettings.normalized(ordered + hidden)
        guard columns != oldColumns else { return }
        onColumnsChanged?(columns)
    }

    private func updateDateFormatter(dateOnly: Bool, settings: PanelSettings) {
        if settings.dateFormat == .iso8601 {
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
            let displayName = entry.displayName
            cell.textField?.stringValue = displayName
            cell.toolTip = entry.networkVolumeLabel == nil ? nil : displayName
            cell.textField?.font = regularRowFont
            cell.imageView?.image = snapshot.settings.iconsEnabled ? icon(for: entry) : nil
            cell.imageView?.isHidden = !snapshot.settings.iconsEnabled
        case "extension":
            cell.textField?.stringValue = entry.isDirectory ? "" : URL(fileURLWithPath: entry.name).pathExtension
            cell.textField?.font = regularRowFont
        case "size":
            if let size = snapshot.recursiveSizes[entry.id] { cell.textField?.stringValue = PaneStatusModel.formatSize(size, format: snapshot.settings.sizeFormat) }
            else if entry.isDirectory { cell.textField?.stringValue = String(localized: "Folder") }
            else if let size = entry.size { cell.textField?.stringValue = PaneStatusModel.formatSize(Int64(clamping: size), format: snapshot.settings.sizeFormat) }
            else { cell.textField?.stringValue = String(localized: "Unknown") }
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
        } else {
            cell.textField?.textColor = snapshot.cutEntryIDs.contains(entry.id)
                ? (palette?.text?.withAlphaComponent(0.72) ?? .secondaryLabelColor)
                : (palette?.text ?? .labelColor)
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
        guard let palette, palette.list != nil || palette.alternate != nil || palette.accent != nil else { return nil }
        let alternate = palette.alternate ?? (palette.list != nil && appearance?.theme.usesNativeStyle == false
            ? NSColor.alternatingContentBackgroundColors.last : nil)
        return PaletteTableRowView(fillColor: row.isMultiple(of: 2) ? palette.list : alternate, accent: palette.accent)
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
                return NSWorkspace.shared.icon(forFile: url.path)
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

    init(fillColor: NSColor?, accent: NSColor?) {
        self.fillColor = fillColor
        self.accent = accent
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        accent == nil ? super.interiorBackgroundStyle : .normal
    }

    override func drawBackground(in dirtyRect: NSRect) {
        // NSTableView assigns its own backgroundColor when it installs a row view.
        guard let fillColor else { super.drawBackground(in: dirtyRect); return }
        fillColor.setFill()
        dirtyRect.fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard let accent else { super.drawSelection(in: dirtyRect); return }
        guard selectionHighlightStyle != .none else { return }
        accent.withAlphaComponent(isEmphasized ? 0.34 : 0.20).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 1), xRadius: 4, yRadius: 4).fill()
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
