import AppKit
import WscommanderCore

@MainActor
func runNetworkVolumesSmoke(home: URL) throws {
    let root = home.appendingPathComponent("NetworkVolumes", isDirectory: true)
    let team = root.appendingPathComponent("Team", isDirectory: true)
    let archiveFolder = root.appendingPathComponent("archive-source", isDirectory: true)
    for folder in [team, archiveFolder] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    try Data("fixture".utf8).write(to: archiveFolder.appendingPathComponent("entry.txt"))
    let archiveURL = root.appendingPathComponent("fixture.zip")
    _ = try ZipArchiveWriter.create(from: [archiveFolder], at: archiveURL, method: .store)
    let profileStore = RemoteProfileStore(fileURL: home.appendingPathComponent("Library/Application Support/Wscommander/remote-profiles.json"))
    let sftp = RemoteConnectionProfile(id: "volumes-sftp", host: "NAS.example.", port: 2222, username: "ssh-user",
                                       protocolKind: .sftp, initialPath: "/home/ssh-user")
    let ftp = RemoteConnectionProfile(id: "volumes-ftp", host: "nas.example", username: "ftp-user", protocolKind: .ftp)
    try profileStore.save([ftp, sftp])

    let teamVolume = NetworkVolumeInfo(name: "Team", url: team, serverURL: URL(string: "smb://nas.example/Team"), protocolName: "SMB")
    let otherVolumes = [
        NetworkVolumeInfo(name: "Photos", url: root.appendingPathComponent("Photos", isDirectory: true),
                          serverURL: URL(string: "afp://Media._afpovertcp._tcp.local/Photos"), protocolName: "AFP"),
        NetworkVolumeInfo(name: "Builds", url: root.appendingPathComponent("Builds", isDirectory: true),
                          serverURL: nil, protocolName: "NFS"),
        NetworkVolumeInfo(name: "Documents", url: root.appendingPathComponent("Documents", isDirectory: true),
                          serverURL: URL(string: "https://nas.example/dav"), protocolName: "WebDAV"),
        NetworkVolumeInfo(name: "Different SMB Port", url: root.appendingPathComponent("Other", isDirectory: true),
                          serverURL: URL(string: "smb://nas.example:1445/Other"), protocolName: "SMB")
    ]
    let mounts = NetworkMountTableFixture()
    var browsers: [NetworkVolumesBonjourFixture] = []
    var mountRequests: [NetworkServerAddress] = []
    var unmountAttempts = 0
    let app = AppDelegate()
    app.remoteCredentials = SmokeInjectedCredentialStore(password: nil)
    app.remoteFileSystemFactory = { _ in SmokeRemoteFileSystem() }
    app.networkNearbyBrowserFactory = {
        let browser = NetworkVolumesBonjourFixture()
        browsers.append(browser)
        return browser
    }
    app.networkMountedVolumes = { mounts.snapshot() }
    app.networkVolumeMountOperation = { address, interactive in
        try expect(interactive, "Connecting did not hand authentication to macOS.")
        mountRequests.append(address)
        if address.url.path == "/" { throw NetworkVolumeError.notFound(code: ENOENT) }
        try expect(address.url.absoluteString == "smb://user@nas.example/Team" && address.passwordWasIgnored,
                   "The mount call did not receive the sanitized manual share address.")
        mounts.replace(with: [teamVolume] + otherVolumes)
        return [team, otherVolumes[0].url]
    }
    app.networkVolumeUnmountOperation = { url in
        try expect(url == team, "Disconnect targeted a different mounted share.")
        unmountAttempts += 1
        if unmountAttempts == 1 { throw NetworkVolumeError.unmountFailed(smokeError("The test volume is busy.")) }
        mounts.replace(with: otherVolumes)
    }
    app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: NSApp))
    defer {
        app.networkVolumesWindowController?.close()
        app.window.close()
        app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification, object: NSApp))
    }
    let left = app.leftPane!
    let right = app.rightPane!
    let archive = PaneLocation.archive(archiveURL: archiveURL, innerPath: "")
    right.goToLocation(archive)
    try waitForSmokeCondition("The archive pane did not load.") { right.navigation.location == archive }
    let browser = try openVolumes(from: right, side: "right", in: app)
    guard let discovery = browsers.first else { throw smokeError("The volume window did not use the injected browser.") }
    let connected: NSTableView = try control("network-volumes-connected", in: browser)
    let nearby: NSTableView = try control("network-volumes-nearby", in: browser)
    let connectedStatus: NSTextField = try control("network-volumes-connected-status", in: browser)
    let nearbyStatus: NSTextField = try control("network-volumes-nearby-status", in: browser)
    let actionStatus: NSTextField = try control("network-volumes-status", in: browser)
    try waitForSmokeCondition("The browser did not report its empty connected list.") {
        connectedStatus.stringValue == String(localized: "No connected network volumes or remote sessions.")
    }
    try expect(connected.numberOfRows == 0 && nearby.numberOfRows == 0 && discovery.starts == 0,
               "Mounts, saved profiles, or Bonjour results appeared before a connection or Browse Nearby.")
    for command in ["pane.leftVolumeMenu", "pane.rightVolumeMenu", "net.connectServer", "net.disconnect", "remote.connect"] {
        try expect(AutomationCommandPolicy.policy(for: CommandID(command)) == .denied,
                   "Automation could invoke the network action \(command).")
    }

    discovery.isUnavailable = true
    try click("network-volumes-browse", in: browser)
    try expect(nearbyStatus.stringValue == String(localized: "Nearby search is unavailable. Check Local Network access or enter a server address."),
               "A discovery failure did not offer a manual connection path.")
    discovery.isUnavailable = false
    try click("network-volumes-browse", in: browser)
    try expect(discovery.starts == 2 && nearby.numberOfRows == 6 && mountRequests.isEmpty,
               "Browsing did not list injected advertisements without starting a connection.")
    try select("Offline", column: "server", in: nearby)
    try click("network-volumes-connect", in: browser)
    try waitForSmokeCondition("The failing resolution did not report an error.") {
        actionStatus.stringValue == NearbyResolutionError.timedOut.localizedDescription
    }
    try expect(app.networkConnectionWindowController == nil && mountRequests.isEmpty,
               "A failing Bonjour lookup attempted a network mount.")

    try select("SMB", column: "protocol", server: "Storage", in: nearby)
    try click("network-volumes-connect", in: browser)
    try waitForSmokeCondition("The server-only SMB action did not open the NetFS fallback sheet.") {
        app.networkConnectionWindowController?.validationMessage.stringValue ==
            String(localized: "No shares were available. Enter a full share address and try again.")
    }
    guard let sheet = app.networkConnectionWindowController, browser.attachedSheet === sheet.window else {
        throw smokeError("The SMB connection did not use the existing window as a sheet.")
    }
    try expect(mountRequests.map(\.url.absoluteString) == ["smb://nas.example/"], "NetFS did not receive a share-free server address.")
    left.onActivate?()
    sheet.addressField.stringValue = "smb://user:ignored@nas.example/Team"
    sheet.validateAddress()
    try expect(sheet.parsedAddress?.url.password == nil, "The manual share address retained an embedded password.")
    sheet.connectButton.performClick(nil)
    try waitForSmokeCondition("The manual SMB share did not open in the archive pane or refresh the mount list.") {
        app.networkConnectionWindowController == nil && right.navigation.location == .local(team) && connected.numberOfRows == 5
    }
    try expect(left.navigation.location != .local(team), "The successful connection targeted the pane made active after opening the window.")
    try waitForSmokeCondition("The discovered SMB row did not match the mounted share by host and port.") {
        rowValue("volumes", in: nearby, row: rowIndex("SMB", column: "protocol", server: "Storage", in: nearby)) == "Team"
    }
    try expect(rowValue("volumes", in: nearby, row: rowIndex("AFP", column: "protocol", in: nearby)) == "Photos",
               "The browser did not match an AFP mount recorded under its DNS-SD service name.")
    try expect(rowValue("protocol", in: connected, row: rowIndex("Builds", column: "name", in: connected)) == "NFS",
               "The browser lost the NFS protocol when the mount had no server address.")

    try select("WebDAV (HTTPS)", column: "protocol", in: nearby)
    try click("network-volumes-connect", in: browser)
    try waitForSmokeCondition("WebDAV did not open the editable server address.") {
        app.networkConnectionWindowController?.addressField.stringValue == "https://nas.example/"
    }
    try expect(mountRequests.count == 2, "A WebDAV advertisement started mounting before the path was confirmed.")
    app.networkConnectionWindowController?.cancelButton.performClick(nil)
    try waitForSmokeCondition("The WebDAV sheet did not close.") { app.networkConnectionWindowController == nil }

    for (type, profile) in [("SFTP", sftp), ("FTP", ftp)] {
        try select(type, column: "protocol", in: nearby)
        try click("network-volumes-connect", in: browser)
        let title = String(localized: "Connect to Remote Server")
        try waitForSmokeCondition("The \(type) row did not hand off to the remote connector.") {
            NSApp.windows.contains { $0.title == title && $0.isVisible }
        }
        guard let remote = NSApp.windows.first(where: { $0.title == title && $0.isVisible }) else {
            throw smokeError("The remote connection window disappeared.")
        }
        let username: NSTextField = try control("remote-username", in: remote)
        let host: NSTextField = try control("remote-host", in: remote)
        let port: NSTextField = try control("remote-port", in: remote)
        try expect(username.stringValue == profile.username && host.stringValue == profile.host && port.stringValue == String(profile.port),
                   "The discovered \(type) endpoint did not reuse the matching saved profile.")
        try click("remote-connect", in: remote)
        let location = PaneLocation.remote(profileID: profile.id, path: profile.initialPath)
        try waitForSmokeCondition("The \(type) profile did not become an actionable connected row.") {
            right.navigation.location == location && rowIndex(type, column: "protocol", in: connected) >= 0
        }
        remote.close()
    }
    let reopened = try openVolumes(from: right, side: "right", in: app)
    try expect(reopened === browser, "The remote pane opened a second Network Volumes window.")
    try select("FTP", column: "protocol", in: connected)
    try click("network-volumes-disconnect", in: browser)
    try answerDisconnect(in: browser, confirm: true)
    try waitForSmokeCondition("Disconnect did not remove the FTP session from the live list.") {
        rowIndex("FTP", column: "protocol", in: connected) == -1 && right.currentConnectionState == .disconnected
    }

    try select("Team", column: "name", in: connected)
    try click("network-volumes-open", in: browser)
    try waitForSmokeCondition("Opening a connected share did not navigate the remote pane and dismiss the browser.") {
        app.networkVolumesWindowController == nil && right.navigation.location == .local(team)
    }
    try expect(discovery.stops > 0, "Closing Network Volumes left Bonjour discovery running.")
    let localBrowser = try openVolumes(from: right, side: "right", in: app)
    let localConnected: NSTableView = try control("network-volumes-connected", in: localBrowser)
    let status: NSTextField = try control("network-volumes-status", in: localBrowser)
    try waitForSmokeCondition("Reopening Network Volumes did not refresh its mounts.") { localConnected.numberOfRows == 6 }
    try select("Team", column: "name", in: localConnected)
    try click("network-volumes-disconnect", in: localBrowser)
    try answerDisconnect(in: localBrowser, confirm: false)
    try expect(unmountAttempts == 0, "Cancelling a disconnect called the unmount operation.")
    try click("network-volumes-disconnect", in: localBrowser)
    try answerDisconnect(in: localBrowser, confirm: true)
    try waitForSmokeCondition("The failed unmount did not retain the mount and show the error.") {
        status.stringValue.contains("busy") && localConnected.numberOfRows == 6
    }
    try click("network-volumes-disconnect", in: localBrowser)
    try answerDisconnect(in: localBrowser, confirm: true)
    try waitForSmokeCondition("Unmount did not refresh the mount list and return the affected pane to Home.") {
        unmountAttempts == 2 && localConnected.numberOfRows == 5 && right.navigation.location == .local(home)
    }
    try select("Photos", column: "name", in: localConnected)
    mounts.replace(with: otherVolumes.filter { $0.name != "Photos" })
    try click("network-volumes-open", in: localBrowser)
    try waitForSmokeCondition("A removed volume was still actionable.") {
        status.stringValue == NetworkVolumeError.noLongerMounted.localizedDescription &&
            localConnected.numberOfRows == 4 && right.navigation.location == .local(home)
    }
    mounts.replace(with: [])
    try click("network-volumes-refresh", in: localBrowser)
    try waitForSmokeCondition("Refresh did not reflect external mount removal.") { localConnected.numberOfRows == 1 }
    print("SMOKE NETWORK ASSERT PASS: pane menu, connected mounts and remotes, Bonjour matching, share selection fallback, refresh, and confirmed disconnect")
}

private func expect(_ condition: Bool, _ message: String) throws {
    guard condition else { throw smokeError(message) }
}

@MainActor
private func control<T: NSView>(_ identifier: String, in window: NSWindow) throws -> T {
    guard let root = window.contentView, let view = findSmokeView(identifier, in: root) as? T else {
        throw smokeError("The network fixture could not find \(identifier).")
    }
    return view
}

@MainActor
private func click(_ identifier: String, in window: NSWindow) throws {
    let button: NSButton = try control(identifier, in: window)
    try waitForSmokeCondition("\(identifier) did not become enabled.") { button.isEnabled }
    button.performClick(nil)
}

@MainActor
private func openVolumes(from pane: PaneViewController, side: String, in app: AppDelegate) throws -> NSWindow {
    guard let popup = findSmokeView("pane-\(side)-volume-menu", in: pane.view) as? NSPopUpButton,
          let item = popup.item(withTitle: String(localized: "Network Volumes…")), let action = item.action,
          item.isEnabled else { throw smokeError("The \(side) pane menu lacked an actionable Network Volumes item.") }
    popup.select(item)
    guard NSApp.sendAction(action, to: item.target, from: item),
          let browser = app.networkVolumesWindowController?.window else {
        throw smokeError("Invoking the Network Volumes menu item did not open the window.")
    }
    try expect(popup.indexOfSelectedItem == 0, "The popup replaced the current volume title with its action label.")
    let workspaceFrame = app.window.frame
    let visibleFrame = app.window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? workspaceFrame
    let expected = WindowFramePlacement.centeredFrame(parentFrame: workspaceFrame, auxiliarySize: browser.frame.size, visibleFrame: visibleFrame)
    try expect(abs(browser.frame.minX - expected.minX) <= 1 && abs(browser.frame.minY - expected.minY) <= 1,
               "The Network Volumes window did not center on the workspace.")
    return browser
}

@MainActor
private func rowValue(_ column: String, in table: NSTableView, row: Int) -> String? {
    guard row >= 0 else { return nil }
    let columnIndex = table.column(withIdentifier: NSUserInterfaceItemIdentifier(column))
    return (table.view(atColumn: columnIndex, row: row, makeIfNecessary: true) as? NSTextField)?.stringValue
}

@MainActor
private func rowIndex(_ value: String, column: String, server: String? = nil, in table: NSTableView) -> Int {
    (0..<table.numberOfRows).first { row in
        rowValue(column, in: table, row: row) == value && (server == nil || rowValue("server", in: table, row: row) == server)
    } ?? -1
}

@MainActor
private func select(_ value: String, column: String, server: String? = nil, in table: NSTableView) throws {
    let row = rowIndex(value, column: column, server: server, in: table)
    try expect(row >= 0, "Missing \(value) in the \(column) column.")
    table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
}

@MainActor
private func answerDisconnect(in window: NSWindow, confirm: Bool) throws {
    try waitForSmokeCondition("Disconnect did not require confirmation.") { window.attachedSheet != nil }
    if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: confirm ? .alertFirstButtonReturn : .alertSecondButtonReturn) }
}

private final class NetworkMountTableFixture: @unchecked Sendable {
    private let lock = NSLock()
    private var volumes: [NetworkVolumeInfo] = []

    func snapshot() -> [NetworkVolumeInfo] { lock.withLock { volumes } }
    func replace(with replacement: [NetworkVolumeInfo]) { lock.withLock { volumes = replacement } }
}

@MainActor
private final class NetworkVolumesBonjourFixture: NearbyServiceBrowsing {
    private(set) var starts = 0
    private(set) var stops = 0
    var isUnavailable = false
    func start(_ update: @escaping ([BonjourServiceRecord]) -> Void, onUnavailable: @escaping () -> Void) {
        starts += 1
        if isUnavailable { onUnavailable(); return }
        update([.init(name: "Storage", type: .smb), .init(name: "Media", type: .afp), .init(name: "Storage", type: .webdavs),
                .init(name: "Storage", type: .sftp), .init(name: "Storage", type: .ftp), .init(name: "Offline", type: .smb)])
    }
    func stop() { stops += 1 }
    func resolve(_ record: BonjourServiceRecord) async throws -> ResolvedNearbyService {
        if record.name == "Offline" { throw NearbyResolutionError.timedOut }
        return .init(host: "nas.example", port: record.type == .sftp ? 2222 : record.type.defaultPort)
    }
}
