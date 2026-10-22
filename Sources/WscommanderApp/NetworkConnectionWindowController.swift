import AppKit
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
    private let progressRow = NSStackView()
    private var mountTask: Task<Void, Never>?
    private(set) var parsedAddress: NetworkServerAddress?
    var onMounted: ((URL) -> Void)?

    init(recentStore: RecentServersStore, mountOperation: @escaping MountOperation) {
        self.recentStore = recentStore
        self.mountOperation = mountOperation
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 245),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = String(localized: "Connect to Server", comment: "Network server connection window title.")
        super.init(window: window)
        buildContent()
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
        recentServers.nextKeyView = addressField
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
        guard let window else { return }
        if let parent = window.sheetParent { parent.endSheet(window) }
        else { window.close() }
    }
}
