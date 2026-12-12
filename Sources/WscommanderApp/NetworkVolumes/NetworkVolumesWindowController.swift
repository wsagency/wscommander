import AppKit
import SystemConfiguration
import WscommanderCore

enum ConnectedNetworkLocation {
    case mounted(NetworkVolumeInfo)
    case remote(RemoteConnectionProfile)

    var location: PaneLocation {
        switch self {
        case .mounted(let volume): .local(volume.url)
        case .remote(let profile): .remote(profileID: profile.id, path: profile.initialPath)
        }
    }

    var name: String {
        switch self {
        case .mounted(let volume): volume.name
        case .remote(let profile): profile.initialPath == "/" ? profile.remoteLabel : "\(profile.remoteLabel) · \(profile.initialPath)"
        }
    }

    var protocolName: String {
        switch self {
        case .mounted(let volume): volume.protocolName ?? String(localized: "Unknown")
        case .remote(let profile): profile.protocolKind.title
        }
    }

    private var address: URLComponents? {
        let url: URL?
        switch self {
        case .mounted(let volume): url = volume.serverURL
        case .remote(let profile):
            if profile.protocolKind.usesHTTPS { return URLComponents(string: profile.httpDisplayPath("/")) }
            url = BonjourAddressFormatter.url(for: profile.protocolKind == .ftp ? .ftp : .sftp,
                                              host: profile.host, port: profile.port)
        }
        return url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
    }

    var server: String {
        if let address, let host = address.host {
            return address.port.map { "\(host):\($0)" } ?? host
        }
        if case .remote(let profile) = self { return profile.host }
        return String(localized: "Unknown")
    }

    func usesProtocol(_ service: BonjourServerProtocol) -> Bool {
        address?.scheme?.lowercased() == service.displayScheme
    }

    func matches(_ service: BonjourServiceRecord, endpoint: ResolvedNearbyService?) -> Bool {
        guard usesProtocol(service.type), let address, let host = address.host else { return false }
        let advertisedName = "\(service.name).\(service.type.rawValue).\(service.domain)"
        // macOS can use the DNS-SD service name itself in the mount source.
        if case .mounted = self, ResolvedNearbyService.sameHost(host, advertisedName) {
            return address.port == nil || address.port == endpoint.map { Int($0.port) }
        }
        guard let endpoint else { return false }
        return ResolvedNearbyService.sameHost(host, endpoint.host) &&
            (address.port ?? Int(service.type.defaultPort)) == Int(endpoint.port)
    }
}

@MainActor
final class NetworkVolumesWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    typealias ConnectResolvedService = (ResolvedNearbyService) throws -> Void

    var onOpen: ((ConnectedNetworkLocation) async throws -> Void)?
    var onDisconnect: ((ConnectedNetworkLocation) async throws -> Void)?
    /// Captures the connection's destination in the click handler, before resolving the service.
    var prepareConnect: ((BonjourServerProtocol) -> ConnectResolvedService?)?
    var onConnectByAddress: (() -> Void)?
    var onClose: (() -> Void)?

    private let browser: any NearbyServiceBrowsing
    private let mountedVolumes: @Sendable () -> [NetworkVolumeInfo]
    private let connectedProfiles: () async throws -> [RemoteConnectionProfile]
    private var connected: [ConnectedNetworkLocation] = []
    private var nearby: [BonjourServiceRecord] = []
    private var browsing = false
    private var discoveryGeneration = 0
    private var attemptedResolutions: Set<BonjourServiceRecord> = []
    private var endpoints: [BonjourServiceRecord: ResolvedNearbyService] = [:]
    private var matchingTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var actionTask: Task<Void, Never>?
    var isPerformingAction: Bool { actionTask != nil }

    private let connectedTable = NSTableView()
    private let nearbyTable = NSTableView()
    private let connectedStatus = NSTextField(wrappingLabelWithString: "")
    private let nearbyStatus = NSTextField(wrappingLabelWithString: "")
    private let actionStatus = NSTextField(wrappingLabelWithString: "")
    private let openButton = NSButton(title: String(localized: "Open"), target: nil, action: nil)
    private let disconnectButton = NSButton(title: String(localized: "Disconnect"), target: nil, action: nil)
    private let browseButton = NSButton(title: String(localized: "Browse Nearby"), target: nil, action: nil)
    private let connectButton = NSButton(title: String(localized: "Connect"), target: nil, action: nil)
    private let addressButton = NSButton(title: String(localized: "Connect to Server…"), target: nil, action: nil)
    private let refreshButton = NSButton(title: String(localized: "Refresh"), target: nil, action: nil)
    private let closeButton = NSButton(title: String(localized: "Close"), target: nil, action: nil)

    init(browser: any NearbyServiceBrowsing, mountedVolumes: @escaping @Sendable () -> [NetworkVolumeInfo],
         connectedProfiles: @escaping () async throws -> [RemoteConnectionProfile]) {
        self.browser = browser
        self.mountedVolumes = mountedVolumes
        self.connectedProfiles = connectedProfiles
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 480),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = String(localized: "Network Volumes")
        window.contentMinSize = NSSize(width: 590, height: 420)
        super.init(window: window)
        shouldCascadeWindows = false
        window.delegate = self
        buildContent()
        let notifications = NSWorkspace.shared.notificationCenter
        notifications.addObserver(self, selector: #selector(mountsChanged(_:)), name: NSWorkspace.didMountNotification, object: nil)
        notifications.addObserver(self, selector: #selector(mountsChanged(_:)), name: NSWorkspace.didUnmountNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func buildContent() {
        guard let window, let content = window.contentView else { return }
        let connectedTitle = String(localized: "Connected volumes")
        let nearbyTitle = String(localized: "Nearby servers")
        let serverTitle = String(localized: "Server")
        let protocolTitle = String(localized: "Protocol")
        let connectedList = makeTable(connectedTable, id: "network-volumes-connected", title: connectedTitle,
                                      columns: [("name", String(localized: "Name"), 238), ("server", serverTitle, 248),
                                                ("protocol", protocolTitle, 144)], doubleAction: #selector(openSelected(_:)))
        let nearbyList = makeTable(nearbyTable, id: "network-volumes-nearby", title: nearbyTitle,
                                   columns: [("server", serverTitle, 238), ("protocol", protocolTitle, 144),
                                             ("volumes", connectedTitle, 248)], doubleAction: #selector(connectSelected(_:)))
        let buttons: [(NSButton, String, Selector)] = [
            (openButton, "open", #selector(openSelected(_:))), (disconnectButton, "disconnect", #selector(disconnectSelected(_:))),
            (browseButton, "browse", #selector(browseNearby(_:))), (connectButton, "connect", #selector(connectSelected(_:))),
            (addressButton, "address", #selector(connectByAddress(_:))), (refreshButton, "refresh", #selector(refresh(_:))),
            (closeButton, "close", #selector(closeWindow(_:)))
        ]
        for (button, id, action) in buttons {
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
            button.setAccessibilityIdentifier("network-volumes-\(id)")
        }
        closeButton.keyEquivalent = "\u{1b}"
        refreshButton.keyEquivalent = "r"
        refreshButton.keyEquivalentModifierMask = .command
        for (status, id) in [(connectedStatus, "connected-status"), (nearbyStatus, "nearby-status"), (actionStatus, "status")] {
            status.textColor = .secondaryLabelColor
            status.maximumNumberOfLines = 2
            status.setAccessibilityIdentifier("network-volumes-\(id)")
        }
        let footer = NSStackView(views: [addressButton, NSView(), refreshButton, closeButton])
        footer.spacing = 8
        let form = NSStackView(views: [heading(connectedTitle, buttons: [disconnectButton, openButton]), connectedList, connectedStatus,
                                       heading(nearbyTitle, buttons: [browseButton, connectButton]), nearbyList, nearbyStatus,
                                       actionStatus, footer])
        form.orientation = .vertical
        form.alignment = .width
        form.spacing = 8
        form.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(form)
        NSLayoutConstraint.activate([
            form.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            form.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            form.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            form.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            connectedList.heightAnchor.constraint(equalTo: nearbyList.heightAnchor),
            connectedList.heightAnchor.constraint(greaterThanOrEqualToConstant: 92)
        ])
        window.initialFirstResponder = connectedTable
        let keyViews = [connectedTable, disconnectButton, openButton, browseButton, nearbyTable,
                        connectButton, addressButton, refreshButton, closeButton] as [NSView]
        for (view, next) in zip(keyViews, keyViews.dropFirst() + [keyViews[0]]) { view.nextKeyView = next }
        updateButtons()
        showStatus(String(localized: "Loading…"), in: connectedStatus)
    }

    private func heading(_ title: String, buttons: [NSButton]) -> NSStackView {
        let label = NSTextField(labelWithString: title)
        label.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let row = NSStackView(views: [label, NSView()] + buttons)
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    private func makeTable(_ table: NSTableView, id: String, title: String,
                           columns: [(id: String, title: String, width: CGFloat)], doubleAction: Selector) -> NSScrollView {
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.doubleAction = doubleAction
        table.rowHeight = 23
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.allowsColumnReordering = false
        table.setAccessibilityIdentifier(id)
        table.setAccessibilityLabel(title)
        for definition in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(definition.id))
            column.title = definition.title
            column.width = definition.width
            column.minWidth = 100
            column.resizingMask = [.autoresizingMask, .userResizingMask]
            table.addTableColumn(column)
        }
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.documentView = table
        return scroll
    }

    func refreshConnections() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self, mountedVolumes, connectedProfiles] in
            let mounts = await Task.detached(priority: .userInitiated, operation: mountedVolumes).value
            guard !Task.isCancelled else { return }
            var locations = mounts.map(ConnectedNetworkLocation.mounted)
            var failure: String?
            do { locations.append(contentsOf: try await connectedProfiles().map(ConnectedNetworkLocation.remote)) }
            catch { failure = error.localizedDescription }
            guard let self, !Task.isCancelled else { return }
            let selection = selectedConnection?.location
            connected = locations.sorted {
                let order = $0.server.localizedStandardCompare($1.server)
                if order != .orderedSame { return order == .orderedAscending }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            reload(connectedTable, selecting: connected.firstIndex { $0.location == selection })
            if let failure {
                showStatus(String(localized: "Could not load remote sessions: \(failure)"), in: connectedStatus, isError: true)
            } else {
                showStatus(connected.isEmpty ? String(localized: "No connected network volumes or remote sessions.") : "", in: connectedStatus)
            }
            updateNearbyMatches()
            resolveForMatching()
        }
    }

    @objc private func mountsChanged(_ notification: Notification) { refreshConnections() }

    @objc private func refresh(_ sender: Any?) {
        showStatus("", in: actionStatus)
        refreshConnections()
        if browsing { browseNearby(sender) }
    }

    func startBrowsingIfNeeded() {
        guard !browsing else { return }
        browseNearby(nil)
    }

    @objc private func browseNearby(_ sender: Any?) {
        browsing = true
        discoveryGeneration += 1
        let generation = discoveryGeneration
        matchingTask?.cancel()
        matchingTask = nil
        attemptedResolutions.removeAll()
        endpoints.removeAll()
        nearby.removeAll()
        reload(nearbyTable, selecting: nil)
        showStatus(String(localized: "Searching the local network…"), in: nearbyStatus)
        let computerName = SCDynamicStoreCopyComputerName(nil, nil) as String?
        browser.start({ [weak self] records in
            guard let self, discoveryGeneration == generation else { return }
            let selection = selectedService
            let byServer = Dictionary(grouping: records, by: \.identity)
            var state = NearbyServersState()
            state.apply(records)
            nearby = state.servers(computerName: computerName).flatMap { server in
                BonjourServerProtocol.preferredServices(in: server.services).compactMap { type in
                    byServer[server.id]?.first { $0.type == type }
                }
            }
            let current = Set(nearby)
            endpoints = endpoints.filter { current.contains($0.key) }
            attemptedResolutions.formIntersection(current)
            reload(nearbyTable, selecting: nearby.firstIndex { $0 == selection })
            showStatus(nearby.isEmpty ? String(localized: "No nearby servers found. Check that your server is advertising Bonjour services.") : "", in: nearbyStatus)
            resolveForMatching()
        }, onUnavailable: { [weak self] in
            guard let self, discoveryGeneration == generation, nearby.isEmpty else { return }
            showStatus(String(localized: "Nearby search is unavailable. Check Local Network access or enter a server address."),
                       in: nearbyStatus, isError: true)
        })
    }

    private func resolveForMatching() {
        // Only look up advertisements for protocols with an active mount or session.
        guard matchingTask == nil, let record = nearby.first(where: { record in
            !attemptedResolutions.contains(record) && connected.contains { $0.usesProtocol(record.type) }
        }) else { return }
        attemptedResolutions.insert(record)
        matchingTask = Task { [weak self, browser] in
            let endpoint = try? await browser.resolve(record)
            guard let self, !Task.isCancelled else { return }
            matchingTask = nil
            if nearby.contains(record) {
                endpoints[record] = endpoint
                updateNearbyMatches()
            }
            resolveForMatching()
        }
    }

    private var selectedConnection: ConnectedNetworkLocation? {
        let row = connectedTable.selectedRow
        return connected.indices.contains(row) ? connected[row] : nil
    }

    private var selectedService: BonjourServiceRecord? {
        let row = nearbyTable.selectedRow
        return nearby.indices.contains(row) ? nearby[row] : nil
    }

    private func reload(_ table: NSTableView, selecting row: Int?) {
        table.reloadData()
        if let row { table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        else { table.deselectAll(nil) }
        updateButtons()
    }

    private func updateNearbyMatches() {
        guard !nearby.isEmpty else { return }
        nearbyTable.reloadData(forRowIndexes: IndexSet(integersIn: nearby.indices), columnIndexes: IndexSet(integer: 2))
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === connectedTable ? connected.count : nearby.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let value: String
        if tableView === connectedTable {
            let item = connected[row]
            switch tableColumn?.identifier.rawValue {
            case "server": value = item.server
            case "protocol": value = item.protocolName
            default: value = item.name
            }
        } else {
            let service = nearby[row]
            switch tableColumn?.identifier.rawValue {
            case "protocol": value = service.type.displayName
            case "volumes":
                let names = connected.filter { $0.matches(service, endpoint: endpoints[service]) }.map(\.name)
                value = names.isEmpty ? "—" : names.joined(separator: ", ")
            default: value = service.name
            }
        }
        let field = NSTextField(labelWithString: value)
        field.lineBreakMode = .byTruncatingTail
        field.toolTip = value
        return field
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateButtons() }

    private func updateButtons() {
        let available = !isPerformingAction
        openButton.isEnabled = available && selectedConnection != nil
        disconnectButton.isEnabled = openButton.isEnabled
        connectButton.isEnabled = available && selectedService != nil
        browseButton.isEnabled = available
        refreshButton.isEnabled = available
        addressButton.isEnabled = available
    }

    private func showStatus(_ message: String, in label: NSTextField, isError: Bool = false) {
        label.stringValue = message
        label.isHidden = message.isEmpty
        label.textColor = isError ? .systemRed : .secondaryLabelColor
        if isError {
            NSAccessibility.post(element: label, notification: .announcementRequested,
                                 userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }

    private func perform(_ message: String, operation: @escaping (NetworkVolumesWindowController) async throws -> Void) {
        guard actionTask == nil else { return }
        showStatus(message, in: actionStatus)
        actionTask = Task { [weak self] in
            guard let self else { return }
            defer { actionTask = nil; updateButtons() }
            do {
                try await operation(self)
                if !Task.isCancelled { showStatus("", in: actionStatus) }
            } catch is CancellationError {
                showStatus("", in: actionStatus)
            } catch {
                guard !Task.isCancelled else { return }
                showStatus(error.localizedDescription, in: actionStatus, isError: true)
                refreshConnections()
            }
        }
        updateButtons()
    }

    @objc private func openSelected(_ sender: Any?) {
        guard (sender as? NSTableView)?.clickedRow != -1, let item = selectedConnection else { return }
        perform(String(localized: "Opening…")) { controller in
            try await controller.onOpen?(item)
            controller.close()
        }
    }

    @objc private func disconnectSelected(_ sender: Any?) {
        guard let item = selectedConnection else { return }
        perform(String(localized: "Disconnecting…")) { controller in
            try await controller.onDisconnect?(item)
            controller.refreshConnections()
        }
    }

    @objc private func connectSelected(_ sender: Any?) {
        guard !isPerformingAction, (sender as? NSTableView)?.clickedRow != -1, let record = selectedService,
              let connect = prepareConnect?(record.type) else { return }
        perform(String(localized: "Resolving nearby server…")) { controller in
            try Task.checkCancellation()
            let endpoint = try await controller.browser.resolve(record)
            try Task.checkCancellation()
            guard controller.nearby.contains(record) else { throw NearbyResolutionError.serviceUnavailable }
            try connect(endpoint)
        }
    }

    @objc private func connectByAddress(_ sender: Any?) { onConnectByAddress?() }

    @objc private func closeWindow(_ sender: Any?) { window?.performClose(sender) }

    func windowDidBecomeKey(_ notification: Notification) { refreshConnections() }

    func windowWillClose(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        discoveryGeneration += 1
        browser.stop()
        matchingTask?.cancel()
        refreshTask?.cancel()
        actionTask?.cancel()
        onClose?()
        if let window, let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .cancel) }
    }
}
