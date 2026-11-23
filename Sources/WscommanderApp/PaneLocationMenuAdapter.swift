import AppKit
import Foundation
import WscommanderCore

@MainActor
final class PaneLocationMenuAdapter: NSObject, NSMenuDelegate {
    let control = NSPopUpButton()
    var onSelectLocation: ((PaneLocation) -> Void)?
    var onOpenNetworkVolumes: (() -> Void)?
    private(set) var isMenuOpen = false

    private var location: PaneLocation?
    private var recentLocations: [PaneLocation] = []
    private var sizeFormat: FileSizeFormat = .dynamic
    private var displayString: ((PaneLocation) -> String)?

    init(paneID: String) {
        super.init()
        control.setAccessibilityLabel(String(localized: "Current volume and recent locations"))
        control.setAccessibilityHelp(String(localized: "Choose a volume or recent location"))
        control.cell?.wraps = false
        control.cell?.lineBreakMode = .byTruncatingTail
        control.setAccessibilityIdentifier("pane-\(paneID)-volume-menu")
        control.target = self
        control.action = #selector(selectCurrentLocation(_:))
        control.menu?.delegate = self
    }

    func render(location: PaneLocation, recentLocations: [PaneLocation],
                sizeFormat: FileSizeFormat, displayString: @escaping (PaneLocation) -> String) {
        self.location = location
        self.recentLocations = recentLocations
        self.sizeFormat = sizeFormat
        self.displayString = displayString
        rebuildMenu()
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === control.menu else { return }
        isMenuOpen = true
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === control.menu, !isMenuOpen else { return }
        rebuildMenu()
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === control.menu else { return }
        isMenuOpen = false
    }

    @objc private func selectCurrentLocation(_ sender: NSPopUpButton) {
        if let location = sender.selectedItem?.representedObject as? PaneLocation {
            onSelectLocation?(location)
        }
    }

    @objc private func chooseLocation(_ sender: NSMenuItem) {
        if let location = sender.representedObject as? PaneLocation {
            onSelectLocation?(location)
        }
    }

    @objc private func openNetworkVolumes(_ sender: NSMenuItem) {
        control.selectItem(at: 0)
        onOpenNetworkVolumes?()
    }

    private func rebuildMenu() {
        guard let location, let displayString else { return }
        control.removeAllItems()
        let display = displayString(location)
        let volumes: [MountedVolume]
        let currentTitle: String
        let currentImage: NSImage?
        let currentNetworkVolume: NetworkVolumeInfo?
        if case .local(let url) = location {
            volumes = NetworkVolumeMounter.mountedVolumes().filter(\.isBrowsable)
            let volume = MountedVolume.containing(url, among: volumes)
            currentTitle = volume.map(volumeName) ?? url.lastPathComponent
            currentImage = volume.flatMap(volumeIcon)
                ?? NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            currentNetworkVolume = volume?.networkVolume
        } else {
            volumes = []
            currentTitle = display
            currentNetworkVolume = nil
            let imageName: String
            if case .archive = location { imageName = "archivebox" } else { imageName = "network" }
            currentImage = NSImage(systemSymbolName: imageName, accessibilityDescription: nil)
        }
        let current = NSMenuItem(title: currentTitle.isEmpty ? display : currentTitle,
                                 action: #selector(chooseLocation(_:)), keyEquivalent: "")
        current.target = self
        current.representedObject = location
        current.image = currentImage
        current.toolTip = currentNetworkVolume?.serverURL?.absoluteString
        control.menu?.addItem(current)
        control.menu?.addItem(.separator())
        let recentHeader = NSMenuItem(title: String(localized: "Recent"), action: nil, keyEquivalent: "")
        recentHeader.isEnabled = false
        control.menu?.addItem(recentHeader)
        for recent in recentLocations.reversed() {
            let item = NSMenuItem(title: displayString(recent), action: #selector(chooseLocation(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = recent
            control.menu?.addItem(item)
        }
        if case .local = location {
            control.menu?.addItem(.separator())
            let homeURL = FileManager.default.homeDirectoryForCurrentUser
            let home = addMenuItem(title: String(localized: "Home"), location: .local(homeURL))
            home.image = MountedVolume.containing(homeURL, among: volumes)?.isLocal == true
                ? NSWorkspace.shared.icon(forFile: homeURL.path)
                : NSImage(systemSymbolName: "house", accessibilityDescription: nil)
            for volume in volumes where volume.networkVolume == nil {
                let available = volume.availableCapacity.map { PaneStatusModel.formatSize($0, format: sizeFormat) } ?? "?"
                let name = volumeName(volume)
                let title = String.localizedStringWithFormat(String(localized: "%@ · %@ free"), name, available)
                let item = addMenuItem(title: title, location: .local(volume.url))
                item.image = volumeIcon(volume)
            }
        }
        control.menu?.addItem(.separator())
        let networkVolumes = NSMenuItem(title: String(localized: "Network Volumes…"),
                                        action: #selector(openNetworkVolumes(_:)), keyEquivalent: "")
        networkVolumes.target = self
        networkVolumes.image = networkIcon
        control.menu?.addItem(networkVolumes)
        for volume in volumes.compactMap(\.networkVolume) {
            let item = addMenuItem(title: volume.name, location: .local(volume.url))
            item.image = networkIcon
            item.toolTip = volume.serverURL?.absoluteString ?? volume.url.path
        }
    }

    private var networkIcon: NSImage? {
        NSImage(systemSymbolName: "network", accessibilityDescription: String(localized: "Network volume"))
    }

    private func volumeName(_ volume: MountedVolume) -> String {
        guard volume.isLocal else { return volume.networkVolume?.name ?? volume.url.lastPathComponent }
        let values = try? volume.url.resourceValues(forKeys: [.volumeNameKey])
        return values?.volumeName ?? volume.url.lastPathComponent
    }

    private func volumeIcon(_ volume: MountedVolume) -> NSImage? {
        volume.isLocal ? NSWorkspace.shared.icon(forFile: volume.url.path) : networkIcon
    }

    @discardableResult
    private func addMenuItem(title: String, location: PaneLocation) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(chooseLocation(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = location
        control.menu?.addItem(item)
        return item
    }
}

/// Non-activating dropdown popup for asynchronous directory path completion anchored below a pane's path field.
@MainActor
final class PathAutocompletePopupController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private struct CacheEntry {
        let directoryPath: String
        let names: [String]
        let fetchedAt: Date
    }

    var onCommit: ((PathCompletionItem) -> Void)?
    private(set) var items: [PathCompletionItem] = []
    private var panel: NSPanel?
    private weak var parentWindow: NSWindow?
    private weak var anchorField: NSTextField?
    private let table = NSTableView()
    private var lookupTask: Task<Void, Never>?
    private var requestID = UUID()
    private var cache: CacheEntry?

    var isVisible: Bool { panel?.isVisible == true && !items.isEmpty }
    var selectedItem: PathCompletionItem? {
        guard isVisible, items.indices.contains(table.selectedRow) else { return nil }
        return items[table.selectedRow]
    }
    var preferredCompletionItem: PathCompletionItem? {
        guard !items.isEmpty else { return nil }
        return selectedItem ?? items.first
    }

    deinit {
        lookupTask?.cancel()
    }

    func update(for input: String, showHiddenFiles: Bool, anchoredTo field: NSTextField, paneID: String) {
        lookupTask?.cancel()
        lookupTask = nil
        anchorField = field
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        guard let query = PathAutocomplete.parse(input: input, homeDirectory: home, showHiddenFiles: showHiddenFiles) else {
            dismiss()
            return
        }
        let dirPath = query.directoryURL.standardizedFileURL.path
        if let cache, cache.directoryPath == dirPath, Date().timeIntervalSince(cache.fetchedAt) < 5 {
            let matches = PathAutocomplete.match(directoryNames: cache.names, for: query)
            present(matches, anchoredTo: field, paneID: paneID)
            return
        }
        let token = UUID()
        requestID = token
        let directoryURL = query.directoryURL
        lookupTask = Task { [weak self, weak field] in
            do { try await Task.sleep(nanoseconds: 40_000_000) }
            catch { return }
            let names = await Task.detached(priority: .userInitiated) {
                PathAutocomplete.listSubdirectories(in: directoryURL)
            }.value
            guard !Task.isCancelled, let self, self.requestID == token, let field else { return }
            self.cache = CacheEntry(directoryPath: dirPath, names: names, fetchedAt: Date())
            let matches = PathAutocomplete.match(directoryNames: names, for: query)
            self.present(matches, anchoredTo: field, paneID: paneID)
        }
    }

    func moveSelection(delta: Int) -> Bool {
        guard isVisible, !items.isEmpty else { return false }
        let current = table.selectedRow
        let next: Int
        if current < 0 {
            next = delta > 0 ? 0 : items.count - 1
        } else {
            next = current + delta
            if next < 0 {
                table.deselectAll(nil)
                return true
            }
            if next >= items.count {
                return true
            }
        }
        table.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        table.scrollRowToVisible(next)
        return true
    }

    func dismiss() {
        lookupTask?.cancel()
        lookupTask = nil
        requestID = UUID()
        items = []
        table.reloadData()
        if let panel, let parentWindow {
            parentWindow.removeChildWindow(panel)
        }
        panel?.orderOut(nil)
        parentWindow = nil
    }

    private func present(_ matches: [PathCompletionItem], anchoredTo field: NSTextField, paneID: String) {
        guard !matches.isEmpty, let window = field.window else {
            dismiss()
            return
        }
        items = matches
        let panel = ensurePanel(paneID: paneID)
        table.reloadData()
        table.deselectAll(nil)

        let fieldInWindow = field.convert(field.bounds, to: nil)
        let fieldInScreen = window.convertToScreen(fieldInWindow)
        let visibleCount = min(matches.count, 8)
        let rowHeight: CGFloat = 24
        let contentHeight = CGFloat(visibleCount) * rowHeight + 8
        let width = max(260, fieldInScreen.width)
        let originY = fieldInScreen.minY - contentHeight - 2
        let frame = NSRect(x: fieldInScreen.minX, y: originY, width: width, height: contentHeight)
        panel.setFrame(frame, display: true)
        if parentWindow !== window {
            if let previous = parentWindow { previous.removeChildWindow(panel) }
            window.addChildWindow(panel, ordered: .above)
            parentWindow = window
        }
        panel.orderFront(nil)
    }

    private func ensurePanel(paneID: String) -> NSPanel {
        if let panel { return panel }
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 180),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = true
        panel.collectionBehavior = [.transient, .ignoresCycle]

        let visual = NSVisualEffectView()
        visual.material = .popover
        visual.blendingMode = .behindWindow
        visual.state = .active
        visual.wantsLayer = true
        visual.layer?.cornerRadius = 8
        visual.layer?.masksToBounds = true
        visual.layer?.borderWidth = 1
        visual.layer?.borderColor = NSColor.separatorColor.cgColor

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("path-suggestion"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 24
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .regular
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked(_:))
        table.setAccessibilityIdentifier("pane-\(paneID)-path-suggestions")
        table.setAccessibilityLabel(String(localized: "Path suggestions"))

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        visual.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: visual.leadingAnchor, constant: 4),
            scroll.trailingAnchor.constraint(equalTo: visual.trailingAnchor, constant: -4),
            scroll.topAnchor.constraint(equalTo: visual.topAnchor, constant: 4),
            scroll.bottomAnchor.constraint(equalTo: visual.bottomAnchor, constant: -4)
        ])
        panel.contentView = visual
        self.panel = panel
        return panel
    }

    @objc private func rowClicked(_ sender: NSTableView) {
        let row = sender.clickedRow >= 0 ? sender.clickedRow : sender.selectedRow
        guard items.indices.contains(row) else { return }
        let chosen = items[row]
        dismiss()
        onCommit?(chosen)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard items.indices.contains(row) else { return nil }
        let item = items[row]
        let cellID = NSUserInterfaceItemIdentifier("PathSuggestionCell")
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: cellID, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = NSTableCellView()
            cell.identifier = cellID
            let icon = NSImageView()
            icon.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            icon.contentTintColor = .secondaryLabelColor
            icon.translatesAutoresizingMaskIntoConstraints = false
            let label = NSTextField(labelWithString: "")
            label.lineBreakMode = .byTruncatingHead
            label.font = .systemFont(ofSize: 12)
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.imageView = icon
            cell.textField = label
            cell.addSubview(icon)
            cell.addSubview(label)
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
                icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 14),
                icon.heightAnchor.constraint(equalToConstant: 14),
                label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
        }
        cell.textField?.stringValue = item.displayPath
        return cell
    }
}
