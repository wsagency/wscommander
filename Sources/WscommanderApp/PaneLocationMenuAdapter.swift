import AppKit
import Foundation
import WscommanderCore

@MainActor
final class LocationPopUpButton: NSPopUpButton {
    var onPresentPicker: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        guard let onPresentPicker else {
            super.mouseDown(with: event)
            return
        }
        onPresentPicker()
    }

    override func performClick(_ sender: Any?) {
        guard let onPresentPicker else {
            super.performClick(sender)
            return
        }
        onPresentPicker()
    }

    override func keyDown(with event: NSEvent) {
        if let onPresentPicker, Self.activationKeyCodes.contains(event.keyCode) {
            onPresentPicker()
            return
        }
        super.keyDown(with: event)
    }

    private static let activationKeyCodes: Set<UInt16> = [36, 49, 76, 125, 126]
}

@MainActor
final class PaneLocationMenuAdapter: NSObject, NSMenuDelegate {
    private enum PickerAction {
        case selectLocation(PaneLocation)
        case openNetworkVolumes
        case connectNetworkServer(URL)
    }

    private struct PickerRow {
        let filterEntry: LocationPickerFilterEntry
        let image: NSImage?
        let badge: String?
        let toolTip: String?
        let isChecked: Bool
        let action: PickerAction?

        init(filterEntry: LocationPickerFilterEntry, image: NSImage?, badge: String? = nil,
             toolTip: String?, isChecked: Bool, action: PickerAction?) {
            self.filterEntry = filterEntry
            self.image = image
            self.badge = badge
            self.toolTip = toolTip
            self.isChecked = isChecked
            self.action = action
        }
    }

    let control = LocationPopUpButton()
    var onSelectLocation: ((PaneLocation) -> Void)?
    var onOpenNetworkVolumes: (() -> Void)?
    var onConnectNetworkServer: ((URL) -> Void)?
    var recentNetworkServersProvider: (() -> [NetworkServerAddress])?
    var volumeHostCache = NetworkVolumeHostCache()
    var onBeforeOpen: (() -> Void)?
    var onDismissToPane: (() -> Void)?
    var isMenuOpen: Bool { isNativeMenuOpen || picker.isVisible }

    private let paneID: String
    private let picker: LocationPickerPopupController
    private var isNativeMenuOpen = false
    private var location: PaneLocation?
    private var recentLocations: [PaneLocation] = []
    private var sizeFormat: FileSizeFormat = .dynamic
    private var displayString: ((PaneLocation) -> String)?

    init(paneID: String) {
        self.paneID = paneID
        self.picker = LocationPickerPopupController(paneID: paneID)
        super.init()
        control.setAccessibilityLabel(String(localized: "Current volume and recent locations"))
        control.setAccessibilityHelp(String(localized: "Choose a volume or recent location"))
        control.cell?.wraps = false
        control.cell?.lineBreakMode = .byTruncatingTail
        control.setAccessibilityIdentifier("pane-\(paneID)-volume-menu")
        control.target = self
        control.action = #selector(selectCurrentLocation(_:))
        control.menu?.delegate = self
        control.onPresentPicker = { [weak self] in self?.togglePicker() }
        picker.onDismiss = { [weak self] restoreToPane in
            if restoreToPane {
                self?.onDismissToPane?()
            }
        }
    }

    func render(location: PaneLocation, recentLocations: [PaneLocation],
                sizeFormat: FileSizeFormat, displayString: @escaping (PaneLocation) -> String) {
        self.location = location
        self.recentLocations = recentLocations
        self.sizeFormat = sizeFormat
        self.displayString = displayString
        rebuildMenu()
    }

    var currentLocationToolTip: String? { control.toolTip }

    func locationToolTip(
        for location: PaneLocation,
        displayString: (PaneLocation) -> String,
        volumes: [MountedVolume]? = nil,
        localHost: String? = nil
    ) -> String {
        let resolvedVolumes = volumes ?? NetworkVolumeMounter.mountedVolumes().filter(\.isBrowsable)
        let resolvedHost = localHost ?? NetworkVolumeMounter.localHostDisplayName()
        let display = displayString(location)
        let meta = locationMetadata(for: location, volumes: resolvedVolumes, localHost: resolvedHost)
        return NetworkVolumeInfo.formatLocationToolTip(
            path: display,
            serverLabel: meta.badge,
            serverURL: meta.serverURL
        )
    }

    func togglePicker() {
        if picker.isVisible {
            dismissPicker(restoreFocus: true)
            onDismissToPane?()
        } else {
            openPicker()
        }
    }

    func openPicker() {
        onBeforeOpen?()
        let rows = buildPickerRows()
        guard !rows.isEmpty else { return }
        picker.present(rows: rows, anchoredTo: control) { [weak self] action in
            guard let self else { return }
            switch action {
            case .selectLocation(let chosen):
                self.onSelectLocation?(chosen)
                self.onDismissToPane?()
            case .openNetworkVolumes:
                self.onOpenNetworkVolumes?()
            case .connectNetworkServer(let serverURL):
                self.onConnectNetworkServer?(serverURL)
            }
        }
    }

    func dismissPicker(restoreFocus: Bool = false) {
        picker.dismiss(restoreParentKey: restoreFocus)
        if isNativeMenuOpen {
            control.menu?.cancelTracking()
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === control.menu else { return }
        isNativeMenuOpen = true
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === control.menu, !isNativeMenuOpen else { return }
        rebuildMenu()
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === control.menu else { return }
        isNativeMenuOpen = false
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

    private func locationMetadata(
        for location: PaneLocation,
        volumes: [MountedVolume],
        localHost: String
    ) -> ResolvedLocationServerMetadata {
        switch location {
        case .local(let url):
            return volumeHostCache.resolveLocalMetadata(for: url, volumes: volumes, localHost: localHost)

        case .archive(let url, _):
            return volumeHostCache.resolveLocalMetadata(for: url, volumes: volumes, localHost: localHost)

        case .remote:
            let raw = displayString?(location) ?? ""
            let parsedURL = URL(string: raw)
            let proto = parsedURL?.scheme?.trimmingCharacters(in: .whitespacesAndNewlines)
            let protoLabel = proto == "webdav" ? "WebDAV" : ((proto?.isEmpty == false) ? proto?.uppercased() : nil)
            var hostPart: String?
            if let urlHost = NetworkVolumeMounter.normalizedHostName(parsedURL?.host), !urlHost.isEmpty {
                hostPart = urlHost
            } else if let at = raw.lastIndex(of: "@") {
                let afterAt = raw[raw.index(after: at)...]
                let parsed = afterAt.split(whereSeparator: { $0 == "/" || $0 == ":" }).first.map(String.init)
                if let parsed, !parsed.isEmpty {
                    hostPart = parsed
                }
            }
            if let hostPart {
                let badge = NetworkVolumeInfo.formatServerBadge(host: hostPart, protocolName: protoLabel)
                return ResolvedLocationServerMetadata(badge: badge, serverHost: hostPart, serverURL: nil)
            }
            return ResolvedLocationServerMetadata(badge: String(localized: "Remote"), serverHost: nil, serverURL: nil)
        }
    }

    private static func protocolDisplayName(for url: URL) -> String {
        switch url.scheme?.lowercased() {
        case "smb": return "SMB"
        case "afp": return "AFP"
        case "nfs": return "NFS"
        case "http", "https", "webdav": return "WebDAV"
        case "sftp": return "SFTP"
        case "ftp": return "FTP"
        default: return url.scheme?.uppercased() ?? "SMB"
        }
    }

    private func buildPickerRows() -> [PickerRow] {
        guard let location, let displayString else { return [] }
        var rows: [PickerRow] = []
        let display = displayString(location)
        let allVolumes = NetworkVolumeMounter.mountedVolumes()
        volumeHostCache.record(volumes: allVolumes)
        let volumes = allVolumes.filter(\.isBrowsable)
        let localHost = NetworkVolumeMounter.localHostDisplayName()

        let currentTitle: String
        let currentImage: NSImage?
        if case .local(let url) = location {
            let volume = MountedVolume.containing(url, among: volumes)
            currentTitle = volume.map(volumeName) ?? url.lastPathComponent
            currentImage = volume.flatMap(volumeIcon)
                ?? NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        } else {
            currentTitle = display
            let imageName = if case .archive = location { "archivebox" } else { "network" }
            currentImage = NSImage(systemSymbolName: imageName, accessibilityDescription: nil)
        }
        let resolvedCurrentTitle = currentTitle.isEmpty ? display : currentTitle
        let currentMeta = locationMetadata(for: location, volumes: volumes, localHost: localHost)
        let currentTip = NetworkVolumeInfo.formatLocationToolTip(
            path: display,
            serverLabel: currentMeta.badge,
            serverURL: currentMeta.serverURL
        )
        rows.append(PickerRow(
            filterEntry: LocationPickerFilterEntry(
                id: "current",
                kind: .item,
                title: resolvedCurrentTitle,
                searchableText: "\(display) \(currentTip) \(currentMeta.serverHost ?? "") \(currentMeta.badge ?? "")"
            ),
            image: currentImage,
            badge: currentMeta.badge,
            toolTip: currentTip,
            isChecked: true,
            action: .selectLocation(location)
        ))

        if case .local = location {
            rows.append(PickerRow(
                filterEntry: LocationPickerFilterEntry(id: "sep-local", kind: .separator, title: ""),
                image: nil,
                toolTip: nil,
                isChecked: false,
                action: nil
            ))
            rows.append(PickerRow(
                filterEntry: LocationPickerFilterEntry(
                    id: "header-volumes",
                    kind: .header,
                    title: String(localized: "Volumes")
                ),
                image: nil,
                toolTip: nil,
                isChecked: false,
                action: nil
            ))
            let homeURL = FileManager.default.homeDirectoryForCurrentUser
            let homeTitle = String(localized: "Home")
            let homeImage = MountedVolume.containing(homeURL, among: volumes)?.isLocal == true
                ? NSWorkspace.shared.icon(forFile: homeURL.path)
                : NSImage(systemSymbolName: "house", accessibilityDescription: nil)
            rows.append(PickerRow(
                filterEntry: LocationPickerFilterEntry(
                    id: "home",
                    kind: .item,
                    title: homeTitle,
                    searchableText: "\(homeTitle) Home \(homeURL.path) \(localHost)"
                ),
                image: homeImage,
                badge: localHost,
                toolTip: NetworkVolumeInfo.formatLocationToolTip(path: homeURL.path, serverLabel: localHost),
                isChecked: false,
                action: .selectLocation(.local(homeURL))
            ))
            for (index, volume) in volumes.enumerated() where volume.isLocal && volume.networkVolume == nil {
                let available = volume.availableCapacity.map { PaneStatusModel.formatSize($0, format: sizeFormat) } ?? "?"
                let name = volumeName(volume)
                let title = String.localizedStringWithFormat(String(localized: "%@ · %@ free"), name, available)
                rows.append(PickerRow(
                    filterEntry: LocationPickerFilterEntry(
                        id: "volume-\(index)",
                        kind: .item,
                        title: title,
                        searchableText: "\(name) \(volume.url.path) \(localHost)"
                    ),
                    image: volumeIcon(volume),
                    badge: localHost,
                    toolTip: NetworkVolumeInfo.formatLocationToolTip(path: volume.url.path, serverLabel: localHost),
                    isChecked: false,
                    action: .selectLocation(.local(volume.url))
                ))
            }
        }

        rows.append(PickerRow(
            filterEntry: LocationPickerFilterEntry(id: "sep-network", kind: .separator, title: ""),
            image: nil,
            toolTip: nil,
            isChecked: false,
            action: nil
        ))
        rows.append(PickerRow(
            filterEntry: LocationPickerFilterEntry(
                id: "header-network",
                kind: .header,
                title: String(localized: "Network")
            ),
            image: nil,
            toolTip: nil,
            isChecked: false,
            action: nil
        ))
        let mountedNetworkVolumes = volumes.compactMap(\.networkVolume)
        for (index, volume) in mountedNetworkVolumes.enumerated() {
            let serverURL = volume.serverURL?.absoluteString ?? ""
            let badge = volume.displayServerBadge
            let tip = NetworkVolumeInfo.formatLocationToolTip(
                path: volume.url.path,
                serverLabel: badge,
                serverURL: serverURL
            )
            rows.append(PickerRow(
                filterEntry: LocationPickerFilterEntry(
                    id: "net-volume-\(index)",
                    kind: .item,
                    title: volume.name,
                    searchableText: "\(volume.name) \(serverURL) \(volume.serverHost ?? "") \(badge ?? "") \(volume.url.path)"
                ),
                image: networkIcon,
                badge: badge,
                toolTip: tip,
                isChecked: false,
                action: .selectLocation(.local(volume.url))
            ))
        }

        let mountedHosts = Set(mountedNetworkVolumes.compactMap { $0.serverHost?.lowercased() })
        let mountedURLs = Set(mountedNetworkVolumes.compactMap { $0.serverURL?.absoluteString.lowercased() })
        let recentServers = recentNetworkServersProvider?() ?? []
        var seenServerURLs = Set<String>()
        for (index, address) in recentServers.enumerated() {
            let url = address.url
            let urlKey = url.absoluteString.lowercased()
            guard seenServerURLs.insert(urlKey).inserted else { continue }
            let host = NetworkVolumeMounter.normalizedHostName(url.host) ?? url.host ?? url.absoluteString
            let hasSpecificShare = !url.path.isEmpty && url.path != "/"
            if hasSpecificShare {
                if mountedURLs.contains(urlKey) { continue }
            } else if mountedHosts.contains(host.lowercased()) {
                continue
            }
            let protocolLabel = Self.protocolDisplayName(for: url)
            let serverTitle = hasSpecificShare ? host + url.path : host
            let badge = String.localizedStringWithFormat(String(localized: "%@ · Connect"), protocolLabel)
            let serverBadge = NetworkVolumeInfo.formatServerBadge(host: host, protocolName: protocolLabel)
            rows.append(PickerRow(
                filterEntry: LocationPickerFilterEntry(
                    id: "net-server-\(index)",
                    kind: .item,
                    title: serverTitle,
                    searchableText: "\(serverTitle) \(host) \(protocolLabel) \(url.absoluteString) Connect"
                ),
                image: networkIcon,
                badge: badge,
                toolTip: NetworkVolumeInfo.formatLocationToolTip(path: url.absoluteString, serverLabel: serverBadge),
                isChecked: false,
                action: .connectNetworkServer(url)
            ))
        }

        let networkVolumesTitle = String(localized: "Network Volumes…")
        rows.append(PickerRow(
            filterEntry: LocationPickerFilterEntry(
                id: "network-volumes",
                kind: .item,
                title: networkVolumesTitle,
                searchableText: networkVolumesTitle
            ),
            image: networkIcon,
            toolTip: nil,
            isChecked: false,
            action: .openNetworkVolumes
        ))

        if !recentLocations.isEmpty {
            rows.append(PickerRow(
                filterEntry: LocationPickerFilterEntry(id: "sep-recent", kind: .separator, title: ""),
                image: nil,
                toolTip: nil,
                isChecked: false,
                action: nil
            ))
            rows.append(PickerRow(
                filterEntry: LocationPickerFilterEntry(
                    id: "header-recent",
                    kind: .header,
                    title: String(localized: "Recent")
                ),
                image: nil,
                toolTip: nil,
                isChecked: false,
                action: nil
            ))
            for (index, recent) in recentLocations.reversed().enumerated() {
                let recentDisplay = displayString(recent)
                let meta = locationMetadata(for: recent, volumes: volumes, localHost: localHost)
                let recentTip = NetworkVolumeInfo.formatLocationToolTip(
                    path: recentDisplay,
                    serverLabel: meta.badge,
                    serverURL: meta.serverURL
                )
                rows.append(PickerRow(
                    filterEntry: LocationPickerFilterEntry(
                        id: "recent-\(index)",
                        kind: .item,
                        title: recentDisplay,
                        searchableText: "\(recentDisplay) \(meta.serverHost ?? "") \(meta.badge ?? "") \(meta.serverURL ?? "")"
                    ),
                    image: nil,
                    badge: meta.badge,
                    toolTip: recentTip,
                    isChecked: false,
                    action: .selectLocation(recent)
                ))
            }
        }
        return rows
    }

    private func rebuildMenu() {
        guard let location, let displayString else { return }
        control.removeAllItems()
        let display = displayString(location)
        let allVolumes = NetworkVolumeMounter.mountedVolumes()
        volumeHostCache.record(volumes: allVolumes)
        let volumes = allVolumes.filter(\.isBrowsable)
        let localHost = NetworkVolumeMounter.localHostDisplayName()
        let currentTitle: String
        let currentImage: NSImage?
        let currentHeaderSuffix: String?
        if case .local(let url) = location {
            let volume = MountedVolume.containing(url, among: volumes)
            currentTitle = volume.map(volumeName) ?? url.lastPathComponent
            currentImage = volume.flatMap(volumeIcon)
                ?? NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            if let volume, !volume.isLocal {
                currentHeaderSuffix = volume.serverHost ?? volume.displayServerBadge
            } else if url.standardizedFileURL.path.hasPrefix("/Volumes/"),
                      url.standardizedFileURL.path != "/Volumes",
                      volume?.url.standardizedFileURL.path == "/",
                      let cached = volumeHostCache.cachedHost(for: url) {
                currentHeaderSuffix = cached.serverHost ?? cached.displayServerBadge
            } else {
                currentHeaderSuffix = nil
            }
        } else {
            currentTitle = display
            currentHeaderSuffix = nil
            let imageName: String
            if case .archive = location { imageName = "archivebox" } else { imageName = "network" }
            currentImage = NSImage(systemSymbolName: imageName, accessibilityDescription: nil)
        }
        let currentMeta = locationMetadata(for: location, volumes: volumes, localHost: localHost)
        let currentTip = NetworkVolumeInfo.formatLocationToolTip(
            path: display,
            serverLabel: currentMeta.badge,
            serverURL: currentMeta.serverURL
        )
        let baseCurrent = currentTitle.isEmpty ? display : currentTitle
        let formattedCurrent = currentHeaderSuffix.map { "\(baseCurrent) · \($0)" } ?? baseCurrent
        let current = NSMenuItem(title: formattedCurrent,
                                 action: #selector(chooseLocation(_:)), keyEquivalent: "")
        current.target = self
        current.representedObject = location
        current.image = currentImage
        current.toolTip = currentTip
        control.toolTip = currentTip
        control.menu?.addItem(current)
        control.menu?.addItem(.separator())
        let recentHeader = NSMenuItem(title: String(localized: "Recent"), action: nil, keyEquivalent: "")
        recentHeader.isEnabled = false
        control.menu?.addItem(recentHeader)
        for recent in recentLocations.reversed() {
            let meta = locationMetadata(for: recent, volumes: volumes, localHost: localHost)
            let baseRecent = displayString(recent)
            let item = NSMenuItem(
                title: meta.badge.map { "\(baseRecent)  [\($0)]" } ?? baseRecent,
                action: #selector(chooseLocation(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = recent
            item.toolTip = NetworkVolumeInfo.formatLocationToolTip(
                path: baseRecent,
                serverLabel: meta.badge,
                serverURL: meta.serverURL
            )
            control.menu?.addItem(item)
        }
        if case .local = location {
            control.menu?.addItem(.separator())
            let homeURL = FileManager.default.homeDirectoryForCurrentUser
            let home = addMenuItem(title: String(localized: "Home"), location: .local(homeURL))
            home.image = MountedVolume.containing(homeURL, among: volumes)?.isLocal == true
                ? NSWorkspace.shared.icon(forFile: homeURL.path)
                : NSImage(systemSymbolName: "house", accessibilityDescription: nil)
            home.toolTip = NetworkVolumeInfo.formatLocationToolTip(path: homeURL.path, serverLabel: localHost)
            for volume in volumes where volume.isLocal && volume.networkVolume == nil {
                let available = volume.availableCapacity.map { PaneStatusModel.formatSize($0, format: sizeFormat) } ?? "?"
                let name = volumeName(volume)
                let title = String.localizedStringWithFormat(String(localized: "%@ · %@ free"), name, available)
                let item = addMenuItem(title: title, location: .local(volume.url))
                item.image = volumeIcon(volume)
                item.toolTip = NetworkVolumeInfo.formatLocationToolTip(path: volume.url.path, serverLabel: localHost)
            }
        }
        control.menu?.addItem(.separator())
        let networkVolumes = NSMenuItem(title: String(localized: "Network Volumes…"),
                                        action: #selector(openNetworkVolumes(_:)), keyEquivalent: "")
        networkVolumes.target = self
        networkVolumes.image = networkIcon
        control.menu?.addItem(networkVolumes)
        for volume in volumes.compactMap(\.networkVolume) {
            let itemTitle = volume.displayServerBadge.map { "\(volume.name) (\($0))" } ?? volume.name
            let item = addMenuItem(title: itemTitle, location: .local(volume.url))
            item.image = networkIcon
            item.toolTip = NetworkVolumeInfo.formatLocationToolTip(
                path: volume.url.path,
                serverLabel: volume.displayServerBadge,
                serverURL: volume.serverURL?.absoluteString
            )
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

    // MARK: - Searchable Location Picker

    private final class LocationPickerPanel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
    }

    @MainActor
    private final class LocationPickerTableView: NSTableView {
        var isRowSelectable: ((Int) -> Bool)?
        var onHoverRow: ((Int) -> Void)?
        private var hoverTrackingArea: NSTrackingArea?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let hoverTrackingArea {
                removeTrackingArea(hoverTrackingArea)
            }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseMoved, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            hoverTrackingArea = area
        }

        override func mouseMoved(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            let row = self.row(at: point)
            if row >= 0, isRowSelectable?(row) == true {
                onHoverRow?(row)
            }
        }
    }

    @MainActor
    private final class LocationPickerPopupController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSWindowDelegate {
        var onDismiss: ((Bool) -> Void)?

        private let paneID: String
        private var panel: LocationPickerPanel?
        private let searchField = NSSearchField()
        private let table = LocationPickerTableView()
        private let scrollView = NSScrollView()
        private weak var parentWindow: NSWindow?
        private weak var anchorControl: NSView?
        private var allRows: [PickerRow] = []
        private var displayedRows: [PickerRow] = []
        private var rowsByID: [String: PickerRow] = [:]
        private var onSelectAction: ((PickerAction) -> Void)?
        private var openedAboveAnchor = false
        private var isDismissing = false
        nonisolated(unsafe) private var mouseMonitor: Any?
        nonisolated(unsafe) private var resignActiveObserver: NSObjectProtocol?

        var isVisible: Bool { panel?.isVisible == true }

        init(paneID: String) {
            self.paneID = paneID
            super.init()
        }

        deinit {
            if let mouseMonitor {
                NSEvent.removeMonitor(mouseMonitor)
            }
            if let resignActiveObserver {
                NotificationCenter.default.removeObserver(resignActiveObserver)
            }
        }

        func present(
            rows: [PickerRow],
            anchoredTo control: NSView,
            onSelect: @escaping (PickerAction) -> Void
        ) {
            guard let window = control.window else { return }
            dismiss(restoreParentKey: false)

            allRows = rows
            rowsByID = Dictionary(uniqueKeysWithValues: rows.map { ($0.filterEntry.id, $0) })
            onSelectAction = onSelect
            anchorControl = control
            openedAboveAnchor = false

            let panel = ensurePanel()
            searchField.stringValue = ""
            applyFilter(query: "", initialAnchor: control, parent: window)

            if parentWindow !== window {
                if let previous = parentWindow { previous.removeChildWindow(panel) }
                window.addChildWindow(panel, ordered: .above)
                parentWindow = window
            }
            installMonitors()
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(searchField)
        }

        func dismiss(restoreParentKey: Bool) {
            guard !isDismissing else { return }
            isDismissing = true
            defer { isDismissing = false }

            removeMonitors()
            let previousParent = parentWindow
            if let panel, let previousParent {
                previousParent.removeChildWindow(panel)
            }
            panel?.orderOut(nil)
            parentWindow = nil
            anchorControl = nil
            onSelectAction = nil
            allRows = []
            displayedRows = []
            rowsByID = [:]
            table.reloadData()
            scrollView.contentView.scroll(to: .zero)

            if restoreParentKey, let previousParent, previousParent.isVisible {
                previousParent.makeKeyAndOrderFront(nil)
            }
        }

        private func ensurePanel() -> LocationPickerPanel {
            if let panel { return panel }
            let panel = LocationPickerPanel(
                contentRect: NSRect(x: 0, y: 0, width: 380, height: 320),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.level = .popUpMenu
            panel.hidesOnDeactivate = true
            panel.collectionBehavior = [.transient, .ignoresCycle]
            panel.isFloatingPanel = false
            panel.becomesKeyOnlyIfNeeded = false
            panel.delegate = self

            let visual = NSVisualEffectView()
            visual.material = .menu
            visual.blendingMode = .behindWindow
            visual.state = .active
            visual.wantsLayer = true
            visual.layer?.cornerRadius = 10
            visual.layer?.masksToBounds = true
            visual.layer?.borderWidth = 1
            visual.layer?.borderColor = NSColor.separatorColor.cgColor

            searchField.placeholderString = String(localized: "Filter locations…")
            searchField.sendsSearchStringImmediately = true
            searchField.controlSize = .regular
            searchField.delegate = self
            searchField.target = self
            searchField.action = #selector(searchFieldChanged(_:))
            searchField.translatesAutoresizingMaskIntoConstraints = false
            searchField.setAccessibilityIdentifier("pane-\(paneID)-volume-search")
            searchField.setAccessibilityLabel(String(localized: "Filter locations"))

            let headerDivider = NSBox()
            headerDivider.boxType = .separator
            headerDivider.translatesAutoresizingMaskIntoConstraints = false

            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("location"))
            column.resizingMask = .autoresizingMask
            table.addTableColumn(column)
            table.style = .plain
            table.usesAutomaticRowHeights = false
            table.headerView = nil
            table.intercellSpacing = .zero
            table.gridStyleMask = []
            table.backgroundColor = .clear
            table.selectionHighlightStyle = .regular
            table.allowsMultipleSelection = false
            table.allowsEmptySelection = true
            table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
            table.dataSource = self
            table.delegate = self
            table.target = self
            table.action = #selector(rowClicked(_:))
            table.isRowSelectable = { [weak self] row in
                guard let self, self.displayedRows.indices.contains(row) else { return false }
                return self.displayedRows[row].filterEntry.kind == .item
            }
            table.onHoverRow = { [weak self] row in
                guard let self, self.table.selectedRow != row else { return }
                self.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            }
            table.setAccessibilityIdentifier("pane-\(paneID)-volume-list")
            table.setAccessibilityLabel(String(localized: "Locations"))

            scrollView.documentView = table
            scrollView.drawsBackground = false
            scrollView.hasVerticalScroller = true
            scrollView.autohidesScrollers = true
            scrollView.borderType = .noBorder
            scrollView.automaticallyAdjustsContentInsets = false
            scrollView.contentInsets = NSEdgeInsetsZero
            scrollView.scrollerInsets = NSEdgeInsetsZero
            scrollView.translatesAutoresizingMaskIntoConstraints = false

            visual.addSubview(searchField)
            visual.addSubview(headerDivider)
            visual.addSubview(scrollView)
            NSLayoutConstraint.activate([
                searchField.leadingAnchor.constraint(equalTo: visual.leadingAnchor, constant: 8),
                searchField.trailingAnchor.constraint(equalTo: visual.trailingAnchor, constant: -8),
                searchField.topAnchor.constraint(equalTo: visual.topAnchor, constant: 8),
                searchField.heightAnchor.constraint(equalToConstant: 24),
                headerDivider.leadingAnchor.constraint(equalTo: visual.leadingAnchor),
                headerDivider.trailingAnchor.constraint(equalTo: visual.trailingAnchor),
                headerDivider.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
                headerDivider.heightAnchor.constraint(equalToConstant: 1),
                scrollView.leadingAnchor.constraint(equalTo: visual.leadingAnchor, constant: 4),
                scrollView.trailingAnchor.constraint(equalTo: visual.trailingAnchor, constant: -4),
                scrollView.topAnchor.constraint(equalTo: headerDivider.bottomAnchor, constant: 4),
                scrollView.bottomAnchor.constraint(equalTo: visual.bottomAnchor, constant: -4)
            ])
            panel.contentView = visual
            panel.initialFirstResponder = searchField
            searchField.nextKeyView = table
            table.nextKeyView = searchField
            self.panel = panel
            return panel
        }

        private func installMonitors() {
            removeMonitors()
            mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
                guard let self, let panel = self.panel, panel.isVisible else { return event }
                if event.window === panel {
                    return event
                }
                if let anchor = self.anchorControl, let anchorWindow = anchor.window, event.window === anchorWindow {
                    let pointInAnchor = anchor.convert(event.locationInWindow, from: nil)
                    if anchor.bounds.contains(pointInAnchor) {
                        self.dismiss(restoreParentKey: true)
                        self.onDismiss?(true)
                        return nil
                    }
                }
                self.dismiss(restoreParentKey: false)
                self.onDismiss?(false)
                return event
            }
            resignActiveObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification,
                object: NSApp,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.dismiss(restoreParentKey: false)
                }
            }
        }

        private func removeMonitors() {
            if let mouseMonitor {
                NSEvent.removeMonitor(mouseMonitor)
                self.mouseMonitor = nil
            }
            if let resignActiveObserver {
                NotificationCenter.default.removeObserver(resignActiveObserver)
                self.resignActiveObserver = nil
            }
        }

        private func applyFilter(query: String, initialAnchor: NSView? = nil, parent: NSWindow? = nil) {
            let entries = allRows.map(\.filterEntry)
            let filtered = LocationPickerFilter.filter(entries, query: query)
            displayedRows = filtered.compactMap { rowsByID[$0.id] }

            layoutPanel(initialAnchor: initialAnchor ?? anchorControl, parent: parent ?? parentWindow)

            table.reloadData()
            table.tile()

            let isEmptyQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let targetRow: Int? = if isEmptyQuery {
                displayedRows.firstIndex(where: { $0.filterEntry.kind == .item && $0.isChecked })
                    ?? displayedRows.firstIndex(where: { $0.filterEntry.kind == .item })
            } else {
                displayedRows.firstIndex(where: { $0.filterEntry.kind == .item })
            }
            if let targetRow {
                table.selectRowIndexes(IndexSet(integer: targetRow), byExtendingSelection: false)
                scrollView.contentView.scroll(to: .zero)
                scrollView.reflectScrolledClipView(scrollView.contentView)
                table.scrollRowToVisible(targetRow)
            } else {
                table.deselectAll(nil)
                scrollView.contentView.scroll(to: .zero)
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
        }

        private func layoutPanel(initialAnchor: NSView?, parent: NSWindow?) {
            guard let panel, let control = initialAnchor, let window = parent else { return }
            let controlInWindow = control.convert(control.bounds, to: nil)
            let controlInScreen = window.convertToScreen(controlInWindow)
            let screenFrame = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame

            let width = min(560, max(440, controlInScreen.width))
            let chromeHeight: CGFloat = 49
            let rawListHeight: CGFloat = displayedRows.isEmpty
                ? 28
                : displayedRows.reduce(0) { $0 + height(for: $1.filterEntry.kind) }
            let desiredListHeight = min(420, max(28, rawListHeight))
            let desiredHeight = chromeHeight + desiredListHeight

            var x = controlInScreen.minX
            if let screenFrame {
                x = min(max(screenFrame.minX + 4, x), screenFrame.maxX - width - 4)
            }

            let belowTopY = controlInScreen.minY - 2
            let aboveBottomY = controlInScreen.maxY + 2
            if initialAnchor != nil && parent != nil && allRows.count == displayedRows.count && searchField.stringValue.isEmpty {
                if let screenFrame,
                   belowTopY - desiredHeight < screenFrame.minY + 4,
                   aboveBottomY + desiredHeight <= screenFrame.maxY - 4 {
                    openedAboveAnchor = true
                }
            }

            let frameHeight: CGFloat
            let originY: CGFloat
            if openedAboveAnchor {
                let availableAbove = screenFrame.map { max(120, $0.maxY - aboveBottomY - 4) } ?? desiredHeight
                frameHeight = min(desiredHeight, availableAbove)
                originY = aboveBottomY
            } else {
                let availableBelow = screenFrame.map { max(120, belowTopY - $0.minY - 4) } ?? desiredHeight
                frameHeight = min(desiredHeight, availableBelow)
                originY = belowTopY - frameHeight
            }

            let frame = NSRect(x: x, y: originY, width: width, height: frameHeight)
            panel.setFrame(frame, display: true)
            table.tableColumns.first?.width = max(100, width - 8)
            panel.contentView?.layoutSubtreeIfNeeded()
        }

        private func height(for kind: LocationPickerFilterEntry.Kind) -> CGFloat {
            switch kind {
            case .item: return 24
            case .header: return 20
            case .separator: return 9
            }
        }

        private func moveSelection(delta: Int) -> Bool {
            let selectableIndices = displayedRows.indices.filter { displayedRows[$0].filterEntry.kind == .item }
            guard !selectableIndices.isEmpty else { return true }
            let current = table.selectedRow
            let next: Int
            if let pos = selectableIndices.firstIndex(of: current) {
                let targetPos = min(max(0, pos + delta), selectableIndices.count - 1)
                next = selectableIndices[targetPos]
            } else {
                next = delta >= 0 ? selectableIndices[0] : selectableIndices[selectableIndices.count - 1]
            }
            table.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
            table.scrollRowToVisible(next)
            return true
        }

        private func activateSelectedOrFirst() {
            let row: Int? = if displayedRows.indices.contains(table.selectedRow),
                               displayedRows[table.selectedRow].filterEntry.kind == .item {
                table.selectedRow
            } else {
                displayedRows.firstIndex(where: { $0.filterEntry.kind == .item })
            }
            guard let row, let action = displayedRows[row].action else {
                dismiss(restoreParentKey: true)
                onDismiss?(true)
                return
            }
            let callback = onSelectAction
            let restoreKey = switch action {
            case .selectLocation: true
            case .openNetworkVolumes, .connectNetworkServer: false
            }
            dismiss(restoreParentKey: restoreKey)
            callback?(action)
        }

        @objc private func searchFieldChanged(_ sender: Any?) {
            applyFilter(query: searchField.stringValue)
        }

        @objc private func rowClicked(_ sender: NSTableView) {
            let row = sender.clickedRow >= 0 ? sender.clickedRow : sender.selectedRow
            guard displayedRows.indices.contains(row),
                  displayedRows[row].filterEntry.kind == .item,
                  let action = displayedRows[row].action else { return }
            let callback = onSelectAction
            let restoreKey = switch action {
            case .selectLocation: true
            case .openNetworkVolumes, .connectNetworkServer: false
            }
            dismiss(restoreParentKey: restoreKey)
            callback?(action)
        }

        func windowDidResignKey(_ notification: Notification) {
            guard notification.object as? NSWindow === panel else { return }
            dismiss(restoreParentKey: false)
        }

        func controlTextDidChange(_ notification: Notification) {
            guard notification.object as? NSSearchField === searchField else { return }
            applyFilter(query: searchField.stringValue)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard control === searchField else { return false }
            switch commandSelector {
            case #selector(NSResponder.moveDown(_:)):
                return moveSelection(delta: 1)
            case #selector(NSResponder.moveUp(_:)):
                return moveSelection(delta: -1)
            case #selector(NSResponder.insertNewline(_:)):
                activateSelectedOrFirst()
                return true
            case #selector(NSResponder.cancelOperation(_:)), #selector(NSResponder.insertTab(_:)):
                dismiss(restoreParentKey: true)
                onDismiss?(true)
                return true
            default:
                return false
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            displayedRows.isEmpty ? 1 : displayedRows.count
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            displayedRows.indices.contains(row) && displayedRows[row].filterEntry.kind == .item
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard displayedRows.indices.contains(row) else { return 28 }
            return height(for: displayedRows[row].filterEntry.kind)
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard displayedRows.indices.contains(row) else {
                let emptyID = NSUserInterfaceItemIdentifier("LocationEmptyCell")
                let cell = (tableView.makeView(withIdentifier: emptyID, owner: self) as? NSTableCellView) ?? {
                    let c = NSTableCellView()
                    c.identifier = emptyID
                    let label = NSTextField(labelWithString: "")
                    label.font = .systemFont(ofSize: 12)
                    label.textColor = .secondaryLabelColor
                    label.translatesAutoresizingMaskIntoConstraints = false
                    c.textField = label
                    c.addSubview(label)
                    NSLayoutConstraint.activate([
                        label.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 26),
                        label.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -8),
                        label.centerYAnchor.constraint(equalTo: c.centerYAnchor)
                    ])
                    return c
                }()
                cell.textField?.stringValue = String(localized: "No matching locations")
                return cell
            }

            let entry = displayedRows[row]
            switch entry.filterEntry.kind {
            case .separator:
                let sepID = NSUserInterfaceItemIdentifier("LocationSeparatorCell")
                if let reused = tableView.makeView(withIdentifier: sepID, owner: self) {
                    return reused
                }
                let container = NSView()
                container.identifier = sepID
                let line = NSBox()
                line.boxType = .separator
                line.translatesAutoresizingMaskIntoConstraints = false
                container.addSubview(line)
                NSLayoutConstraint.activate([
                    line.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10),
                    line.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -10),
                    line.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                    line.heightAnchor.constraint(equalToConstant: 1)
                ])
                return container

            case .header:
                let headerID = NSUserInterfaceItemIdentifier("LocationHeaderCell")
                let cell = (tableView.makeView(withIdentifier: headerID, owner: self) as? NSTableCellView) ?? {
                    let c = NSTableCellView()
                    c.identifier = headerID
                    let label = NSTextField(labelWithString: "")
                    label.font = .systemFont(ofSize: 11, weight: .semibold)
                    label.textColor = .secondaryLabelColor
                    label.translatesAutoresizingMaskIntoConstraints = false
                    c.textField = label
                    c.addSubview(label)
                    NSLayoutConstraint.activate([
                        label.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 26),
                        label.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -8),
                        label.centerYAnchor.constraint(equalTo: c.centerYAnchor)
                    ])
                    return c
                }()
                cell.textField?.stringValue = entry.filterEntry.title
                return cell

            case .item:
                let itemID = NSUserInterfaceItemIdentifier("LocationItemCell")
                let cell: NSTableCellView
                let checkView: NSImageView
                let iconView: NSImageView
                let badgeContainer: LocationBadgeView
                let badgeLabel: NSTextField
                if let reused = tableView.makeView(withIdentifier: itemID, owner: self) as? NSTableCellView,
                   let stack = reused.subviews.first as? NSStackView,
                   stack.arrangedSubviews.count >= 4,
                   let reusedCheck = stack.arrangedSubviews[0] as? NSImageView,
                   let reusedIcon = stack.arrangedSubviews[1] as? NSImageView,
                   let reusedBadgeContainer = stack.arrangedSubviews[3] as? LocationBadgeView,
                   let reusedBadgeLabel = reusedBadgeContainer.subviews.first as? NSTextField {
                    cell = reused
                    checkView = reusedCheck
                    iconView = reusedIcon
                    badgeContainer = reusedBadgeContainer
                    badgeLabel = reusedBadgeLabel
                } else {
                    cell = NSTableCellView()
                    cell.identifier = itemID
                    checkView = NSImageView()
                    checkView.imageScaling = .scaleProportionallyDown
                    checkView.contentTintColor = .labelColor
                    checkView.translatesAutoresizingMaskIntoConstraints = false
                    checkView.setContentHuggingPriority(.required, for: .horizontal)
                    checkView.setContentCompressionResistancePriority(.required, for: .horizontal)
                    iconView = NSImageView()
                    iconView.imageScaling = .scaleProportionallyDown
                    iconView.translatesAutoresizingMaskIntoConstraints = false
                    iconView.setContentHuggingPriority(.required, for: .horizontal)
                    iconView.setContentCompressionResistancePriority(.required, for: .horizontal)
                    let label = NSTextField(labelWithString: "")
                    label.font = .systemFont(ofSize: 13)
                    label.textColor = .labelColor
                    label.setContentHuggingPriority(.defaultLow, for: .horizontal)
                    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                    badgeLabel = NSTextField(labelWithString: "")
                    badgeLabel.font = .systemFont(ofSize: 11, weight: .medium)
                    badgeLabel.textColor = .secondaryLabelColor
                    badgeLabel.lineBreakMode = .byTruncatingTail
                    badgeLabel.setContentHuggingPriority(.required, for: .horizontal)
                    badgeLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
                    badgeLabel.translatesAutoresizingMaskIntoConstraints = false
                    badgeContainer = LocationBadgeView()
                    badgeContainer.translatesAutoresizingMaskIntoConstraints = false
                    badgeContainer.setContentHuggingPriority(.required, for: .horizontal)
                    badgeContainer.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
                    badgeContainer.addSubview(badgeLabel)
                    let stack = NSStackView(views: [checkView, iconView, label, badgeContainer])
                    stack.orientation = .horizontal
                    stack.alignment = .centerY
                    stack.distribution = .fill
                    stack.spacing = 6
                    stack.translatesAutoresizingMaskIntoConstraints = false
                    cell.imageView = iconView
                    cell.textField = label
                    cell.addSubview(stack)
                    NSLayoutConstraint.activate([
                        checkView.widthAnchor.constraint(equalToConstant: 12),
                        checkView.heightAnchor.constraint(equalToConstant: 12),
                        iconView.widthAnchor.constraint(equalToConstant: 16),
                        iconView.heightAnchor.constraint(equalToConstant: 16),
                        badgeContainer.widthAnchor.constraint(lessThanOrEqualToConstant: 165),
                        badgeLabel.leadingAnchor.constraint(equalTo: badgeContainer.leadingAnchor, constant: 6),
                        badgeLabel.trailingAnchor.constraint(equalTo: badgeContainer.trailingAnchor, constant: -6),
                        badgeLabel.topAnchor.constraint(equalTo: badgeContainer.topAnchor, constant: 1),
                        badgeLabel.bottomAnchor.constraint(equalTo: badgeContainer.bottomAnchor, constant: -1),
                        stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
                        stack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                        stack.topAnchor.constraint(equalTo: cell.topAnchor),
                        stack.bottomAnchor.constraint(equalTo: cell.bottomAnchor)
                    ])
                }
                checkView.image = entry.isChecked
                    ? NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
                    : nil
                checkView.isHidden = false
                if let image = entry.image {
                    iconView.image = image
                    iconView.isHidden = false
                } else {
                    iconView.image = nil
                    iconView.isHidden = true
                }
                let title = entry.filterEntry.title
                cell.textField?.lineBreakMode = (title.hasPrefix("/") || title.hasPrefix("~/"))
                    ? .byTruncatingMiddle : .byTruncatingTail
                cell.textField?.stringValue = title
                if let badge = entry.badge, !badge.isEmpty {
                    badgeLabel.stringValue = badge
                    badgeContainer.isHidden = false
                } else {
                    badgeLabel.stringValue = ""
                    badgeContainer.isHidden = true
                }
                cell.toolTip = entry.toolTip
                return cell
            }
        }
    }
}

@MainActor
private final class LocationBadgeView: NSView {
    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.cornerRadius = 4
            layer?.borderWidth = 0.5
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.11).cgColor
            layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor
        }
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
    private let scrollView = NSScrollView()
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
        scrollView.contentView.scroll(to: .zero)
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

        let fieldInWindow = field.convert(field.bounds, to: nil)
        let fieldInScreen = window.convertToScreen(fieldInWindow)
        let visibleCount = min(matches.count, 8)
        let rowHeight: CGFloat = 24
        let contentHeight = CGFloat(visibleCount) * rowHeight + 8
        let width = max(260, fieldInScreen.width)
        let screenFrame = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
        var originY = fieldInScreen.minY - contentHeight - 2
        if let screenFrame, originY < screenFrame.minY {
            originY = min(fieldInScreen.maxY + 2, screenFrame.maxY - contentHeight)
        }
        let frame = NSRect(x: fieldInScreen.minX, y: originY, width: width, height: contentHeight)
        panel.setFrame(frame, display: true)
        table.tableColumns.first?.width = max(100, width - 8)
        panel.contentView?.layoutSubtreeIfNeeded()

        table.reloadData()
        table.deselectAll(nil)
        table.tile()
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        table.scrollRowToVisible(0)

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
        table.style = .plain
        table.usesAutomaticRowHeights = false
        table.headerView = nil
        table.rowHeight = 24
        table.intercellSpacing = .zero
        table.gridStyleMask = []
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

        scrollView.documentView = table
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsetsZero
        scrollView.scrollerInsets = NSEdgeInsetsZero
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        visual.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: visual.leadingAnchor, constant: 4),
            scrollView.trailingAnchor.constraint(equalTo: visual.trailingAnchor, constant: -4),
            scrollView.topAnchor.constraint(equalTo: visual.topAnchor, constant: 4),
            scrollView.bottomAnchor.constraint(equalTo: visual.bottomAnchor, constant: -4)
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
