import AppKit
import Network
import WscommanderCore

@MainActor
final class NetworkConnectionWindowController: NSWindowController, NSTextFieldDelegate {
    typealias MountOperation = (NetworkServerAddress, Bool) async throws -> [URL]

    let addressField = NSTextField()
    let recentServers = NSPopUpButton()
    let normalizedAddress = NSTextField(labelWithString: "")
    let validationMessage = NSTextField(wrappingLabelWithString: "")
    let progressIndicator = NSProgressIndicator()
    let connectButton = NSButton(title: String(localized: "Connect", comment: "Connect to the selected network server."), target: nil, action: nil)
    let cancelButton = NSButton(title: String(localized: "Cancel", comment: "Cancel connecting to a network server."), target: nil, action: nil)
    private let recentStore: RecentServersStore
    private let mountOperation: MountOperation
    private let nearbyBrowser: any NearbyServiceBrowsing
    private let progressRow = NSStackView()
    private let nearbyTable = NSTableView()
    private let nearbyScrollView = NSScrollView()
    private let nearbyServicePicker = NSPopUpButton()
    private let browseButton = NSButton(title: String(localized: "Browse", comment: "Start discovering nearby network servers."), target: nil, action: nil)
    private var nearbyServers: [NearbyServer] = []
    var onRemoteServiceSelected: ((BonjourServerProtocol, ResolvedNearbyService) -> Void)?
    private var mountTask: Task<Void, Never>?
    private(set) var parsedAddress: NetworkServerAddress?
    var onMounted: ((URL) -> Void)?

    init(recentStore: RecentServersStore, mountOperation: @escaping MountOperation, nearbyBrowser: (any NearbyServiceBrowsing)? = nil) {
        self.recentStore = recentStore
        self.mountOperation = mountOperation
        self.nearbyBrowser = nearbyBrowser ?? BonjourNearbyServiceBrowser()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 440),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = String(localized: "Connect to Server", comment: "Network server connection window title.")
        super.init(window: window)
        buildContent()
        window.delegate = self
        reloadRecentServers()
        validateAddress()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func buildContent() {
        guard let content = window?.contentView else { return }
        let form = NSStackView()
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 9
        form.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 14, right: 18)

        recentServers.setAccessibilityIdentifier("network-recent-servers")
        recentServers.setAccessibilityLabel(String(localized: "Recent servers", comment: "Accessibility label for recent network servers."))
        recentServers.target = self
        recentServers.action = #selector(selectRecentServer(_:))
        addressField.placeholderString = String(localized: "Server, server/share, or smb://user@server/share", comment: "Example formats for a network server address.")
        addressField.setAccessibilityIdentifier("network-server-address")
        addressField.setAccessibilityLabel(String(localized: "Server address", comment: "Accessibility label for network server address."))
        recentServers.nextKeyView = browseButton
        browseButton.nextKeyView = nearbyTable
        nearbyTable.nextKeyView = nearbyServicePicker
        nearbyServicePicker.nextKeyView = addressField
        addressField.nextKeyView = cancelButton
        cancelButton.nextKeyView = connectButton
        connectButton.nextKeyView = recentServers
        addressField.delegate = self
        addressField.target = self
        addressField.action = #selector(addressSubmitted(_:))
        normalizedAddress.textColor = .secondaryLabelColor
        normalizedAddress.setAccessibilityIdentifier("network-normalized-address")
        normalizedAddress.setAccessibilityLabel(String(localized: "Normalized server address", comment: "Accessibility label for the normalized network server address."))
        validationMessage.textColor = .systemRed
        validationMessage.setAccessibilityIdentifier("network-validation-message")
        validationMessage.setAccessibilityLabel(String(localized: "Address validation", comment: "Accessibility label for network address validation feedback."))
        progressIndicator.style = .spinning
        progressIndicator.isDisplayedWhenStopped = false
        progressIndicator.setAccessibilityIdentifier("network-mount-progress")
        progressIndicator.setAccessibilityLabel(String(localized: "Connecting to server", comment: "Accessibility label for network mount progress."))
        connectButton.setAccessibilityIdentifier("network-connect")
        connectButton.target = self
        connectButton.action = #selector(connectClicked(_:))
        cancelButton.setAccessibilityIdentifier("network-cancel")
        window?.initialFirstResponder = addressField
        window?.defaultButtonCell = connectButton.cell as? NSButtonCell
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked(_:))

        addRow(String(localized: "Recent servers", comment: "Label for the saved recent network server selector."), recentServers, to: form)
        addRow(String(localized: "Server address", comment: "Label for entering the network server address."), addressField, to: form)
        let nearbyHeader = NSStackView()
        nearbyHeader.orientation = .horizontal
        nearbyHeader.distribution = .equalSpacing
        nearbyHeader.addArrangedSubview(NSTextField(labelWithString: String(localized: "Nearby", comment: "Heading for nearby Bonjour servers.")))
        browseButton.target = self
        browseButton.action = #selector(browseNearby(_:))
        browseButton.setAccessibilityIdentifier("network-browse-nearby")
        nearbyHeader.addArrangedSubview(browseButton)
        nearbyTable.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("server")))
        nearbyTable.headerView = nil
        nearbyTable.delegate = self
        nearbyTable.dataSource = self
        nearbyTable.setAccessibilityIdentifier("network-nearby-servers")
        nearbyTable.setAccessibilityLabel(String(localized: "Nearby servers", comment: "List of nearby Bonjour servers."))
        nearbyScrollView.documentView = nearbyTable
        nearbyScrollView.hasVerticalScroller = true
        nearbyScrollView.heightAnchor.constraint(equalToConstant: 95).isActive = true
        form.addArrangedSubview(nearbyHeader)
        form.addArrangedSubview(nearbyScrollView)
        addRow(String(localized: "Service type", comment: "Select a protocol advertised by the selected nearby server."), nearbyServicePicker, to: form)
        nearbyServicePicker.setAccessibilityIdentifier("network-nearby-services")
        nearbyServicePicker.target = self
        nearbyServicePicker.action = #selector(selectNearbyService(_:))
        nearbyServicePicker.isHidden = true
        form.addArrangedSubview(normalizedAddress)
        form.addArrangedSubview(validationMessage)
        progressRow.orientation = .horizontal
        progressRow.spacing = 8
        progressRow.addArrangedSubview(progressIndicator)
        let progressLabel = NSTextField(labelWithString: String(localized: "Connecting…", comment: "Progress status while connecting to a network server."))
        progressLabel.setAccessibilityLabel(String(localized: "Connection status", comment: "Accessibility label for network connection progress status."))
        progressRow.addArrangedSubview(progressLabel)
        progressRow.isHidden = true
        form.addArrangedSubview(progressRow)
        let buttons = NSStackView(views: [cancelButton, connectButton])
        buttons.orientation = .horizontal
        buttons.distribution = .fillEqually
        buttons.spacing = 8
        form.addArrangedSubview(buttons)
        form.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(form)
        NSLayoutConstraint.activate([
            form.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            form.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            form.topAnchor.constraint(equalTo: content.topAnchor),
            form.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor),
            addressField.widthAnchor.constraint(equalToConstant: 430),
            recentServers.widthAnchor.constraint(equalTo: addressField.widthAnchor)
        ])
    }

    private func addRow(_ title: String, _ control: NSView, to stack: NSStackView) {
        control.setAccessibilityLabel(title)
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        let label = NSTextField(labelWithString: title)
        label.widthAnchor.constraint(equalToConstant: 105).isActive = true
        row.addArrangedSubview(label)
        row.addArrangedSubview(control)
        stack.addArrangedSubview(row)
    }

    func controlTextDidChange(_ notification: Notification) {
        guard notification.object as? NSTextField === addressField else { return }
        validateAddress()
    }

    func validateAddress() {
        do {
            let address = try NetworkServerAddress(addressField.stringValue)
            parsedAddress = address
            normalizedAddress.stringValue = String(localized: "Connect to \(address.url.absoluteString)", comment: "Summary of the normalized server address.")
            validationMessage.stringValue = address.passwordWasIgnored
                ? String(localized: "Passwords in server addresses are ignored; macOS will request credentials securely.", comment: "Security notice that embedded server passwords are ignored.")
                : ""
            validationMessage.textColor = address.passwordWasIgnored ? .secondaryLabelColor : .systemRed
            connectButton.isEnabled = mountTask == nil
        } catch {
            parsedAddress = nil
            normalizedAddress.stringValue = ""
            validationMessage.stringValue = error.localizedDescription
            validationMessage.textColor = .systemRed
            connectButton.isEnabled = false
        }
    }

    private func reloadRecentServers() {
        recentServers.removeAllItems()
        recentServers.addItem(withTitle: String(localized: "Choose a recent server…", comment: "Placeholder in the recent server list."))
        recentServers.item(at: 0)?.isEnabled = false
        do {
            for address in try recentStore.load() {
                let item = NSMenuItem(title: address.url.absoluteString, action: nil, keyEquivalent: "")
                item.representedObject = address
                recentServers.menu?.addItem(item)
            }
        } catch {
            validationMessage.stringValue = String(localized: "Could not load recent servers: \(error.localizedDescription)", comment: "Error status when recent network servers cannot be loaded.")
            validationMessage.textColor = .systemRed
        }
    }

    @objc private func selectRecentServer(_ sender: Any?) {
        guard let address = recentServers.selectedItem?.representedObject as? NetworkServerAddress else { return }
        addressField.stringValue = address.url.absoluteString
        validateAddress()
    }

    @objc private func addressSubmitted(_ sender: Any?) {
        validateAddress()
        if connectButton.isEnabled { connectClicked(sender) }
    }

    @objc private func connectClicked(_ sender: Any?) {
        guard mountTask == nil else { return }
        validateAddress()
        guard let address = parsedAddress else { return }
        setMounting(true)
        mountTask = Task { [weak self] in
            guard let self else { return }
            defer {
                mountTask = nil
                setMounting(false)
            }
            do {
                let mountedURLs = try await mountOperation(address, true)
                guard let mountedURL = mountedURLs.first else {
                    validationMessage.stringValue = String(localized: "The server connected but returned no mounted volumes.", comment: "Error status when the server connection has no mounted volume.")
                    validationMessage.textColor = .systemRed
                    return
                }
                onMounted?(mountedURL)
                do {
                    try recentStore.record(address)
                    finishSheet()
                } catch {
                    validationMessage.stringValue = String(localized: "Connected, but could not save this server to recents: \(error.localizedDescription)", comment: "Error status when a connected server cannot be saved to recents.")
                    validationMessage.textColor = .systemRed
                }
            } catch {
                validationMessage.stringValue = error.localizedDescription
                validationMessage.textColor = .systemRed
            }
        }
    }

    private func setMounting(_ mounting: Bool) {
        progressRow.isHidden = !mounting
        if mounting {
            progressIndicator.startAnimation(nil)
            NSAccessibility.post(element: validationMessage, notification: .announcementRequested, userInfo: [.announcement: String(localized: "Connecting to server.", comment: "Announcement when connecting to a network server."), .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        } else { progressIndicator.stopAnimation(nil) }
        addressField.isEnabled = !mounting
        recentServers.isEnabled = !mounting
        connectButton.isEnabled = !mounting && parsedAddress != nil
        cancelButton.isEnabled = true
        cancelButton.title = mounting ? "Cancel Connection" : "Cancel"
    }

    @objc private func cancelClicked(_ sender: Any?) {
        if let mountTask {
            cancelButton.isEnabled = false
            validationMessage.stringValue = "Cancelling connection…"
            validationMessage.textColor = .secondaryLabelColor
            mountTask.cancel()
        } else {
            finishSheet()
        }
    }

    func present(asSheetFor parent: NSWindow, onDismiss: (() -> Void)? = nil) {
        guard let window else { return }
        parent.beginSheet(window) { _ in onDismiss?() }
        window.makeFirstResponder(addressField)
    }

    private func finishSheet() {
        nearbyBrowser.stop()
        guard let window else { return }
        if let parent = window.sheetParent { parent.endSheet(window) }
        else { window.close() }
    }
}

@MainActor
protocol NearbyServiceBrowsing: AnyObject {
    func start(_ update: @escaping ([BonjourServiceRecord]) -> Void)
    func stop()
    func resolve(_ record: BonjourServiceRecord) async throws -> ResolvedNearbyService
}

struct ResolvedNearbyService: Sendable {
    let host: String
    let port: UInt16
}

@MainActor
final class BonjourNearbyServiceBrowser: NearbyServiceBrowsing {
    private var browsers: [NWBrowser] = []
    private var endpoints: [BonjourServiceRecord: NWEndpoint] = [:]
    private var current: Set<BonjourServiceRecord> = []
    private var update: (([BonjourServiceRecord]) -> Void)?

    func start(_ update: @escaping ([BonjourServiceRecord]) -> Void) {
        stop()
        self.update = update
        for type in BonjourServerProtocol.allCases {
            let browser = NWBrowser(for: .bonjour(type: type.rawValue, domain: nil), using: .tcp)
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                Task { @MainActor in self?.replaceResults(results, type: type) }
            }
            browser.start(queue: .main)
            browsers.append(browser)
        }
    }

    func stop() {
        browsers.forEach { $0.cancel() }
        browsers.removeAll()
        endpoints.removeAll()
        current.removeAll()
        update = nil
    }

    private func replaceResults(_ results: Set<NWBrowser.Result>, type: BonjourServerProtocol) {
        let before = current.filter { $0.type == type }
        for record in before { endpoints.removeValue(forKey: record) }
        current.subtract(before)
        for result in results {
            guard case let .service(name, serviceType, domain, _) = result.endpoint,
                  serviceType == type.rawValue else { continue }
            let record = BonjourServiceRecord(name: name, domain: domain, type: type)
            current.insert(record)
            endpoints[record] = result.endpoint
        }
        update?(Array(current))
    }

    func resolve(_ record: BonjourServiceRecord) async throws -> ResolvedNearbyService {
        guard let endpoint = endpoints[record] else { throw NearbyResolutionError.serviceUnavailable }
        return try await Self.connect(endpoint)
    }

    nonisolated private static func connect(_ endpoint: NWEndpoint) async throws -> ResolvedNearbyService {
        let connection = NWConnection(to: endpoint, using: .tcp)
        return try await withCheckedThrowingContinuation { continuation in
            let completion = NearbyResolutionCompletion(connection: connection, continuation: continuation)
            connection.stateUpdateHandler = { [completion] state in
                switch state {
                case .ready:
                    guard let endpoint = connection.currentPath?.remoteEndpoint,
                          case let .hostPort(host, port) = endpoint else {
                        completion.finish(.failure(NearbyResolutionError.missingAddress)); return
                    }
                    let hostString: String
                    switch host {
                    case .name(let name, _): hostString = name
                    case .ipv4(let address): hostString = address.debugDescription
                    case .ipv6(let address): hostString = address.debugDescription
                    @unknown default: hostString = ""
                    }
                    guard !hostString.isEmpty else { completion.finish(.failure(NearbyResolutionError.missingAddress)); return }
                    completion.finish(.success(ResolvedNearbyService(host: hostString, port: port.rawValue)))
                case .failed(let error): completion.finish(.failure(error))
                case .cancelled: completion.finish(.failure(NearbyResolutionError.serviceUnavailable))
                default: break
                }
            }
            connection.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 8) {
                completion.finish(.failure(NearbyResolutionError.timedOut))
            }
        }
    }

}

enum NearbyResolutionError: LocalizedError {
    case serviceUnavailable
    case timedOut
    case missingAddress

    var errorDescription: String? {
        switch self {
        case .serviceUnavailable: String(localized: "This nearby server is no longer available. Browse again and select a current result.", comment: "Actionable status when a Bonjour server disappears before selection.")
        case .timedOut: String(localized: "Could not resolve this nearby server in time. Check that it is online and try Browse again.", comment: "Actionable status when resolving a nearby server times out.")
        case .missingAddress: String(localized: "The nearby server did not provide a usable host address. Try connecting by entering its address.", comment: "Actionable status when Bonjour resolution returns no address.")
        }
    }
}

extension NetworkConnectionWindowController: NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { nearbyServers.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard nearbyServers.indices.contains(row) else { return nil }
        let server = nearbyServers[row]
        let services = server.services.map(\.rawValue).sorted().joined(separator: ", ")
        let label = NSTextField(labelWithString: String(localized: "Nearby service entry: \(server.name) · \(services)", comment: "Nearby server name with its advertised protocols."))
        label.lineBreakMode = .byTruncatingTail
        label.setAccessibilityLabel(String(localized: "Nearby service details for \(server.name): \(services)", comment: "Accessibility description of a nearby server and its advertised protocols."))
        return label
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = nearbyTable.selectedRow
        guard nearbyServers.indices.contains(row) else { return }
        let services = nearbyServers[row].services.sorted { $0.rawValue < $1.rawValue }
        nearbyServicePicker.removeAllItems()
        if services.count > 1 {
            nearbyServicePicker.addItem(withTitle: String(localized: "Choose a service…", comment: "Placeholder in the nearby server protocol selector."))
            nearbyServicePicker.lastItem?.isEnabled = false
        }
        for service in services {
            nearbyServicePicker.addItem(withTitle: service.rawValue)
            nearbyServicePicker.lastItem?.representedObject = service
        }
        nearbyServicePicker.isHidden = services.count <= 1
        if services.count == 1 {
            selectNearbyService(nearbyServicePicker)
        } else {
            validationMessage.stringValue = String(localized: "Choose a service type to connect.", comment: "Status prompting users to choose one protocol when a nearby server advertises several.")
            validationMessage.textColor = .secondaryLabelColor
        }
    }

    @objc func selectNearbyService(_ sender: Any?) {
        guard nearbyServers.indices.contains(nearbyTable.selectedRow),
              let type = nearbyServicePicker.selectedItem?.representedObject as? BonjourServerProtocol else { return }
        let server = nearbyServers[nearbyTable.selectedRow]
        let record = BonjourServiceRecord(name: server.name, domain: server.domain, type: type)
        validationMessage.stringValue = String(localized: "Resolving nearby server…", comment: "Status while resolving a Bonjour service address.")
        Task { [weak self] in
            guard let self else { return }
            do {
                let resolved = try await nearbyBrowser.resolve(record)
                if type.usesRemoteConnectionWindow {
                    onRemoteServiceSelected?(type, resolved)
                } else if let url = BonjourAddressFormatter.url(for: type, host: resolved.host, port: resolved.port) {
                    addressField.stringValue = url.absoluteString
                    validateAddress()
                } else {
                    throw NearbyResolutionError.missingAddress
                }
            } catch {
                validationMessage.stringValue = error.localizedDescription
                validationMessage.textColor = .systemRed
            }
        }
    }

    @objc func browseNearby(_ sender: Any?) {
        validationMessage.stringValue = String(localized: "Searching the local network…", comment: "Status while searching for nearby Bonjour servers.")
        validationMessage.textColor = .secondaryLabelColor
        nearbyBrowser.start { [weak self] records in
            guard let self else { return }
            var state = NearbyServersState()
            state.apply(records)
            nearbyServers = state.servers
            nearbyTable.reloadData()
            validationMessage.stringValue = nearbyServers.isEmpty
                ? String(localized: "No nearby servers found. Check that your server is advertising Bonjour services.", comment: "Status when Bonjour discovery returns no servers.")
                : String(localized: "Select a nearby server to connect.", comment: "Status when nearby Bonjour servers are available.")
        }
    }

    func windowWillClose(_ notification: Notification) { nearbyBrowser.stop() }
}

private final class NearbyResolutionCompletion: @unchecked Sendable {
    private let connection: NWConnection
    private let continuation: CheckedContinuation<ResolvedNearbyService, Error>
    private let lock = NSLock()
    private var completed = false

    init(connection: NWConnection, continuation: CheckedContinuation<ResolvedNearbyService, Error>) {
        self.connection = connection
        self.continuation = continuation
    }

    func finish(_ result: Result<ResolvedNearbyService, Error>) {
        lock.lock()
        guard !completed else { lock.unlock(); return }
        completed = true
        lock.unlock()
        connection.cancel()
        continuation.resume(with: result)
    }
}
