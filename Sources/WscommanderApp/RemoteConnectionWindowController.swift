import AppKit
import WscommanderCore

private struct RemoteAccount: Equatable {
    let kind: RemoteProtocol
    let host: String
    let port: UInt16
    let username: String
    var http: RemoteHTTPOptions?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.kind == rhs.kind && lhs.http == rhs.http && lhs.port == rhs.port && lhs.username.utf8.elementsEqual(rhs.username.utf8) &&
            (lhs.kind.usesHTTPS ? lhs.host == rhs.host : ResolvedNearbyService.sameHost(lhs.host, rhs.host))
    }
}

extension RemoteConnectionProfile {
    fileprivate var account: RemoteAccount {
        RemoteAccount(kind: protocolKind, host: host, port: port, username: username, http: http)
    }

    func matchesAccount(_ other: Self) -> Bool { account == other.account }
}

@MainActor
final class RemoteConnectionWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    var onConnect: ((RemoteConnectionProfile, String?, Bool) -> Void)?
    var onDisconnect: (() -> Void)?
    var onClose: (() -> Void)?
    private let credentialStore: any RemoteCredentialStore
    private let savedProfiles: [RemoteConnectionProfile]
    private let remoteSettings: RemoteSettings
    private let saved = NSPopUpButton()
    private let protocolPicker = NSPopUpButton()
    private var tlsRow: NSStackView?
    private var sftpAuthenticationRow: NSStackView?
    private let kinds: [RemoteProtocol] = [.ftp, .sftp, .s3, .webdav]
    private let bucket = NSTextField()
    private let region = NSTextField()
    private let pin = NSTextField()
    private let addressing = NSPopUpButton()
    private let webAuthentication = NSPopUpButton()
    private var hostRow: NSStackView?
    private var portRow: NSStackView?
    private var usernameRow: NSStackView?
    private var s3Rows: [NSStackView] = []
    private var webAuthenticationRow: NSStackView?
    private var pinRow: NSStackView?
    private let host = NSTextField()
    private let port = NSTextField()
    private let username = NSTextField()
    private let path = NSTextField()
    private let passive = NSButton(checkboxWithTitle: String(localized: "Passive FTP", comment: "Use passive transfer mode for FTP."), target: nil, action: nil)
    private let tls = NSPopUpButton()
    private let insecureFTPConfirmation = NSButton(
        checkboxWithTitle: String(localized: "I understand: unencrypted FTP exposes my password and file contents.", comment: "Explicit acknowledgement of the security risk of unencrypted FTP."),
        target: nil,
        action: nil
    )
    private let sftpAuthentication = NSPopUpButton()
    private let password = NSSecureTextField()
    private let passwordRow = NSStackView()
    private let rememberPassword = NSButton(checkboxWithTitle: String(localized: "Remember password in Keychain", comment: "Save the remote account password in Keychain."), target: nil, action: nil)
    private var plaintextFTPConfirmed = false
    private var credentialLoad: Task<Void, Never>?
    private var passwordIsFromStore = false
    private var displayedProtocol: RemoteProtocol = .ftp
    private var previousAccount: RemoteAccount?
    private let sftpNote = NSTextField(wrappingLabelWithString: String(localized: "SFTP host keys are verified against ~/.ssh/known_hosts.", comment: "Security note describing SFTP host key verification."))
    private let validation = NSTextField(labelWithString: "")
    private let saveButton = NSButton(title: String(localized: "Save Profile", comment: "Save or update the remote server profile."), target: nil, action: nil)

    init(profiles: [RemoteConnectionProfile], credentialStore: any RemoteCredentialStore = KeychainRemoteCredentialStore(),
         selectedProfileID: String? = nil, address: URL? = nil, remoteSettings: RemoteSettings = .init()) {
        self.savedProfiles = profiles
        self.credentialStore = credentialStore
        self.remoteSettings = remoteSettings
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 520), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = String(localized: "Connect to Remote Server", comment: "Remote server connection window title.")
        super.init(window: window)
        window.delegate = self
        buildContent()
        if let address {
            prefill(address)
        } else if let selected = selectedProfileID ?? savedProfiles.first?.id,
                  let index = savedProfiles.firstIndex(where: { $0.id == selected }) {
            saved.selectItem(at: index + 1)
            selectSavedProfile(nil)
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func prefill(_ address: URL) {
        guard let components = URLComponents(url: address, resolvingAgainstBaseURL: false),
              let scheme = components.scheme, let kind = RemoteProtocol(rawValue: scheme), !kind.usesHTTPS,
              let server = address.host,
              let portNumber = UInt16(exactly: components.port ?? (kind == .ftp ? 21 : 22)) else { return }
        let suppliedUser = components.user
        let matches = savedProfiles.indices.filter { index in
            let profile = savedProfiles[index]
            return profile.protocolKind == kind && profile.port == portNumber &&
                ResolvedNearbyService.sameHost(profile.host, server) &&
                (suppliedUser.map { $0.utf8.elementsEqual(profile.username.utf8) } ?? true)
        }
        if matches.count == 1, let index = matches.first {
            saved.selectItem(at: index + 1)
            selectSavedProfile(nil)
        } else {
            protocolPicker.selectItem(at: kind == .ftp ? 0 : 1)
            protocolChanged(nil)
        }
        host.stringValue = server
        port.stringValue = String(portNumber)
        if let suppliedUser { username.stringValue = suppliedUser }
        if !components.path.isEmpty { path.stringValue = components.path }
        previousAccount = currentAccount
    }

    private func buildContent() {
        guard let window, let content = window.contentView else { return }
        saved.addItem(withTitle: String(localized: "New Connection", comment: "Start creating a new remote connection profile."))
        for profile in savedProfiles {
            let title = profile.protocolKind.usesHTTPS
                ? "\(profile.protocolKind.title) · \(profile.remoteLabel) · \(profile.endpoint)"
                : "\(profile.protocolKind.title) · \(profile.username)@\(profile.host):\(profile.port)"
            saved.menu?.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: ""))
        }
        saved.target = self; saved.action = #selector(selectSavedProfile(_:))
        protocolPicker.addItems(withTitles: ["FTP", "SFTP", "S3 / R2", "WebDAV"])
        bucket.setAccessibilityIdentifier("remote-bucket")
        region.setAccessibilityIdentifier("remote-region")
        pin.setAccessibilityIdentifier("remote-pin")
        addressing.setAccessibilityIdentifier("remote-addressing")
        webAuthentication.setAccessibilityIdentifier("remote-web-authentication")
        region.stringValue = "us-east-1"
        region.placeholderString = String(localized: "us-east-1 (AWS) or auto (R2)")
        addressing.addItems(withTitles: [String(localized: "Path style"), String(localized: "Virtual host")])
        webAuthentication.addItems(withTitles: ["Basic", "Bearer"])
        for control in [bucket, region, pin] { control.delegate = self }
        for picker in [addressing, webAuthentication] {
            picker.target = self
            picker.action = #selector(httpOptionsChanged(_:))
        }
        protocolPicker.selectItem(at: 0)
        saved.setAccessibilityIdentifier("remote-profile-picker")
        saved.setAccessibilityLabel(String(localized: "Saved profile", comment: "Accessibility label for selecting a saved remote profile."))
        protocolPicker.setAccessibilityIdentifier("remote-protocol-picker")
        protocolPicker.setAccessibilityLabel(String(localized: "Protocol", comment: "Accessibility label for selecting FTP or SFTP."))
        host.setAccessibilityIdentifier("remote-host")
        host.setAccessibilityLabel(String(localized: "Host", comment: "Accessibility label for the remote server host name."))
        port.setAccessibilityIdentifier("remote-port")
        port.setAccessibilityLabel(String(localized: "Port", comment: "Accessibility label for the remote server port."))
        username.setAccessibilityIdentifier("remote-username")
        username.setAccessibilityLabel(String(localized: "Username", comment: "Accessibility label for the remote account username."))
        path.setAccessibilityIdentifier("remote-initial-path")
        path.setAccessibilityLabel(String(localized: "Initial path", comment: "Accessibility label for the initial directory on the remote server."))
        password.setAccessibilityIdentifier("remote-password")
        password.setAccessibilityLabel(String(localized: "Password", comment: "Accessibility label for the remote server password."))
        host.delegate = self
        port.delegate = self
        username.delegate = self
        password.delegate = self
        protocolPicker.target = self; protocolPicker.action = #selector(protocolChanged(_:))
        tls.target = self; tls.action = #selector(tlsChanged(_:))
        sftpAuthentication.addItems(withTitles: [String(localized: "Key / Agent", comment: "SFTP authentication method using a key or SSH agent."), String(localized: "Password", comment: "SFTP authentication method using a password.")])
        sftpAuthentication.target = self; sftpAuthentication.action = #selector(authenticationChanged(_:))
        port.stringValue = "21"
        path.stringValue = "/"
        tls.addItems(withTitles: [String(localized: "No TLS (insecure)", comment: "FTP connection security mode without TLS."), String(localized: "Explicit TLS", comment: "FTP security mode using explicit TLS."), String(localized: "Implicit TLS", comment: "FTP security mode using implicit TLS.")])
        tls.setAccessibilityIdentifier("remote-tls-mode")
        tls.selectItem(at: remoteSettings.tlsDefault == .tls ? 1 : 0)
        sftpAuthentication.setAccessibilityIdentifier("remote-sftp-authentication")
        sftpAuthentication.selectItem(at: 0)
        rememberPassword.setAccessibilityIdentifier("remote-remember-password")
        rememberPassword.state = .off
        insecureFTPConfirmation.setAccessibilityIdentifier("remote-plaintext-ftp-confirmation")
        insecureFTPConfirmation.target = self
        insecureFTPConfirmation.action = #selector(plaintextFTPConfirmationChanged(_:))
        insecureFTPConfirmation.isHidden = true
        passwordRow.orientation = .horizontal
        passwordRow.alignment = .centerY
        let passwordLabel = NSTextField(labelWithString: String(localized: "Password", comment: "Password field label."))
        passwordRow.addArrangedSubview(passwordLabel)
        passwordRow.addArrangedSubview(password)
        passwordRow.spacing = 12
        passwordLabel.widthAnchor.constraint(equalToConstant: 170).isActive = true
        password.widthAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
        sftpNote.isHidden = true
        validation.textColor = .systemRed
        validation.setAccessibilityIdentifier("remote-validation")
        validation.setAccessibilityLabel(String(localized: "Connection validation", comment: "Accessibility label for remote connection validation feedback."))
        let form = NSStackView()
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 8
        form.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 12, right: 18)
        addRow(String(localized: "Saved profile", comment: "Label for selecting a saved remote profile."), saved, to: form)
        addRow(String(localized: "Protocol", comment: "Label for selecting FTP or SFTP."), protocolPicker, to: form)
        hostRow = addRow(String(localized: "Host", comment: "Label for the remote server host name."), host, to: form)
        portRow = addRow(String(localized: "Port", comment: "Label for the remote server port."), port, to: form)
        s3Rows = [addRow(String(localized: "Bucket"), bucket, to: form),
                  addRow(String(localized: "Signing region"), region, to: form),
                  addRow(String(localized: "Bucket addressing"), addressing, to: form)]
        webAuthenticationRow = addRow(String(localized: "Authentication"), webAuthentication, to: form)
        pinRow = addRow(String(localized: "Certificate SHA-256"), pin, to: form)
        pin.placeholderString = String(localized: "Optional, in addition to system trust")
        usernameRow = addRow(String(localized: "Username", comment: "Label for the remote account username."), username, to: form)
        addRow(String(localized: "Initial path", comment: "Label for the initial directory on the remote server."), path, to: form)
        tlsRow = addRow(String(localized: "FTP TLS", comment: "Label for the FTP TLS security mode."), tls, to: form)
        sftpAuthenticationRow = addRow(String(localized: "SFTP authentication", comment: "Label for the SFTP authentication method."), sftpAuthentication, to: form)
        form.addArrangedSubview(insecureFTPConfirmation)
        form.addArrangedSubview(passive)
        form.addArrangedSubview(passwordRow)
        form.addArrangedSubview(rememberPassword)
        form.addArrangedSubview(sftpNote)
        form.addArrangedSubview(validation)
        let buttons = NSStackView()
        buttons.orientation = .horizontal
        buttons.distribution = .fillEqually
        buttons.spacing = 8
        let disconnect = NSButton(title: String(localized: "Disconnect", comment: "Disconnect from the selected remote server."), target: self, action: #selector(disconnectClicked(_:)))
        let connect = NSButton(title: String(localized: "Connect", comment: "Connect to the selected remote server."), target: self, action: #selector(connectClicked(_:)))
        saveButton.target = self; saveButton.action = #selector(saveClicked(_:))
        disconnect.setAccessibilityIdentifier("remote-disconnect")
        connect.setAccessibilityIdentifier("remote-connect")
        saveButton.setAccessibilityIdentifier("remote-save-profile")
        buttons.addArrangedSubview(disconnect); buttons.addArrangedSubview(saveButton); buttons.addArrangedSubview(connect)
        form.addArrangedSubview(buttons)
        form.translatesAutoresizingMaskIntoConstraints = false
        window.initialFirstResponder = host
        window.defaultButtonCell = connect.cell as? NSButtonCell
        saved.nextKeyView = protocolPicker
        protocolPicker.nextKeyView = host
        host.nextKeyView = port
        port.nextKeyView = bucket
        bucket.nextKeyView = region
        region.nextKeyView = addressing
        addressing.nextKeyView = webAuthentication
        webAuthentication.nextKeyView = pin
        pin.nextKeyView = username
        username.nextKeyView = path
        path.nextKeyView = passive
        passive.nextKeyView = tls
        tls.nextKeyView = insecureFTPConfirmation
        insecureFTPConfirmation.nextKeyView = sftpAuthentication
        sftpAuthentication.nextKeyView = password
        password.nextKeyView = rememberPassword
        rememberPassword.nextKeyView = disconnect
        disconnect.nextKeyView = saveButton
        saveButton.nextKeyView = connect
        connect.nextKeyView = saved
        content.addSubview(form)
        NSLayoutConstraint.activate([
            form.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            form.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            form.topAnchor.constraint(equalTo: content.topAnchor),
            form.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor)
        ])
        protocolChanged(nil)
    }

    @discardableResult
    private func addRow(_ title: String, _ control: NSView, to stack: NSStackView) -> NSStackView {
        control.setAccessibilityLabel(title)
        let row = NSStackView(views: [NSTextField(labelWithString: title), control])
        row.orientation = .horizontal; row.alignment = .centerY; row.spacing = 12
        row.subviews.first?.widthAnchor.constraint(equalToConstant: 170).isActive = true
        control.widthAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
        stack.addArrangedSubview(row)
        return row
    }

    @objc private func protocolChanged(_ sender: Any?) {
        let kind = protocolKind
        let isFTP = kind == .ftp
        if kind != displayedProtocol {
            let previousDefaultPort = String(displayedProtocol.defaultPort)
            if sender != nil, displayedProtocol.usesHTTPS || kind.usesHTTPS {
                password.stringValue = ""
                username.stringValue = ""
                if displayedProtocol.usesHTTPS != kind.usesHTTPS { host.stringValue = "" }
                rememberPassword.state = .off
            }
            if port.stringValue == previousDefaultPort { port.stringValue = String(kind.defaultPort) }
            displayedProtocol = kind
            if sender != nil { accountChanged() }
        }
        tls.isHidden = !isFTP
        passive.isHidden = !isFTP
        tlsRow?.isHidden = !isFTP
        sftpAuthenticationRow?.isHidden = kind != .sftp
        sftpAuthentication.isHidden = kind != .sftp
        sftpNote.isHidden = kind != .sftp
        portRow?.isHidden = kind.usesHTTPS
        s3Rows.forEach { $0.isHidden = kind != .s3 }
        webAuthenticationRow?.isHidden = kind != .webdav
        pinRow?.isHidden = !kind.usesHTTPS
        host.placeholderString = kind == .s3 ? "https://s3.us-east-1.amazonaws.com" :
            (kind == .webdav ? "https://example.com/remote.php/dav/files/user/" : nil)
        updateHTTPLabels()
        updatePasswordVisibility()
        updatePlaintextConfirmationVisibility()
    }

    private var bearer: Bool { protocolKind == .webdav && webAuthentication.indexOfSelectedItem == 1 }

    @objc private func httpOptionsChanged(_ sender: Any?) {
        password.stringValue = ""
        accountChanged()
        updateHTTPLabels()
    }

    private func updateHTTPLabels() {
        func label(_ row: NSStackView?, _ field: NSTextField, _ title: String) {
            (row?.arrangedSubviews.first as? NSTextField)?.stringValue = title
            field.setAccessibilityLabel(title)
        }
        let s3 = protocolKind == .s3
        usernameRow?.isHidden = bearer
        label(hostRow, host, protocolKind.usesHTTPS ? String(localized: "HTTPS endpoint") : String(localized: "Host"))
        label(usernameRow, username, s3 ? String(localized: "Access key ID") : String(localized: "Username"))
        label(passwordRow, password, s3 ? String(localized: "Secret access key") :
                (bearer ? String(localized: "Bearer token") : String(localized: "Password")))
        rememberPassword.title = protocolKind.usesHTTPS ? String(localized: "Remember secret in Keychain") :
            String(localized: "Remember password in Keychain")
    }

    @objc private func authenticationChanged(_ sender: Any?) {
        updatePasswordVisibility()
    }

    private func updatePasswordVisibility() {
        let needsSecret = protocolKind != .sftp
        let passwordSelected = sftpAuthentication.indexOfSelectedItem == 1
        passwordRow.isHidden = !needsSecret && !passwordSelected
        rememberPassword.isHidden = !needsSecret && !passwordSelected
        password.isEnabled = needsSecret || passwordSelected
    }

    @objc private func tlsChanged(_ sender: Any?) {
        updatePlaintextConfirmationVisibility()
    }

    @objc private func plaintextFTPConfirmationChanged(_ sender: Any?) {
        plaintextFTPConfirmed = insecureFTPConfirmation.state == .on
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        if field === password {
            credentialLoad?.cancel()
            passwordIsFromStore = false
        } else if field === host || field === port || field === username || field === pin || field === region || field === bucket {
            accountChanged()
        }
    }

    private func accountChanged() {
        let account = currentAccount
        guard account != previousAccount else { return }
        previousAccount = account
        credentialLoad?.cancel()
        if passwordIsFromStore { password.stringValue = "" }
        passwordIsFromStore = false
        insecureFTPConfirmation.state = .off
        plaintextFTPConfirmed = false
    }

    func windowWillClose(_ notification: Notification) {
        credentialLoad?.cancel()
        password.stringValue = ""
        passwordIsFromStore = false
        if let window, let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .cancel) }
        onClose?()
    }

    private func updatePlaintextConfirmationVisibility() {
        insecureFTPConfirmation.isHidden = protocolPicker.indexOfSelectedItem != 0
            || tls.indexOfSelectedItem != 0
    }

    @objc private func selectSavedProfile(_ sender: Any?) {
        credentialLoad?.cancel()
        passwordIsFromStore = false
        password.stringValue = ""
        guard saved.indexOfSelectedItem > 0 else { return }
        let profile = savedProfiles[saved.indexOfSelectedItem - 1]
        protocolPicker.selectItem(at: kinds.firstIndex(of: profile.protocolKind) ?? 0)
        host.stringValue = profile.protocolKind.usesHTTPS ? profile.endpoint : profile.host
        bucket.stringValue = profile.http?.bucket ?? ""
        region.stringValue = profile.protocolKind == .s3 ? profile.http?.region ?? "" : "us-east-1"
        pin.stringValue = profile.http?.certificateSHA256 ?? ""
        addressing.selectItem(at: profile.http?.virtualHost == true ? 1 : 0)
        webAuthentication.selectItem(at: profile.http?.authentication == .bearer ? 1 : 0)
        username.stringValue = profile.username; path.stringValue = profile.initialPath
        passive.state = profile.passive ? .on : .off
        tls.selectItem(at: profile.tlsMode == .none ? 0 : (profile.tlsMode == .explicit ? 1 : 2))
        sftpAuthentication.selectItem(at: profile.sftpAuthentication == .password ? 1 : 0)
        insecureFTPConfirmation.state = profile.allowsInsecureFTP ? .on : .off
        plaintextFTPConfirmed = profile.allowsInsecureFTP
        rememberPassword.state = .off
        protocolChanged(nil)
        port.stringValue = String(profile.port)
        previousAccount = currentAccount
        credentialLoad = Task { [weak self, credentialStore] in
            let stored = try? await credentialStore.password(for: profile.credentialID)
            guard let self, !Task.isCancelled, currentAccount == profile.account else { return }
            password.stringValue = stored ?? ""
            passwordIsFromStore = stored != nil
        }
    }

    @objc private func connectClicked(_ sender: Any?) {
        accountChanged()
        guard let profile = makeProfile() else { return }
        guard profile.protocolKind != .ftp || profile.tlsMode != .none || profile.allowsInsecureFTP else {
            validation.stringValue = String(localized: "Plain FTP sends your password and file contents without encryption. Confirm the warning before connecting.", comment: "Security warning shown when connecting with unencrypted FTP.")
            return
        }
        onConnect?(profile, password.stringValue.isEmpty ? nil : password.stringValue,
                   rememberPassword.state == .on)
    }

    @objc private func saveClicked(_ sender: Any?) {
        connectClicked(sender)
    }

    @objc private func disconnectClicked(_ sender: Any?) {
        validation.stringValue = ""
        onDisconnect?()
    }

    func showValidation(_ message: String) {
        validation.stringValue = message
    }
    func confirmHostKey(_ key: SSHScannedHostKey) async -> Bool {
        guard let window else { return false }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Trust and connect to this SSH host?", comment: "SSH host key trust confirmation title.")
        alert.informativeText = String(localized: "Host: \(key.host):\(key.port)\nSHA256 fingerprint: \(key.fingerprint)\n\nOnly trust this key if you have verified the fingerprint with the server administrator.", comment: "SSH host key warning with host, fingerprint, and trust instructions.")
        alert.addButton(withTitle: String(localized: "Trust and Connect", comment: "Trust the SSH host key and connect."))
        alert.addButton(withTitle: String(localized: "Cancel", comment: "Cancel SSH host key trust."))
        return await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { response in
                continuation.resume(returning: response == .alertFirstButtonReturn)
            }
        }
    }

    private var protocolKind: RemoteProtocol { kinds[protocolPicker.indexOfSelectedItem] }

    private func httpProfile(id: String = UUID().uuidString, initialPath: String = "/") -> RemoteConnectionProfile? {
        let s3 = protocolKind == .s3
        let options = RemoteHTTPOptions(bucket: s3 ? bucket.stringValue : "", region: s3 ? region.stringValue : "",
                                        virtualHost: s3 && addressing.indexOfSelectedItem == 1,
                                        authentication: bearer ? .bearer : .basic, certificateSHA256: pin.stringValue)
        return try? .https(id: id, kind: protocolKind, endpoint: host.stringValue,
                           username: bearer ? "" : username.stringValue, options: options, initialPath: initialPath)
    }

    private var currentAccount: RemoteAccount? {
        if protocolKind.usesHTTPS { return httpProfile()?.account }
        let server = host.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = username.stringValue
        guard !server.isEmpty, !server.hasPrefix("-"), !server.contains(where: \.isWhitespace),
              !user.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              user.rangeOfCharacter(from: .controlCharacters) == nil,
              let portNumber = UInt16(port.stringValue), portNumber > 0 else { return nil }
        return RemoteAccount(kind: protocolKind, host: server, port: portNumber, username: user)
    }

    func matchingProfile(in profiles: [RemoteConnectionProfile]) -> RemoteConnectionProfile? {
        guard let account = currentAccount else { return nil }
        let matches = profiles.filter { $0.account == account }
        if saved.indexOfSelectedItem > 0 {
            let selected = savedProfiles[saved.indexOfSelectedItem - 1]
            if let chosen = matches.first(where: { $0.id == selected.id }) { return chosen }
        }
        return matches.count == 1 ? matches.first : nil
    }

    private func makeProfile() -> RemoteConnectionProfile? {
        validation.stringValue = ""
        if protocolKind.usesHTTPS {
            let id = matchingProfile(in: savedProfiles)?.id ?? UUID().uuidString
            guard let profile = httpProfile(id: id, initialPath: path.stringValue) else {
                validation.stringValue = String(localized: "Check the HTTPS endpoint, account, path and TLS settings.")
                return nil
            }
            guard !password.stringValue.isEmpty else {
                validation.stringValue = String(localized: "Enter the password, secret key or token.")
                return nil
            }
            return profile
        }
        guard let account = currentAccount else {
            validation.stringValue = String(localized: "Enter a host, username, and valid port.", comment: "Validation error for missing or invalid remote connection details."); return nil
        }
        let kind = account.kind
        let sftpMethod: SFTPAuthenticationMethod = sftpAuthentication.indexOfSelectedItem == 1 ? .password : .keyOrAgent
        if kind == .sftp, sftpMethod == .password, password.stringValue.isEmpty {
            validation.stringValue = String(localized: "Enter a password for SFTP password authentication.", comment: "Validation error when password-based SFTP has no password."); return nil
        }
        let mode: RemoteTLSMode = switch tls.indexOfSelectedItem { case 1: .explicit; case 2: .implicit; default: .none }
        let existing = matchingProfile(in: savedProfiles)
        let confirmedForCurrentConnection = insecureFTPConfirmation.state == .on && plaintextFTPConfirmed
        return RemoteConnectionProfile(id: existing?.id ?? UUID().uuidString, host: account.host, port: account.port,
                                       username: account.username, protocolKind: kind, sftpAuthentication: sftpMethod,
                                       initialPath: path.stringValue, passive: passive.state == .on,
                                       tlsMode: kind == .ftp ? mode : .none,
                                       allowsInsecureFTP: kind == .ftp && mode == .none && confirmedForCurrentConnection)
    }
}
