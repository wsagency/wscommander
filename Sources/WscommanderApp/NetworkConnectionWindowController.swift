import AppKit
import dnssd
import WscommanderCore
import Network
import SystemConfiguration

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
    private let mountedVolumePicker = NSPopUpButton()
    private var mountedVolumeRow: NSStackView?
    private var nearbyServers: [NearbyServer] = []
    var onRemoteAddress: ((URL) -> Void)?
    private var mountTask: Task<Void, Never>?
    private var nearbyResolutionTask: Task<Void, Never>?
    private var nearbyResolutionGeneration = 0
    private var isReloadingNearbyResults = false
    private var isDismissed = false
    private var onDismiss: (() -> Void)?
    private(set) var parsedAddress: NetworkServerAddress?
    private(set) weak var presentationParent: NSWindow?
    var onMountsChanged: (() -> Void)?
    var onMounted: ((URL) -> Void)?

    init(recentStore: RecentServersStore, mountOperation: @escaping MountOperation, nearbyBrowser: (any NearbyServiceBrowsing)? = nil) {
        self.recentStore = recentStore
        self.mountOperation = mountOperation
        self.nearbyBrowser = nearbyBrowser ?? BonjourNearbyServiceBrowser()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 520),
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
        recentServers.setAccessibilityIdentifier("network-recent-servers")
        recentServers.setAccessibilityLabel(String(localized: "Recent servers", comment: "Accessibility label for recent network servers."))
        recentServers.target = self
        recentServers.action = #selector(selectRecentServer(_:))
        addressField.placeholderString = String(localized: "Server, server/share, or smb://user@server/share", comment: "Example formats for a network server address.")
        addressField.setAccessibilityIdentifier("network-server-address")
        addressField.setAccessibilityLabel(String(localized: "Server address", comment: "Accessibility label for network server address."))
        addressField.delegate = self
        addressField.target = self
        addressField.action = #selector(addressSubmitted(_:))
        normalizedAddress.textColor = .secondaryLabelColor
        normalizedAddress.setAccessibilityIdentifier("network-normalized-address")
        normalizedAddress.setAccessibilityLabel(String(localized: "Normalized server address", comment: "Accessibility label for the normalized connection URL."))
        normalizedAddress.setAccessibilityHelp(String(localized: "The normalized server URL that will be used when connecting.", comment: "Help explaining the normalized connection URL."))
        validationMessage.textColor = .systemRed
        validationMessage.setAccessibilityIdentifier("network-validation-message")
        validationMessage.setAccessibilityLabel(String(localized: "Connection status", comment: "Accessibility label for address errors and connection status."))
        validationMessage.setAccessibilityHelp(String(localized: "Shows address validation errors and current connection status.", comment: "Help describing the connection status message."))
        progressIndicator.style = .spinning
        progressIndicator.isDisplayedWhenStopped = false
        connectButton.setAccessibilityIdentifier("network-connect")
        connectButton.target = self
        connectButton.action = #selector(connectClicked(_:))
        cancelButton.setAccessibilityIdentifier("network-cancel")
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked(_:))
        window?.initialFirstResponder = addressField
        window?.defaultButtonCell = connectButton.cell as? NSButtonCell
        addRow(String(localized: "Recent servers", comment: "Label for the saved recent network server selector."), recentServers, to: form)
        addRow(String(localized: "Server address", comment: "Label for entering the network server address."), addressField, to: form)
        let nearbyHeader = NSStackView()
        nearbyHeader.orientation = .horizontal
        nearbyHeader.alignment = .centerY
        nearbyHeader.distribution = .equalSpacing
        browseButton.target = self
        browseButton.action = #selector(browseNearby(_:))
        browseButton.setAccessibilityIdentifier("network-browse-nearby")
        nearbyHeader.addArrangedSubview(browseButton)
        nearbyTable.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("server")))
        nearbyTable.headerView = nil
        nearbyTable.delegate = self
        nearbyTable.dataSource = self
        nearbyTable.rowHeight = 32
        nearbyTable.setAccessibilityIdentifier("network-nearby-servers")
        nearbyTable.setAccessibilityLabel(String(localized: "Nearby servers", comment: "List of nearby Bonjour servers."))
        nearbyScrollView.documentView = nearbyTable
        nearbyScrollView.hasVerticalScroller = true
        nearbyScrollView.heightAnchor.constraint(equalToConstant: 168).isActive = true
        nearbyServicePicker.setAccessibilityIdentifier("network-nearby-services")
        nearbyServicePicker.target = self
        nearbyServicePicker.action = #selector(selectNearbyService(_:))
        nearbyServicePicker.isHidden = true
        addRow(String(localized: "Nearby", comment: "Heading for nearby Bonjour servers."), nearbyHeader, to: form)
        let nearbyListRow = NSStackView()
        nearbyListRow.orientation = .horizontal
        nearbyListRow.alignment = .centerY
        nearbyListRow.spacing = 10
        let nearbyLabelColumn = NSView()
        nearbyLabelColumn.widthAnchor.constraint(equalToConstant: 120).isActive = true
        nearbyListRow.addArrangedSubview(nearbyLabelColumn)
        nearbyListRow.addArrangedSubview(nearbyScrollView)
        form.addArrangedSubview(nearbyListRow)
        addRow(String(localized: "Service type", comment: "Select a protocol advertised by the selected nearby server."), nearbyServicePicker, to: form)
        mountedVolumePicker.target = self
        mountedVolumePicker.action = #selector(selectMountedVolume(_:))
        mountedVolumePicker.setAccessibilityIdentifier("network-mounted-volume")
        mountedVolumeRow = addRow(String(localized: "Volume to open"), mountedVolumePicker, to: form)
        mountedVolumeRow?.isHidden = true
        normalizedAddress.maximumNumberOfLines = 2
        normalizedAddress.lineBreakMode = .byWordWrapping
        validationMessage.maximumNumberOfLines = 3
        validationMessage.lineBreakMode = .byWordWrapping
        form.addArrangedSubview(normalizedAddress)
        form.addArrangedSubview(validationMessage)
        progressRow.orientation = .horizontal
        progressRow.spacing = 8
        progressRow.addArrangedSubview(progressIndicator)
        let progressLabel = NSTextField(labelWithString: String(localized: "Connecting…", comment: "Progress status while connecting to a network server."))
        progressLabel.setAccessibilityLabel(String(localized: "Connection status", comment: "Accessibility label for address errors and connection status."))
        progressRow.addArrangedSubview(progressLabel)
        progressRow.isHidden = true
        form.addArrangedSubview(progressRow)
        let buttons = NSStackView(views: [cancelButton, connectButton])
        buttons.orientation = .horizontal
        buttons.alignment = .centerY
        buttons.spacing = 8
        buttons.setContentHuggingPriority(.required, for: .horizontal)
        let buttonSpacer = NSView()
        buttonSpacer.setContentHuggingPriority(.defaultLow, for: .vertical)
        form.addArrangedSubview(buttonSpacer)
        let buttonRow = NSStackView(views: [NSView(), buttons])
        buttonRow.orientation = .horizontal
        form.addArrangedSubview(buttonRow)
        form.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(form)
        NSLayoutConstraint.activate([
            form.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            form.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            form.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            form.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            addressField.widthAnchor.constraint(equalTo: form.widthAnchor, constant: -130),
            recentServers.widthAnchor.constraint(equalTo: addressField.widthAnchor),
            nearbyListRow.widthAnchor.constraint(equalTo: form.widthAnchor),
            nearbyScrollView.widthAnchor.constraint(equalTo: form.widthAnchor, constant: -130),
            nearbyServicePicker.widthAnchor.constraint(equalTo: form.widthAnchor, constant: -130),
            mountedVolumePicker.widthAnchor.constraint(equalTo: addressField.widthAnchor),
            nearbyTable.widthAnchor.constraint(equalTo: nearbyScrollView.widthAnchor),
            normalizedAddress.widthAnchor.constraint(equalTo: form.widthAnchor),
            validationMessage.widthAnchor.constraint(equalTo: form.widthAnchor),
            buttonRow.widthAnchor.constraint(equalTo: form.widthAnchor)
        ])
        recentServers.nextKeyView = browseButton
        browseButton.nextKeyView = nearbyTable
        nearbyTable.nextKeyView = nearbyServicePicker
        nearbyServicePicker.nextKeyView = addressField
        addressField.nextKeyView = mountedVolumePicker
        mountedVolumePicker.nextKeyView = cancelButton
        cancelButton.nextKeyView = connectButton
        connectButton.nextKeyView = recentServers
    }

    @discardableResult
    private func addRow(_ title: String, _ control: NSView, to stack: NSStackView) -> NSStackView {
        control.setAccessibilityLabel(title)
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        let label = NSTextField(labelWithString: title)
        label.widthAnchor.constraint(equalToConstant: 120).isActive = true
        row.addArrangedSubview(label)
        row.addArrangedSubview(control)
        stack.addArrangedSubview(row)
        return row
    }

    func controlTextDidChange(_ notification: Notification) {
        guard notification.object as? NSTextField === addressField else { return }
        cancelNearbyResolution()
        validateAddress()
    }

    func validateAddress() {
        guard !isChoosingVolume else { return }
        let trimmed = addressField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            parsedAddress = nil
            normalizedAddress.stringValue = ""
            validationMessage.stringValue = ""
            connectButton.isEnabled = false
            return
        }
        if trimmed != addressField.stringValue { addressField.stringValue = trimmed }
        do {
            let address = try NetworkServerAddress(trimmed)
            if let scheme = address.url.scheme, RemoteProtocol(rawValue: scheme) != nil, address.url.port == 0 {
                throw NetworkVolumeError.invalidAddress
            }
            parsedAddress = address
            normalizedAddress.stringValue = String(localized: "Connect to \(address.url.absoluteString)", comment: "Summary of the normalized server address.")
            validationMessage.stringValue = addressHint(address)
            validationMessage.textColor = .secondaryLabelColor
            connectButton.isEnabled = mountTask == nil
        } catch {
            parsedAddress = nil
            normalizedAddress.stringValue = ""
            validationMessage.stringValue = error.localizedDescription
            validationMessage.textColor = .systemRed
            connectButton.isEnabled = false
        }
    }

    private func addressHint(_ address: NetworkServerAddress) -> String {
        if address.passwordWasIgnored {
            if let scheme = address.url.scheme, RemoteProtocol(rawValue: scheme) != nil {
                return String(localized: "Passwords in server addresses are ignored. Enter the password in the remote connection window.")
            }
            return String(localized: "Passwords in server addresses are ignored; macOS will request credentials securely.", comment: "Security notice that embedded server passwords are ignored.")
        }
        guard address.url.path.isEmpty || address.url.path == "/" else { return "" }
        switch address.url.scheme {
        case "nfs": return String(localized: "If required, enter the full NFS export address (nfs://server/export).")
        case "http", "https": return String(localized: "If required, enter the full WebDAV address, including its path.")
        default: return ""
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
        cancelNearbyResolution()
        guard let address = recentServers.selectedItem?.representedObject as? NetworkServerAddress else { return }
        addressField.stringValue = address.url.absoluteString
        validateAddress()
    }

    @objc private func addressSubmitted(_ sender: Any?) {
        validateAddress()
        if connectButton.isEnabled { connectClicked(sender) }
    }

    @objc private func connectClicked(_ sender: Any?) {
        guard !isDismissed, mountTask == nil else { return }
        if isChoosingVolume {
            guard let url = mountedVolumePicker.selectedItem?.representedObject as? URL else { return }
            onMounted?(url)
            dismiss()
            return
        }
        cancelNearbyResolution()
        validateAddress()
        guard let address = parsedAddress else { return }
        if address.url.scheme == "sftp" || address.url.scheme == "ftp" {
            dismiss()
            onRemoteAddress?(address.url)
            return
        }
        setMounting(true)
        mountTask = Task { [weak self] in
            guard let self else { return }
            defer {
                mountTask = nil
                if !isDismissed { setMounting(false) }
            }
            do {
                try Task.checkCancellation()
                let mountedURLs = try await mountOperation(address, true)
                try Task.checkCancellation()
                guard let mountedURL = mountedURLs.first else {
                    validationMessage.stringValue = String(localized: "The server connected but returned no mounted volumes.", comment: "Error status when the server connection has no mounted volume.")
                    validationMessage.textColor = .systemRed
                    return
                }
                onMountsChanged?()
                var savedRecent = true
                do {
                    try recentStore.record(address)
                } catch {
                    savedRecent = false
                    validationMessage.stringValue = String(localized: "Connected, but could not save this server to recents: \(error.localizedDescription)", comment: "Error status when a connected server cannot be saved to recents.")
                    validationMessage.textColor = .systemRed
                }
                if mountedURLs.count == 1 {
                    onMounted?(mountedURL)
                    if savedRecent { dismiss() }
                } else {
                    showMountedVolumes(mountedURLs)
                }
            } catch {
                guard !Task.isCancelled else { return }
                validationMessage.stringValue = error.localizedDescription
                validationMessage.textColor = .systemRed
                if let mountError = error as? NetworkVolumeError, case .notFound = mountError,
                   (address.url.scheme == "smb" || address.url.scheme == "afp"),
                   address.url.path.isEmpty || address.url.path == "/" {
                    validationMessage.stringValue = String(localized: "No shares were available. Enter a full share address and try again.")
                }
            }
        }
    }

    private var isChoosingVolume: Bool { mountedVolumeRow?.isHidden == false }

    private func showMountedVolumes(_ urls: [URL]) {
        mountedVolumePicker.removeAllItems()
        mountedVolumePicker.addItem(withTitle: String(localized: "Choose a mounted volume…"))
        mountedVolumePicker.item(at: 0)?.isEnabled = false
        let byName = Dictionary(grouping: urls, by: \.lastPathComponent)
        for url in urls {
            let name = url.lastPathComponent
            let title = byName[name]?.count == 1 ? name : url.path
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.representedObject = url
            mountedVolumePicker.menu?.addItem(item)
        }
        mountedVolumePicker.selectItem(at: 0)
        mountedVolumeRow?.isHidden = false
    }

    @objc private func selectMountedVolume(_ sender: Any?) {
        connectButton.isEnabled = mountedVolumePicker.selectedItem?.representedObject is URL
    }

    private func setMounting(_ mounting: Bool) {
        progressRow.isHidden = !mounting
        if mounting {
            progressIndicator.startAnimation(nil)
            NSAccessibility.post(element: validationMessage, notification: .announcementRequested, userInfo: [.announcement: String(localized: "Connecting to server.", comment: "Announcement when connecting to a network server."), .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        } else { progressIndicator.stopAnimation(nil) }
        let canEditAddress = !mounting && !isChoosingVolume
        addressField.isEnabled = canEditAddress
        recentServers.isEnabled = canEditAddress
        browseButton.isEnabled = canEditAddress
        nearbyServicePicker.isEnabled = canEditAddress
        if isChoosingVolume {
            connectButton.title = String(localized: "Open")
            selectMountedVolume(nil)
            window?.makeFirstResponder(mountedVolumePicker)
        } else {
            connectButton.isEnabled = canEditAddress && parsedAddress != nil
        }
        cancelButton.title = mounting ? String(localized: "Cancel Connection", comment: "Network connection cancel button title.") : String(localized: "Cancel", comment: "Network connection cancel button title.")
    }

    @objc private func cancelClicked(_ sender: Any?) { dismiss() }

    func present(asSheetFor parent: NSWindow, address: URL? = nil, startConnecting: Bool = false,
                 onDismiss: (() -> Void)? = nil) {
        guard let window else { return }
        presentationParent = parent
        self.onDismiss = onDismiss
        if let address {
            addressField.stringValue = address.absoluteString
            validateAddress()
        }
        parent.beginSheet(window) { [weak self] _ in
            self?.didDismiss()
        }
        window.makeFirstResponder(addressField)
        if startConnecting { connectClicked(nil) }
    }

    func dismiss() {
        guard !isDismissed, let window else { return }
        didDismiss()
        if let parent = window.sheetParent { parent.endSheet(window) }
        else { window.close() }
    }

    private func didDismiss() {
        guard !isDismissed else { return }
        isDismissed = true
        presentationParent = nil
        mountTask?.cancel()
        cancelNearbyResolution()
        nearbyBrowser.stop()
        let completion = onDismiss
        onDismiss = nil
        completion?()
    }

    private func cancelNearbyResolution() {
        nearbyResolutionGeneration += 1
        nearbyResolutionTask?.cancel()
        nearbyResolutionTask = nil
    }
}

@MainActor
protocol NearbyServiceBrowsing: AnyObject {
    func start(_ update: @escaping ([BonjourServiceRecord]) -> Void, onUnavailable: @escaping () -> Void)
    func stop()
    func resolve(_ record: BonjourServiceRecord) async throws -> ResolvedNearbyService
}

extension NearbyServiceBrowsing {
    func start(_ update: @escaping ([BonjourServiceRecord]) -> Void) {
        start(update, onUnavailable: {})
    }
}

struct ResolvedNearbyService: Sendable {
    let host: String
    let port: UInt16

    static func sameHost(_ first: String, _ second: String) -> Bool {
        func normalized(_ host: String) -> String {
            if host.hasPrefix("["), host.hasSuffix("]") { return host.dropFirst().dropLast().lowercased() }
            return host.hasSuffix(".") ? host.dropLast().lowercased() : host.lowercased()
        }
        return normalized(first) == normalized(second)
    }
}

@MainActor
final class BonjourNearbyServiceBrowser: NearbyServiceBrowsing {
    private var browsers: [NWBrowser] = []
    private var records: Set<BonjourServiceRecord> = []
    private var update: (([BonjourServiceRecord]) -> Void)?
    private var unavailable: Set<BonjourServerProtocol> = []
    private var generation = 0

    func start(_ update: @escaping ([BonjourServiceRecord]) -> Void, onUnavailable: @escaping () -> Void) {
        stop()
        self.update = update
        let generation = self.generation
        for type in BonjourServerProtocol.allCases {
            let browser = NWBrowser(for: .bonjour(type: type.rawValue, domain: nil), using: .tcp)
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                Task { @MainActor in
                    guard let self, self.generation == generation else { return }
                    self.replaceResults(results, type: type)
                }
            }
            browser.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self, self.generation == generation else { return }
                    switch state {
                    case .ready:
                        self.unavailable.remove(type)
                        self.update?(Array(self.records))
                    case .waiting, .failed:
                        self.unavailable.insert(type)
                        if self.unavailable.count == BonjourServerProtocol.allCases.count { onUnavailable() }
                    default: break
                    }
                }
            }
            browser.start(queue: .main)
            browsers.append(browser)
        }
    }

    func stop() {
        generation += 1
        browsers.forEach { $0.cancel() }
        browsers.removeAll()
        records.removeAll()
        unavailable.removeAll()
        update = nil
    }

    private func replaceResults(_ results: Set<NWBrowser.Result>, type: BonjourServerProtocol) {
        records = records.filter { $0.type != type }
        for result in results {
            guard case let .service(name, serviceType, domain, _) = result.endpoint,
                  serviceType == type.rawValue else { continue }
            records.insert(BonjourServiceRecord(name: name, domain: domain, type: type))
        }
        update?(Array(records))
    }

    func resolve(_ record: BonjourServiceRecord) async throws -> ResolvedNearbyService {
        guard records.contains(record) else { throw NearbyResolutionError.serviceUnavailable }
        return try await DNSServiceResolver.resolve(record)
    }
}

private enum DNSServiceResolver {
    static func resolve(_ record: BonjourServiceRecord) async throws -> ResolvedNearbyService {
        let operation = DNSServiceResolveOperation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                operation.start(record, continuation: continuation)
            }
        } onCancel: {
            operation.cancel()
        }
    }
}

private final class DNSServiceResolveOperation: @unchecked Sendable {
    private let queue = DispatchQueue(label: "io.wsagency.Wscommander.bonjour.resolve")
    private var serviceRef: DNSServiceRef?
    private var continuation: CheckedContinuation<ResolvedNearbyService, Error>?
    private var completed = false
    private var keepAlive: DNSServiceResolveOperation?

    func start(_ record: BonjourServiceRecord, continuation: CheckedContinuation<ResolvedNearbyService, Error>) {
        queue.async { [self] in
            guard !completed else {
                continuation.resume(throwing: CancellationError())
                return
            }
            self.continuation = continuation
            keepAlive = self
            var reference: DNSServiceRef?
            let context = Unmanaged.passUnretained(self).toOpaque()
            let status = record.name.withCString { name in
                record.type.rawValue.withCString { type in
                    record.domain.withCString { domain in
                        DNSServiceResolve(&reference, 0, 0, name, type, domain, bonjourResolveCallback, context)
                    }
                }
            }
            guard status == kDNSServiceErr_NoError, let reference else {
                if let reference { DNSServiceRefDeallocate(reference) }
                finish(.failure(NearbyResolutionError.serviceUnavailable))
                return
            }
            serviceRef = reference
            guard DNSServiceSetDispatchQueue(reference, queue) == kDNSServiceErr_NoError else {
                finish(.failure(NearbyResolutionError.serviceUnavailable))
                return
            }
            queue.asyncAfter(deadline: .now() + 5) { [weak self] in
                self?.finish(.failure(NearbyResolutionError.timedOut))
            }
        }
    }

    func cancel() {
        queue.async { [self] in
            guard !completed else { return }
            finish(.failure(CancellationError()))
        }
    }

    func receive(status: DNSServiceErrorType, host: String?, port: UInt16) {
        guard !completed, status == kDNSServiceErr_NoError, let host, !host.isEmpty else {
            finish(.failure(NearbyResolutionError.missingAddress))
            return
        }
        let normalizedHost = host.hasSuffix(".") ? String(host.dropLast()) : host
        finish(.success(ResolvedNearbyService(host: normalizedHost, port: UInt16(bigEndian: port))))
    }

    private func finish(_ result: Result<ResolvedNearbyService, Error>) {
        guard !completed else { return }
        completed = true
        if let serviceRef { DNSServiceRefDeallocate(serviceRef) }
        serviceRef = nil
        let continuation = self.continuation
        self.continuation = nil
        continuation?.resume(with: result)
        keepAlive = nil
    }
}

private func bonjourResolveCallback(
    _ serviceRef: DNSServiceRef?, _ flags: DNSServiceFlags, _ interfaceIndex: UInt32,
    _ errorCode: DNSServiceErrorType, _ fullName: UnsafePointer<CChar>?,
    _ hostTarget: UnsafePointer<CChar>?, _ port: UInt16,
    _ txtLen: UInt16, _ txtRecord: UnsafePointer<UInt8>?, _ context: UnsafeMutableRawPointer?
) {
    guard let context else { return }
    let operation = Unmanaged<DNSServiceResolveOperation>.fromOpaque(context).retain().takeRetainedValue()
    operation.receive(status: errorCode, host: hostTarget.map(String.init(cString:)), port: port)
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

    func selectionShouldChange(in tableView: NSTableView) -> Bool { mountTask == nil && !isChoosingVolume }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard nearbyServers.indices.contains(row) else { return nil }
        let server = nearbyServers[row]
        let services = BonjourServerProtocol.preferredServices(in: server.services).map(\.displayName).joined(separator: ", ")
        let name = server.isLocalComputer
            ? "\(server.name) \(String(localized: "(This Mac)", comment: "Suffix identifying this computer in the nearby server list."))"
            : server.name
        let nameLabel = NSTextField(labelWithString: name)
        nameLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let serviceLabel = NSTextField(labelWithString: services)
        serviceLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        serviceLabel.textColor = .secondaryLabelColor
        let cell = NSStackView(views: [nameLabel, serviceLabel])
        cell.orientation = .vertical
        cell.alignment = .leading
        cell.spacing = 1
        cell.setAccessibilityElement(true)
        cell.setAccessibilityRole(.group)
        cell.setAccessibilityLabel(String(localized: "\(server.name), \(services)", comment: "Accessibility label for a nearby server name and its advertised services."))
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isReloadingNearbyResults else { return }
        let row = nearbyTable.selectedRow
        guard nearbyServers.indices.contains(row) else {
            nearbyServicePicker.isHidden = true
            return
        }
        let services = BonjourServerProtocol.preferredServices(in: nearbyServers[row].services)
        nearbyServicePicker.removeAllItems()
        for service in services {
            nearbyServicePicker.addItem(withTitle: service.displayName)
            nearbyServicePicker.lastItem?.representedObject = service
        }
        nearbyServicePicker.isHidden = services.count <= 1
        guard let preferred = services.first else { return }
        nearbyServicePicker.selectItem(withTitle: preferred.displayName)
        selectNearbyService(nearbyServicePicker)
    }

    @objc func selectNearbyService(_ sender: Any?) {
        guard mountTask == nil, !isChoosingVolume, nearbyServers.indices.contains(nearbyTable.selectedRow),
              let type = nearbyServicePicker.selectedItem?.representedObject as? BonjourServerProtocol else { return }
        let server = nearbyServers[nearbyTable.selectedRow]
        let record = BonjourServiceRecord(name: server.name, domain: server.domain, type: type)
        cancelNearbyResolution()
        let generation = nearbyResolutionGeneration
        validationMessage.stringValue = String(localized: "Resolving nearby server…", comment: "Status while resolving a Bonjour service address.")
        validationMessage.textColor = .secondaryLabelColor
        nearbyResolutionTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if generation == nearbyResolutionGeneration { nearbyResolutionTask = nil }
            }
            do {
                let resolved = try await nearbyBrowser.resolve(record)
                guard generation == nearbyResolutionGeneration, !Task.isCancelled else { return }
                guard let url = BonjourAddressFormatter.url(for: type, host: resolved.host, port: resolved.port) else {
                    throw NearbyResolutionError.missingAddress
                }
                addressField.stringValue = url.absoluteString
                validateAddress()
                if type.usesRemoteConnectionWindow {
                    validationMessage.stringValue = String(localized: "Press Connect to open the remote connection window.", comment: "Instructions after selecting a nearby SFTP or FTP service.")
                    validationMessage.textColor = .secondaryLabelColor
                }
            } catch {
                guard generation == nearbyResolutionGeneration, !Task.isCancelled else { return }
                validationMessage.stringValue = error.localizedDescription
                validationMessage.textColor = .systemRed
                connectButton.isEnabled = mountTask == nil && parsedAddress != nil
            }
        }
    }

    @objc func browseNearby(_ sender: Any?) {
        guard mountTask == nil, !isChoosingVolume else { return }
        cancelNearbyResolution()
        validationMessage.stringValue = String(localized: "Searching the local network…", comment: "Status while searching for nearby Bonjour servers.")
        validationMessage.textColor = .secondaryLabelColor
        let computerName = SCDynamicStoreCopyComputerName(nil, nil) as String?
        nearbyBrowser.start { [weak self] records in
            guard let self else { return }
            let selectedID = nearbyServers.indices.contains(nearbyTable.selectedRow)
                ? nearbyServers[nearbyTable.selectedRow].id
                : nil
            var state = NearbyServersState()
            state.apply(records)
            nearbyServers = state.servers(computerName: computerName)
            isReloadingNearbyResults = true
            nearbyTable.reloadData()
            if let selectedID {
                if let row = nearbyServers.firstIndex(where: { $0.id == selectedID }) {
                    nearbyTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                } else {
                    nearbyTable.deselectAll(nil)
                    nearbyServicePicker.removeAllItems()
                    nearbyServicePicker.isHidden = true
                }
            }
            isReloadingNearbyResults = false
            let hasSelection = nearbyServers.indices.contains(nearbyTable.selectedRow)
            let hasAddress = !addressField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if !hasSelection && !hasAddress {
                validationMessage.stringValue = nearbyServers.isEmpty
                    ? String(localized: "No nearby servers found. Check that your server is advertising Bonjour services.", comment: "Status when Bonjour discovery returns no servers.")
                    : String(localized: "Select a nearby server to connect.", comment: "Status when nearby Bonjour servers are available.")
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        didDismiss()
    }
}

