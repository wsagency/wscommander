import AppKit
import WscommanderCore

@MainActor
func runNetworkVolumesSmoke(home: URL) throws {
    let root = home.appendingPathComponent("NetworkVolumes", isDirectory: true)
    let team = root.appendingPathComponent("Team", isDirectory: true)
    let photos = root.appendingPathComponent("Photos", isDirectory: true)
    let archiveFolder = root.appendingPathComponent("archive-source", isDirectory: true)
    for folder in [team, photos, archiveFolder] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    try Data("fixture".utf8).write(to: archiveFolder.appendingPathComponent("entry.txt"))
    let archiveURL = root.appendingPathComponent("fixture.zip")
    _ = try ZipArchiveWriter.create(from: [archiveFolder], at: archiveURL, method: .store)
    let profileStore = RemoteProfileStore(fileURL: home.appendingPathComponent("Library/Application Support/Wscommander/remote-profiles.json"))
    let sftp = RemoteConnectionProfile(id: "volumes-sftp", host: "NAS.example.", port: 2222, username: "ssh-user",
                                       protocolKind: .sftp, initialPath: "/home/ssh-user")
    let ssh = RemoteConnectionProfile(id: "volumes-ssh", host: "nas.example", port: 22, username: "ssh-user",
                                      protocolKind: .sftp)
    let ftp = RemoteConnectionProfile(id: "volumes-ftp", host: "nas.example", username: "ftp-user", protocolKind: .ftp)
    try profileStore.save([ftp, sftp, ssh])

    let teamVolume = NetworkVolumeInfo(name: "Team", url: team, serverURL: URL(string: "smb://nas.example/Team"), protocolName: "SMB")
    let otherVolumes = [
        NetworkVolumeInfo(name: "Photos", url: photos,
                          serverURL: URL(string: "afp://Media._afpovertcp._tcp.local/Photos"), protocolName: "AFP"),
        NetworkVolumeInfo(name: "Builds", url: root.appendingPathComponent("Builds", isDirectory: true),
                          serverURL: nil, protocolName: "NFS"),
        NetworkVolumeInfo(name: "Documents", url: root.appendingPathComponent("Documents", isDirectory: true),
                          serverURL: URL(string: "https://nas.example/dav"), protocolName: "WebDAV"),
        NetworkVolumeInfo(name: "Different SMB Port", url: root.appendingPathComponent("Other", isDirectory: true),
                          serverURL: URL(string: "smb://nas.example:1445/Other"), protocolName: "SMB")
    ]
    let mounts = NetworkMountTableFixture()
    let delayedMount = NetworkMountGate()
    defer { delayedMount.release([]) }
    var browsers: [NetworkVolumesBonjourFixture] = []
    defer { browsers.forEach { $0.finishResolution() } }
    var mountRequests: [NetworkServerAddress] = []
    var unmountAttempts = 0
    let app = AppDelegate()
    app.remoteCredentials = SmokeInjectedCredentialStore(password: "fixture-saved-password")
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
        if address.url.host == "late.example" { return await delayedMount.wait() }
        if address.url.path == "/" { throw NetworkVolumeError.notFound(code: ENOENT) }
        mounts.replace(with: [teamVolume] + otherVolumes)
        if address.url.path == "/Single" { return [team] }
        try expect(address.url.absoluteString == "smb://user@nas.example/Team" && address.passwordWasIgnored,
                   "The mount call did not receive the sanitized manual share address.")
        return [team, photos]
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
    try waitForSmokeCondition("The archive pane did not load.") { right.navigation.location == archive && !right.isListingInProgress }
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
    try waitForSmokeCondition("Opening Network Volumes did not auto-browse nearby servers.") {
        discovery.starts == 1 && nearby.numberOfRows == 7
    }
    try expect(connected.numberOfRows == 0 && mountRequests.isEmpty,
               "Mounts appeared or connections started automatically during Browse Nearby.")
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
    try expect(discovery.starts == 3 && nearby.numberOfRows == 7 && mountRequests.isEmpty,
               "Browsing did not list injected advertisements without starting a connection.")
    try select("Offline", column: "server", in: nearby)
    try click("network-volumes-connect", in: browser)
    try waitForSmokeCondition("The failing resolution did not report an error.") {
        actionStatus.stringValue == NearbyResolutionError.timedOut.localizedDescription
    }
    try expect(app.networkConnectionWindowController == nil && mountRequests.isEmpty,
               "A failing Bonjour lookup attempted a network mount.")

    guard let volumes = app.networkVolumesWindowController else { throw smokeError("The volume browser was released.") }
    let remoteTitle = String(localized: "Connect to Remote Server")
    try beginDelayedNearbyConnect(.smb, in: browser, with: discovery)
    let originTab = right.tabs.activeID
    try expect(app.commandDispatcher.invoke("pane.swap"), "Could not swap panes during Nearby resolution.")
    let replacementTab = right.tabs.activeID
    let swappedRequests = (left.navigationRequestID, right.navigationRequestID)
    try expect(left.tabs.activeID == originTab && replacementTab != originTab, "The swap did not move the original tab.")
    try waitForSmokeCondition("The swapped panes did not finish listing.", seconds: 5) {
        !left.isListingInProgress && !right.isListingInProgress
    }
    discovery.finishResolution()
    try waitForSmokeCondition("The stale Nearby mount resolution did not finish.", seconds: 5) { !volumes.isPerformingAction }
    try expect(app.networkConnectionWindowController == nil && mountRequests.isEmpty &&
               swappedRequests == (left.navigationRequestID, right.navigationRequestID) && right.tabs.activeID == replacementTab,
               "A pending Nearby mount was handed off to the replacement tab after a pane swap.")
    try expect(app.commandDispatcher.invoke("pane.swap"), "Could not restore the original pane layout.")
    try waitForSmokeCondition("The original tab did not return to the right pane.", seconds: 5) {
        right.tabs.activeID == originTab && right.navigation.location == archive && !right.isListingInProgress
    }

    try beginDelayedNearbyConnect(.sftp, in: browser, with: discovery)
    right.goToLocation(.local(root))
    try waitForSmokeCondition("The origin tab did not finish its newer navigation.", seconds: 5) {
        right.navigation.location == .local(root) && !right.isListingInProgress
    }
    let newerRequest = right.navigationRequestID
    discovery.finishResolution()
    try waitForSmokeCondition("The stale Nearby remote resolution did not finish.", seconds: 5) { !volumes.isPerformingAction }
    try expect(right.tabs.activeID == originTab && right.navigationRequestID == newerRequest &&
               !NSApp.windows.contains { $0.title == remoteTitle && $0.isVisible },
               "A stale Nearby SFTP result opened a form for a different navigation.")
    right.goToLocation(archive)
    try waitForSmokeCondition("The archive did not reload in the origin tab.", seconds: 5) {
        right.navigation.location == archive && !right.isListingInProgress
    }

    try beginDelayedNearbyConnect(.smb, in: browser, with: discovery)
    left.onActivate?()
    discovery.finishResolution()
    try waitForSmokeCondition("The server-only SMB action did not open the NetFS fallback sheet.") {
        app.networkConnectionWindowController?.validationMessage.stringValue ==
            String(localized: "No shares were available. Enter a full share address and try again.")
    }
    guard let sheet = app.networkConnectionWindowController, browser.attachedSheet === sheet.window else {
        throw smokeError("The SMB connection did not use the existing window as a sheet.")
    }
    try expect(mountRequests.map(\.url.absoluteString) == ["smb://nas.example/"], "NetFS did not receive a share-free server address.")
    ViewChangeTurn.automation { right.selectEntry(named: "archive-source") }
    try expect(right.previewProvenance.isPausedByAutomation, "Automation did not pause the origin pane's preview.")
    sheet.addressField.stringValue = "smb://user:ignored@nas.example/Team"
    sheet.validateAddress()
    try expect(sheet.parsedAddress?.url.password == nil, "The manual share address retained an embedded password.")
    sheet.connectButton.performClick(nil)
    let picker = try waitForVolumePicker(in: sheet)
    try waitForSmokeCondition("All volumes did not appear in Connected while the choice was pending.") {
        connected.numberOfRows == 5
    }
    try expect(picker.itemTitles.suffix(2) == ["Team", "Photos"] && !sheet.connectButton.isEnabled && right.navigation.location == archive,
               "The mount did not offer both named volumes before changing the pane.")
    picker.selectItem(withTitle: "Photos")
    try sendAction(picker)
    sheet.connectButton.performClick(nil)
    try waitForSmokeCondition("The selected second volume did not finish listing in the original pane.") {
        app.networkConnectionWindowController == nil && right.navigation.location == .local(photos) && !right.isListingInProgress
    }
    try expect(left.navigation.location != .local(photos) && app.activePane === left && !right.previewProvenance.isPausedByAutomation,
               "The mounted volume lost the originating pane or the user's preview provenance.")
    let cancelChoice = try connectAddress("smb://user:ignored@nas.example/Team", in: browser, app: app)
    _ = try waitForVolumePicker(in: cancelChoice)
    cancelChoice.cancelButton.performClick(nil)
    try expect(app.networkConnectionWindowController == nil && connected.numberOfRows == 5 && right.navigation.location == .local(photos),
               "Cancelling the choice opened a volume or hid mounted shares.")
    _ = try connectAddress("smb://nas.example/Single", in: browser, app: app)
    try waitForSmokeCondition("A single volume did not open directly in the originating pane.") {
        app.networkConnectionWindowController == nil && right.navigation.location == .local(team) && !right.isListingInProgress
    }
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
    try expect(mountRequests.count == 4, "A WebDAV advertisement started mounting before the path was confirmed.")
    app.networkConnectionWindowController?.cancelButton.performClick(nil)
    try waitForSmokeCondition("The WebDAV sheet did not close.") { app.networkConnectionWindowController == nil }

    try select("SFTP", column: "protocol", in: nearby)
    try click("network-volumes-connect", in: browser)
    let authorizedForm = try visibleRemoteForm(titled: remoteTitle)
    right.goToLocation(.local(root))
    try waitForSmokeCondition("The pane did not navigate while the Nearby form was open.", seconds: 5) {
        right.navigation.location == .local(root) && !right.isListingInProgress
    }
    let requestBeforeConnect = right.navigationRequestID
    try click("remote-connect", in: authorizedForm)
    try waitForSmokeCondition("The authorized SFTP connection did not appear in Connected.", seconds: 5) {
        rowIndex("ssh-user · /home/ssh-user", column: "name", in: connected) >= 0
    }
    try expect(right.tabs.activeID == originTab && right.navigationRequestID == requestBeforeConnect &&
               right.navigation.location == .local(root), "The Nearby form redirected a newer navigation after connecting.")
    authorizedForm.close()

    for (type, profile) in [("SFTP", sftp), ("SSH", ssh), ("FTP", ftp)] {
        try select(type, column: "protocol", in: nearby)
        try click("network-volumes-connect", in: browser)
        let remote = try visibleRemoteForm(titled: remoteTitle)
        let username: NSTextField = try control("remote-username", in: remote)
        let host: NSTextField = try control("remote-host", in: remote)
        let port: NSTextField = try control("remote-port", in: remote)
        try expect(username.stringValue == profile.username && host.stringValue == "nas.example" && port.stringValue == String(profile.port),
                   "The discovered \(type) endpoint did not reuse the matching saved profile.")
        _ = ViewChangeTurn.automation { right.selectEntries(named: []) }
        try expect(right.previewProvenance.isPausedByAutomation, "The remote connect fixture did not start with preview paused.")
        let previousListing = right.listingSnapshot.generation
        try click("remote-connect", in: remote)
        let location = PaneLocation.remote(profileID: profile.id, path: profile.initialPath)
        try waitForSmokeCondition("The \(type) profile did not become an actionable connected row.") {
            right.navigation.location == location && right.listingSnapshot.generation > previousListing && !right.isListingInProgress
        }
        try expect(!right.previewProvenance.isPausedByAutomation && !right.previewProvenance.selectionIsFromAutomation,
                   "The deferred \(type) listing did not inherit the user-initiated connection.")
        remote.close()
    }
    try waitForSmokeCondition("The SSH and SFTP rows did not match their separate ports.") {
        rowValue("volumes", in: nearby, row: rowIndex("SSH", column: "protocol", server: "Storage", in: nearby)) == ssh.username &&
            rowValue("volumes", in: nearby, row: rowIndex("SFTP", column: "protocol", server: "Storage", in: nearby)) == "ssh-user · /home/ssh-user"
    }
    try profileStore.upsert(RemoteConnectionProfile(id: "volumes-sftp-alternate", host: sftp.host, port: sftp.port,
                                                   username: "alternate-user", protocolKind: .sftp, initialPath: "/alternate"))
    try checkManualRemoteForms(in: browser, app: app, pane: right, connected: connected)
    let reopened = try openVolumes(from: right, side: "right", in: app)
    try expect(reopened === browser, "The remote pane opened a second Network Volumes window.")
    try select("FTP", column: "protocol", in: connected)
    try click("network-volumes-disconnect", in: browser)
    try waitForSmokeCondition("The first FTP disconnect confirmation did not open.") { browser.attachedSheet != nil }
    app.disconnectRemote()
    try waitForSmokeCondition("The first FTP session did not disconnect.") { right.currentConnectionState == .disconnected }
    var reconnectResult: Result<Void, Error>?
    Task {
        do {
            try await right.router.remote.connect(profileID: ftp.id)
            right.refresh()
            reconnectResult = .success(())
        } catch { reconnectResult = .failure(error) }
    }
    try waitForSmokeCondition("The FTP replacement did not finish connecting.") { reconnectResult != nil }
    try reconnectResult?.get()
    try waitForSmokeCondition("The FTP pane did not list its replacement connection.") {
        right.currentConnectionState == .connected && !right.isListingInProgress
    }
    try answerDisconnect(in: browser, confirm: true)
    try waitForSmokeCondition("The old confirmation did not detect the replaced FTP session.") {
        actionStatus.stringValue == String(localized: "The remote session changed. Select it again to disconnect.") &&
            rowIndex("FTP", column: "protocol", in: connected) >= 0 && right.currentConnectionState == .connected
    }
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

    _ = try connectAddress("smb://late.example/share", in: localBrowser, app: app)
    try waitForSmokeCondition("The mount did not reach the gate before swapping panes.") { delayedMount.isPending }
    try expect(app.commandDispatcher.invoke("pane.swap"), "Could not swap panes during a pending mount.")
    let swapped = (left.navigationRequestID, right.navigationRequestID)
    delayedMount.release([team])
    try waitForSmokeCondition("The mount after a pane swap did not finish.") { app.networkConnectionWindowController == nil }
    try expect(swapped == (left.navigationRequestID, right.navigationRequestID), "The old mount redirected a pane after its tab was swapped.")

    let closingChoice = try connectAddress("smb://user:ignored@nas.example/Team", in: localBrowser, app: app)
    let closingPicker = try waitForVolumePicker(in: closingChoice)
    let beforeClose = right.navigationRequestID
    localBrowser.close()
    try expect(app.networkVolumesWindowController == nil && app.networkConnectionWindowController == nil,
               "Closing Network Volumes retained the mounted-volume choice.")
    closingPicker.selectItem(withTitle: "Team")
    try sendAction(closingPicker)
    try sendAction(closingChoice.connectButton)
    try expect(right.navigationRequestID == beforeClose, "A dismissed mount choice could still navigate.")

    let resolvingBrowser = try openVolumes(from: right, side: "right", in: app)
    guard let resolvingVolumes = app.networkVolumesWindowController, let resolvingDiscovery = browsers.last else {
        throw smokeError("Reopening Network Volumes did not create its resolver.")
    }
    try click("network-volumes-browse", in: resolvingBrowser)
    try beginDelayedNearbyConnect(.ftp, in: resolvingBrowser, with: resolvingDiscovery)
    let requestBeforeClose = right.navigationRequestID
    resolvingBrowser.close()
    resolvingDiscovery.finishResolution()
    try waitForSmokeCondition("Closing Network Volumes did not cancel the resolver.", seconds: 5) {
        resolvingDiscovery.resolutionWasCancelled == true && !resolvingVolumes.isPerformingAction
    }
    try expect(!NSApp.windows.contains { $0.title == remoteTitle && $0.isVisible } &&
               right.navigationRequestID == requestBeforeClose, "A late resolver result reopened a connection after close.")

    for closesWorkspace in [false, true] {
        let mountingBrowser = try openVolumes(from: right, side: "right", in: app)
        _ = try connectAddress("smb://late.example/share", in: mountingBrowser, app: app)
        try waitForSmokeCondition("The mount did not reach the gate before closing.") { delayedMount.isPending }
        let origin = right.navigation.location
        let request = right.navigationRequestID
        if closesWorkspace { app.window.performClose(nil) } else { mountingBrowser.close() }
        try expect(app.networkVolumesWindowController == nil && app.networkConnectionWindowController == nil,
                   "Closing the window left a mount sheet running.")
        delayedMount.release([team])
        try waitForSmokeCondition("The late mount did not observe cancellation.") { delayedMount.wasCancelled == true }
        try expect(right.navigation.location == origin && right.navigationRequestID == request,
                   "The cancelled mount started navigation on a closed window's behalf.")
    }
    try expect(!app.window.isVisible, "The workspace did not close.")
    try checkSavedCredentialEdits()
    try checkHTTPForms(home: home)
    print("SMOKE NETWORK ASSERT PASS: delayed Nearby Connect keeps its click-time origin and cancels on close")
    print("SMOKE NETWORK ASSERT PASS: named mounts, pane swaps and close, endpoint matching, exact disconnect and replacement, URL prefill, and preview provenance")
}

@MainActor
private func beginDelayedNearbyConnect(_ type: BonjourServerProtocol, in window: NSWindow,
                                       with discovery: NetworkVolumesBonjourFixture) throws {
    let table: NSTableView = try control("network-volumes-nearby", in: window)
    try select(type.displayName, column: "protocol", server: "Storage", in: table)
    discovery.holdNextResolution = type
    try click("network-volumes-connect", in: window)
    try waitForSmokeCondition("The Nearby resolver did not reach the gate.", seconds: 5) { discovery.isResolving }
}

@MainActor
private func visibleRemoteForm(titled title: String) throws -> NSWindow {
    try waitForSmokeCondition("Nearby did not open the remote connection form.", seconds: 5) {
        NSApp.windows.contains { $0.title == title && $0.isVisible }
    }
    guard let form = NSApp.windows.first(where: { $0.title == title && $0.isVisible }) else {
        throw smokeError("The remote connection form disappeared.")
    }
    return form
}

@MainActor
private func connectAddress(_ address: String, in browser: NSWindow, app: AppDelegate) throws -> NetworkConnectionWindowController {
    try click("network-volumes-address", in: browser)
    guard let sheet = app.networkConnectionWindowController else { throw smokeError("The address sheet did not open.") }
    sheet.addressField.stringValue = address
    sheet.validateAddress()
    try expect(sheet.connectButton.isEnabled && sheet.parsedAddress?.url.password == nil,
               "The test address was rejected or carried a URL password into the connection.")
    sheet.connectButton.performClick(nil)
    return sheet
}

@MainActor
private func waitForVolumePicker(in sheet: NetworkConnectionWindowController) throws -> NSPopUpButton {
    guard let window = sheet.window else { throw smokeError("The connected-volume choice lost its window.") }
    let picker: NSPopUpButton = try control("network-mounted-volume", in: window)
    try waitForSmokeCondition("The mounted-volume picker did not become visible.") { !picker.isHiddenOrHasHiddenAncestor }
    return picker
}

@MainActor
private func checkManualRemoteForms(in browser: NSWindow, app: AppDelegate, pane: PaneViewController,
                                    connected: NSTableView) throws {
    func openForm(_ address: String) throws -> NSWindow {
        _ = try connectAddress(address, in: browser, app: app)
        let title = String(localized: "Connect to Remote Server")
        try waitForSmokeCondition("The URL did not open the remote form.") {
            NSApp.windows.contains { $0.title == title && $0.isVisible }
        }
        guard let form = NSApp.windows.first(where: { $0.title == title && $0.isVisible }) else {
            throw smokeError("The remote form closed unexpectedly.")
        }
        return form
    }

    for (address, user, path, hasSavedProfile) in [
        ("sftp://other-user:ignored@nas.example:2222/desired%20files/", "other-user", "/desired files/", false),
        ("sftp://ssh-user:ignored@nas.example:2222/explicit", "ssh-user", "/explicit", true),
        ("ftp://ftp-user:ignored@nas.example/manual%20ftp", "ftp-user", "/manual ftp", true),
        ("sftp://ssh-user@nas.example:2222/", "ssh-user", "/", true)
    ] {
        let form = try openForm(address)
        let username: NSTextField = try control("remote-username", in: form)
        let initialPath: NSTextField = try control("remote-initial-path", in: form)
        let profiles: NSPopUpButton = try control("remote-profile-picker", in: form)
        let password: NSSecureTextField = try control("remote-password", in: form)
        try expect(username.stringValue == user && initialPath.stringValue == path && (profiles.indexOfSelectedItem > 0) == hasSavedProfile,
                   "The manual URL did not preserve the supplied account and path or selected an unrelated profile.")
        if hasSavedProfile {
            try waitForSmokeCondition("The exact saved account's credential did not load.") { password.stringValue == "fixture-saved-password" }
        } else {
            try click("remote-disconnect", in: form)
            let validation: NSTextField = try control("remote-validation", in: form)
            try expect(validation.stringValue == String(localized: "No connected session matches this server and account.") &&
                       password.stringValue.isEmpty && form.attachedSheet == nil && pane.currentConnectionState == .connected,
                       "An unmatched URL loaded a credential or targeted the originating pane's previous session.")
        }
        form.close()
    }

    let form = try openForm("sftp://ssh-user@nas.example:22/")
    try click("remote-disconnect", in: form)
    try answerDisconnect(in: form, confirm: false)
    try waitForSmokeCondition("Cancelling the form confirmation did not leave the matching session connected.") {
        form.attachedSheet == nil && rowIndex("ssh-user", column: "name", in: connected) >= 0
    }
    try click("remote-disconnect", in: form)
    try answerDisconnect(in: form, confirm: true)
    try waitForSmokeCondition("The form did not disconnect the exact matching server port and account.") {
        rowIndex("ssh-user", column: "name", in: connected) == -1
    }
    try expect(pane.currentConnectionState == .connected && rowIndex("FTP", column: "protocol", in: connected) >= 0 &&
               rowIndex("ssh-user · /home/ssh-user", column: "name", in: connected) >= 0,
               "The form disconnected a session at another endpoint.")
    form.close()
}

@MainActor
private func checkHTTPForms(home: URL) throws {
    let store = RemoteProfileStore(fileURL: home.appendingPathComponent("http-profiles.json"))
    let credentials = SmokeInjectedCredentialStore(password: "fixture-secret")
    let controller = RemoteConnectionWindowController(profiles: [], credentialStore: credentials)
    guard let form = controller.window else { throw smokeError("Missing connection form.") }
    controller.showWindow(nil)
    defer { controller.close() }
    let kind: NSPopUpButton = try control("remote-protocol-picker", in: form)
    kind.selectItem(at: 2)
    try sendAction(kind)
    form.contentView?.layoutSubtreeIfNeeded()
    let endpoint: NSTextField = try control("remote-host", in: form)
    let user: NSTextField = try control("remote-username", in: form)
    let secret: NSSecureTextField = try control("remote-password", in: form)
    let bucket: NSTextField = try control("remote-bucket", in: form)
    let region: NSTextField = try control("remote-region", in: form)
    var captured: RemoteConnectionProfile?
    controller.onConnect = { profile, password, _ in
        if password == "fixture-secret" { captured = profile }
    }
    endpoint.stringValue = "https://files.example:9443"
    user.stringValue = "fixture-id"
    bucket.stringValue = "fixture"
    region.stringValue = "auto"
    secret.stringValue = "fixture-secret"
    try click("remote-connect", in: form)
    guard let profile = captured, profile.protocolKind == .s3, profile.http?.region == "auto", profile.port == 9443 else {
        throw smokeError("S3 fields did not reach the connection callback.")
    }
    try store.upsert(profile)
    captured = nil
    kind.selectItem(at: 3)
    try sendAction(kind)
    try expect(secret.stringValue.isEmpty, "A protocol switch retained an S3 secret.")
    form.contentView?.layoutSubtreeIfNeeded()
    let auth: NSPopUpButton = try control("remote-web-authentication", in: form)
    auth.selectItem(at: 1)
    try sendAction(auth)
    endpoint.stringValue = "http://files.example/dav/"
    secret.stringValue = "fixture-secret"
    try click("remote-connect", in: form)
    try expect(captured == nil, "The form accepted cleartext WebDAV.")
    endpoint.stringValue = "https://files.example/dav/"
    try click("remote-connect", in: form)
    guard let web = captured, web.protocolKind == .webdav, web.http?.authentication == .bearer,
          web.http?.root == "/dav", web.username.isEmpty else { throw smokeError("WebDAV profile was not captured.") }
    try store.upsert(web)
    try expect(try store.load() == [profile, web], "HTTPS profile store round trip failed.")
    let restored = RemoteConnectionWindowController(profiles: [profile], credentialStore: credentials)
    restored.showWindow(nil)
    defer { restored.close() }
    guard let window = restored.window else { throw smokeError("Missing restored form.") }
    let savedSecret: NSSecureTextField = try control("remote-password", in: window)
    let savedBucket: NSTextField = try control("remote-bucket", in: window)
    try waitForSmokeCondition("Saved HTTPS secret wasn't loaded.") { savedSecret.stringValue == "fixture-secret" }
    savedBucket.stringValue = "another"
    restored.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: savedBucket))
    try expect(savedSecret.stringValue.isEmpty, "A saved secret followed an edited bucket.")
}

@MainActor
private func checkSavedCredentialEdits() throws {
    let credentials = NetworkCredentialGate()
    defer { credentials.release(nil) }
    let profile = RemoteConnectionProfile(host: "nas.example", port: 21, username: "test-user", protocolKind: .sftp,
                                          sftpAuthentication: .password)
    let controller = RemoteConnectionWindowController(profiles: [profile], credentialStore: credentials)
    guard let form = controller.window else { throw smokeError("The saved credentials form did not open.") }
    controller.showWindow(nil)
    defer { controller.close() }
    let password: NSSecureTextField = try control("remote-password", in: form)
    let protocolPicker: NSPopUpButton = try control("remote-protocol-picker", in: form)
    let profiles: NSPopUpButton = try control("remote-profile-picker", in: form)
    let host: NSTextField = try control("remote-host", in: form)
    let port: NSTextField = try control("remote-port", in: form)
    let user: NSTextField = try control("remote-username", in: form)
    try waitForSmokeCondition("No credential read started for the saved profile.") { credentials.isPending }
    try sendAction(protocolPicker)
    credentials.release("fixture-only")
    try waitForSmokeCondition("Selecting the already-active protocol cancelled the saved password read.") { password.stringValue == "fixture-only" }
    try sendAction(protocolPicker)
    try expect(password.stringValue == "fixture-only" && port.stringValue == "21",
               "Selecting the active protocol cleared its credential or changed its saved port.")

    func loadSavedPassword() throws {
        try sendAction(profiles)
        try waitForSmokeCondition("No replacement credential read started.") { credentials.isPending }
        credentials.release("fixture-only")
        try waitForSmokeCondition("The saved credential did not load.") { password.stringValue == "fixture-only" }
    }

    for (field, value) in [(host, "other.example"), (port, "2222"), (user, "other-user")] {
        field.stringValue = value
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        try expect(password.stringValue.isEmpty, "Editing the remote account left its old saved password in the form.")
        try loadSavedPassword()
    }
    protocolPicker.selectItem(at: 0)
    try sendAction(protocolPicker)
    try expect(password.stringValue.isEmpty, "Switching protocols left the previous credential in the form.")

    try sendAction(profiles)
    try waitForSmokeCondition("No delayed credential read started.") { credentials.isPending }
    host.stringValue = "other.example"
    controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: host))
    credentials.release("fixture-only")
    try waitForSmokeCondition("Editing an account did not cancel its pending credential read.") { credentials.wasCancelled == true }
    try expect(password.stringValue.isEmpty, "A previous account's delayed credential filled in the edited form.")
}

private func expect(_ condition: Bool, _ message: String) throws {
    guard condition else { throw smokeError(message) }
}

@MainActor
private func sendAction(_ control: NSControl) throws {
    guard let action = control.action, NSApp.sendAction(action, to: control.target, from: control) else {
        throw smokeError("Could not dispatch the network control's action.")
    }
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
private final class NetworkMountGate {
    private var continuation: CheckedContinuation<[URL], Never>?
    private(set) var wasCancelled: Bool?
    var isPending: Bool { continuation != nil }

    func wait() async -> [URL] {
        wasCancelled = nil
        let result = await withCheckedContinuation { continuation = $0 }
        wasCancelled = Task.isCancelled
        return result
    }

    func release(_ urls: [URL]) {
        let pending = continuation
        continuation = nil
        pending?.resume(returning: urls)
    }
}

@MainActor
private final class NetworkCredentialGate: RemoteCredentialStore {
    private var continuation: CheckedContinuation<String?, Never>?
    private(set) var wasCancelled: Bool?
    var isPending: Bool { continuation != nil }

    func password(for profileID: String) async throws -> String? {
        wasCancelled = nil
        let result = await withCheckedContinuation { continuation = $0 }
        wasCancelled = Task.isCancelled
        return result
    }

    func release(_ password: String?) {
        let pending = continuation
        continuation = nil
        pending?.resume(returning: password)
    }

    func setPassword(_ password: String, for profileID: String) async throws {}
    func removePassword(for profileID: String) async throws {}
}

@MainActor
private final class NetworkVolumesBonjourFixture: NearbyServiceBrowsing {
    private(set) var starts = 0
    private(set) var stops = 0
    var isUnavailable = false
    var holdNextResolution: BonjourServerProtocol?
    private var pendingResolution: CheckedContinuation<Void, Never>?
    private(set) var resolutionWasCancelled: Bool?
    var isResolving: Bool { pendingResolution != nil }
    func start(_ update: @escaping ([BonjourServiceRecord]) -> Void, onUnavailable: @escaping () -> Void) {
        starts += 1
        if isUnavailable { onUnavailable(); return }
        update([.init(name: "Storage", type: .smb), .init(name: "Media", type: .afp), .init(name: "Storage", type: .webdavs),
                .init(name: "Storage", type: .sftp), .init(name: "Storage", type: .ssh), .init(name: "Storage", type: .ftp),
                .init(name: "Offline", type: .smb)])
    }
    func stop() { stops += 1 }
    func resolve(_ record: BonjourServiceRecord) async throws -> ResolvedNearbyService {
        if record.name == "Offline" { throw NearbyResolutionError.timedOut }
        if holdNextResolution == record.type {
            holdNextResolution = nil
            resolutionWasCancelled = nil
            await withCheckedContinuation { pendingResolution = $0 }
            resolutionWasCancelled = Task.isCancelled
        }
        return .init(host: "nas.example", port: record.type == .sftp ? 2222 : record.type.defaultPort)
    }

    func finishResolution() {
        let pending = pendingResolution
        pendingResolution = nil
        pending?.resume()
    }
}
