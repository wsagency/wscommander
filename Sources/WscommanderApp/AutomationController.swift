import AppKit
import WscommanderCore

/// Owns the automation endpoint and routes its requests into the panes, the operation queue,
/// and the command dispatcher. See dev-docs/decisions/0007-local-automation-api-and-mcp.md.
@MainActor
final class AutomationController: AutomationHost {
    struct Client: Equatable {
        let id: UUID
        let processID: Int32
        var name: String?
    }

    /// Each listener owns its own directory. Late callbacks from a stopped listener
    /// cannot revive clients in its replacement, even during a rapid stop/restart.
    private final class ClientDirectory: @unchecked Sendable {
        private let lock = NSLock()
        private var connected: [Client] = []
        private var recent: (client: Client, expires: ContinuousClock.Instant)?

        func connect(_ peer: AutomationSocketServer.Peer) {
            lock.withLock { connected.append(Client(id: peer.id, processID: peer.processID, name: nil)) }
        }

        func identify(_ id: UUID, name: String) {
            lock.withLock {
                if let index = connected.firstIndex(where: { $0.id == id }) { connected[index].name = name }
            }
        }

        func disconnect(_ id: UUID) {
            lock.withLock {
                guard let index = connected.firstIndex(where: { $0.id == id }) else { return }
                recent = (connected.remove(at: index), .now.advanced(by: .seconds(15)))
            }
        }

        func snapshot() -> (clients: [Client], recent: Client?) {
            lock.withLock {
                if let recent, recent.expires <= .now { self.recent = nil }
                return (connected, recent?.client)
            }
        }
    }

    private final class PermissionsBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value = AutomationPermissions()
        func set(_ newValue: AutomationPermissions) { lock.lock(); value = newValue; lock.unlock() }
        func get() -> AutomationPermissions { lock.lock(); defer { lock.unlock() }; return value }
    }

    static let stateDidChangeNotification = Notification.Name("WscommanderAutomationStateDidChange")

    private weak var app: AppDelegate?
    let socketURL: URL
    let auditLog: AutomationAuditLog
    private let permissions = PermissionsBox()
    private var server: AutomationSocketServer?
    private var dispatcher: AutomationDispatcher?
    private(set) var clients: [Client] = []
    private(set) var writesPaused = false
    private(set) var sessionsStopped = false
    private var refreshTimer: Timer?
    private var lastAuditID: UUID?
    private var directory = ClientDirectory()
    lazy var hud = AutomationHUD(controller: self)
    /// Why the endpoint is not listening although the API is enabled.
    private(set) var startError: String?

    init(app: AppDelegate, supportDirectory: URL) {
        self.app = app
        socketURL = supportDirectory.appendingPathComponent("ipc", isDirectory: true).appendingPathComponent("api.sock")
        auditLog = AutomationAuditLog(fileURL: supportDirectory.appendingPathComponent("automation-audit.jsonl"))
    }

    var isListening: Bool { server?.isRunning == true }

    private func notifyStateChange() {
        NotificationCenter.default.post(name: Self.stateDidChangeNotification, object: self)
    }

    /// Starts or stops the endpoint to match Settings > Automation.
    func applySettings() {
        guard let settings = app?.settingsCoordinator.settings.automation else { return }
        // All three switches: with the API turned off, a request that is still on its way to the
        // queue finds no permission left.
        if !settings.enabled {
            sessionsStopped = false
            writesPaused = false
        }
        let allowsMutations = settings.enabled && settings.allowMutations && !sessionsStopped && !writesPaused
        permissions.set(AutomationPermissions(mutations: allowsMutations,
                                              unattendedDestructive: allowsMutations && settings.allowUnattendedDestructive))
        // In this same turn: an operation a client queued under a switch that is now off, and
        // that has not started, is withdrawn. One that runs stops before its next change, or
        // asks before its next overwrite, also when the switch is turned on again.
        app?.operationPresenter.withdrawUnpermittedOperations()
        if settings.enabled && !sessionsStopped {
            start()
            refreshActivity()
        } else {
            stop()
        }
        notifyStateChange()
    }

    func togglePause() {
        guard isListening else { return }
        writesPaused.toggle()
        dispatcher?.setWritesPaused(writesPaused)
        applySettings()
    }

    /// Keep the endpoint closed even if the bridge automatically retries or another
    /// permission changes. Only an explicit restart (or disabling the API) resets this.
    func toggleSessions() {
        guard app?.settingsCoordinator.settings.automation.enabled == true else { return }
        sessionsStopped.toggle()
        applySettings()
    }

    // Sample bounded Core snapshots at most four times a second during bursts. A call
    // never posts a main-actor task, accesses AppKit, or waits for the inspector.
    func refreshActivity() {
        let snapshot = directory.snapshot()
        let clientsChanged = clients != snapshot.clients
        if clientsChanged {
            clients = snapshot.clients
            updateIndicator()
        }
        let entries = auditLog.entries
        if clientsChanged || entries.last?.id != lastAuditID {
            lastAuditID = entries.last?.id
            notifyStateChange()
        }
        hud.refresh(clients: clients.map(clientLabel), recent: snapshot.recent.map(clientLabel),
                    active: dispatcher?.activeRequests ?? [], entries: entries)
    }

    private func start() {
        guard server == nil else { return }
        let permissions = permissions
        let dispatcher = AutomationDispatcher(host: self, permissions: { permissions.get() }, auditLog: auditLog)
        dispatcher.setWritesPaused(writesPaused)
        let server = AutomationSocketServer(socketURL: socketURL)
        do {
            let directory = self.directory
            try server.start(connected: { peer in
                directory.connect(peer)
                return AutomationSession(dispatcher: dispatcher, processID: peer.processID) { name in
                    directory.identify(peer.id, name: name)
                }
            }, disconnected: { peer in directory.disconnect(peer.id) })
            self.server = server
            self.dispatcher = dispatcher
            refreshTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshActivity() }
            }
            startError = nil
            ApplicationLog.record("The automation endpoint is listening.", level: .information)
        } catch {
            startError = error.localizedDescription
            ApplicationLog.record("The automation endpoint could not start.", level: .errors)
        }
    }

    func stop() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        permissions.set(AutomationPermissions())
        dispatcher?.shutdown()
        server?.stop()
        server = nil
        dispatcher = nil
        startError = nil
        directory = ClientDirectory()
        refreshActivity()
    }

    func clientLabel(_ client: Client) -> String {
        client.name ?? String.localizedStringWithFormat(String(localized: "process %1$lld"), Int64(client.processID))
    }

    /// The text shown under the main window title while automation clients are connected.
    var indicatorText: String {
        guard !clients.isEmpty else { return "" }
        let names = clients.map(clientLabel).joined(separator: ", ")
        return String.localizedStringWithFormat(String(localized: "Automation client connected: %1$@"), names)
    }

    private func updateIndicator() {
        guard let window = app?.window else { return }
        let text = indicatorText
        guard window.subtitle != text else { return }
        window.subtitle = text
        if !text.isEmpty {
            NSAccessibility.post(element: window, notification: .announcementRequested,
                                 userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }

    // MARK: AutomationHost

    private func readyApp() throws -> AppDelegate {
        guard let app, app.acceptsAutomationWork else {
            throw AutomationError(.appNotReady, "WS Commander's main window is not available.")
        }
        return app
    }

    private func pane(_ selector: AutomationPaneSelector, in app: AppDelegate) -> PaneViewController {
        switch selector {
        case .left: app.leftPane
        case .right: app.rightPane
        case .active: app.activePane
        case .inactive: app.otherPane
        }
    }

    private func state(of pane: PaneViewController, in app: AppDelegate) -> AutomationPaneState {
        let cursor = pane.cursorEntry.flatMap { $0.name == ".." ? nil : $0 }
        return AutomationPaneState(
            side: pane === app.leftPane ? .left : .right,
            isActive: pane === app.activePane,
            location: pane.navigation.location,
            displayPath: pane.router.displayString(for: pane.navigation.location),
            tabs: pane.tabs.navigations.enumerated().map { index, navigation in
                AutomationTabState(location: navigation.location,
                                   displayPath: pane.router.displayString(for: navigation.location),
                                   isActive: index == pane.tabs.activeIndex)
            },
            viewMode: pane.viewMode, sort: pane.sort, showsHiddenFiles: pane.showHiddenFiles,
            listingGeneration: pane.listingSnapshot.generation, isLoading: pane.isListingInProgress,
            entryCount: pane.displayedEntries.count, cursor: cursor, selectionCount: pane.selectedEntries.count,
            capabilities: pane.currentCapabilities, connection: pane.currentConnectionState,
            status: pane.currentStatusText
        )
    }

    func appInfo() async -> AutomationAppInfo {
        let info = Bundle.main.infoDictionary ?? [:]
        return AutomationAppInfo(name: "WS Commander",
                                 version: info["CFBundleShortVersionString"] as? String ?? "0",
                                 build: info["CFBundleVersion"] as? String ?? "0")
    }

    func workspaceState() async throws -> AutomationWorkspaceState {
        let app = try readyApp()
        return AutomationWorkspaceState(active: app.activePane === app.leftPane ? .left : .right,
                                        left: state(of: app.leftPane, in: app), right: state(of: app.rightPane, in: app))
    }

    func paneEntries(_ selector: AutomationPaneSelector) async throws -> (location: PaneLocation, entries: [PaneEntry]) {
        let pane = pane(selector, in: try readyApp())
        return (pane.navigation.location, pane.displayedEntries)
    }

    func paneSelection(_ selector: AutomationPaneSelector) async throws -> (cursor: PaneEntry?, entries: [PaneEntry]) {
        let pane = pane(selector, in: try readyApp())
        return (pane.cursorEntry.flatMap { $0.name == ".." ? nil : $0 }, pane.selectedEntries)
    }

    func list(_ location: PaneLocation) async throws -> [PaneEntry] {
        let router = try readyApp().activePane.router
        return try await router.list(location).entries
    }

    /// Waits until the pane has finished loading, then reports whether it shows `expected`.
    private func settle(_ pane: PaneViewController, expecting expected: PaneLocation?, timeout: TimeInterval,
                        in app: AppDelegate) async throws -> AutomationPaneState {
        let deadline = Date().addingTimeInterval(timeout)
        while pane.isListingInProgress {
            guard Date() < deadline else {
                throw AutomationError(.timeout, "The pane is still loading \(pane.router.displayString(for: expected ?? pane.navigation.location)).")
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        if let expected, !AutomationPath.sameLocation(pane.navigation.location, expected) {
            throw AutomationError(.navigationFailed, pane.currentStatusText)
        }
        return state(of: pane, in: app)
    }

    func navigate(_ selector: AutomationPaneSelector, to target: AutomationNavigationTarget, selecting name: String?,
                  timeout: TimeInterval) async throws -> (state: AutomationPaneState, changed: Bool) {
        let app = try readyApp()
        let pane = pane(selector, in: app)
        let before = pane.navigation.location
        var expected: PaneLocation?
        // What a client changes in a pane is marked as its doing (`ViewChangeTurn`): a preview
        // the user opened does not follow a cursor the client moved, now or when the listing arrives.
        ViewChangeTurn.automation {
            switch target {
            case .location(let location):
                // A local folder is addressed the way the pane itself would address it.
                let destination: PaneLocation
                if case .local(let url) = location { destination = .local(URL(fileURLWithPath: url.path).standardizedFileURL) }
                else { destination = location }
                expected = destination
                if let name { pane.reveal(entryNamed: name, in: destination) } else { pane.goToLocation(destination) }
            case .action(let action):
                switch action {
                case .up: pane.goUp()
                case .home: pane.goHome()
                case .back: pane.goBack()
                case .forward: pane.goForward()
                case .refresh: pane.refresh(selecting: name)
                }
            }
        }
        let state = try await settle(pane, expecting: expected, timeout: timeout, in: app)
        if let name, case .action(let action) = target, action != .refresh { ViewChangeTurn.automation { pane.selectEntry(named: name) } }
        return (state, !AutomationPath.sameLocation(before, state.location))
    }

    func activate(_ selector: AutomationPaneSelector) async throws -> AutomationPaneSide {
        let app = try readyApp()
        let pane = pane(selector, in: app)
        ViewChangeTurn.automation {
            pane.onActivate?()
            pane.focusTable()
        }
        return app.activePane === app.leftPane ? .left : .right
    }

    func select(_ selector: AutomationPaneSelector, mode: AutomationSelectionMode, names: [String],
                pattern: String?) async throws -> AutomationSelectionResult {
        let pane = pane(selector, in: try readyApp())
        var missing: [String] = []
        ViewChangeTurn.automation {
            switch mode {
            case .replace: missing = pane.selectEntries(named: Set(names))
            case .add:
                if let pattern { pane.selectGroup(pattern: pattern, selecting: true) }
                else { missing = pane.selectEntries(named: Set(names), extendSelection: true) }
            case .remove:
                if let pattern { pane.selectGroup(pattern: pattern, selecting: false) }
                else { pane.deselectEntries(named: Set(names)) }
            case .all: pane.selectAllVisibleEntries()
            case .none: _ = pane.selectEntries(named: [])
            case .invert: pane.invertSelection()
            }
        }
        return AutomationSelectionResult(selected: pane.selectedEntries.map(\.name), missing: missing,
                                         cursor: pane.cursorEntry.flatMap { $0.name == ".." ? nil : $0 })
    }

    func openTab(_ selector: AutomationPaneSelector, at location: PaneLocation?, timeout: TimeInterval) async throws -> AutomationPaneState {
        let app = try readyApp()
        let pane = pane(selector, in: app)
        var destination = location
        if case .local(let url)? = location {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw AutomationError(.notFound, "No such folder: \(url.path)", path: "params.location")
            }
            destination = .local(URL(fileURLWithPath: url.path).standardizedFileURL)
        }
        ViewChangeTurn.automation { if let destination { pane.createTab(at: destination) } else { pane.createTab() } }
        return try await settle(pane, expecting: nil, timeout: timeout, in: app)
    }

    func closeTab(_ selector: AutomationPaneSelector, index: Int?) async throws -> AutomationPaneState {
        let app = try readyApp()
        let pane = pane(selector, in: app)
        guard pane.tabs.navigations.count > 1 else {
            throw AutomationError(.unsupportedLocation, "The last tab of a pane cannot be closed.")
        }
        if let index {
            guard pane.tabs.navigations.indices.contains(index) else {
                throw AutomationError(.notFound, "The pane has no tab with index \(index).", path: "params.index")
            }
            ViewChangeTurn.automation { pane.closeTab(at: index) }
        } else {
            ViewChangeTurn.automation { pane.closeTab() }
        }
        return state(of: pane, in: app)
    }

    func selectTab(_ selector: AutomationPaneSelector, index: Int, timeout: TimeInterval) async throws -> AutomationPaneState {
        let app = try readyApp()
        let pane = pane(selector, in: app)
        guard pane.tabs.navigations.indices.contains(index) else {
            throw AutomationError(.notFound, "The pane has no tab with index \(index).", path: "params.index")
        }
        ViewChangeTurn.automation { pane.selectTab(at: index) }
        return try await settle(pane, expecting: nil, timeout: timeout, in: app)
    }

    func submit(_ submission: AutomationSubmission, confirmation: AutomationConfirmation?, client: String,
                events: AutomationOperationEvents) async throws {
        let app = try readyApp()
        // Runs on the main actor, as Settings changes do: the request is checked once more (its
        // connection, cancellation, and the current switches) in the turn that enqueues it.
        let enqueue = { [weak app] () throws -> Void in
            guard let app, app.acceptsAutomationWork else { events.declined(); return }
            try events.authorize()
            events.confirmed()
            switch submission {
            case .pane(let operation):
                app.run(operation, presentsSummary: false, mayStart: events.mayStart, authority: events.authority) { events.finished(.pane($0)) }
            case .trash(let id, let urls, let protecting):
                app.run(.trash(sources: urls, protecting: protecting), id: id, presentsSummary: false,
                        mayStart: events.mayStart, authority: events.authority, onReport: { events.finished(.file($0)) })
            }
        }
        let sources: [PaneEntryReference]
        switch submission {
        case .pane(let operation):
            sources = operation.sources
            if case .archive(let archiveURL, _)? = operation.destination, operation.kind != .extractFromArchive {
                let format = try? ArchiveFormat.detect(at: archiveURL)
                guard format?.isModifiable == true else {
                    throw AutomationError(.unsupportedLocation, "\(archiveURL.lastPathComponent) is a read-only archive format.")
                }
                // The engine refuses this as well, in the step that would start the program.
                guard format == .zip || format == .tar else {
                    throw AutomationError(.unsupportedLocation,
                        "\(archiveURL.lastPathComponent) cannot be changed through automation: a compressed TAR is rewritten by a separate program that writes the files itself. Only ZIP and TAR archives can be changed through the API.")
                }
            }
        case .trash(_, let urls, _):
            sources = urls.map(PaneEntryReference.local)
            let groups = DeleteSelectionGrouping.group(sources, using: app.trashCapabilityProvider)
            guard groups.immediate.isEmpty else {
                throw AutomationError(.unsupportedLocation,
                    "The volume \(groups.immediateVolumeNames.joined(separator: ", ")) has no Trash. Use operation.delete (tool: delete) to delete permanently.")
            }
        }
        // After a confirmation sheet nobody waits for an error: a request that may no longer run
        // is reported like a declined one, and nothing is queued.
        let enqueueConfirmed = {
            do { try enqueue() } catch { events.declined() }
        }
        switch confirmation {
        case nil: try enqueue()
        case .trash?: app.confirmTrash(sources, requester: client, onCancel: events.declined, onTrash: enqueueConfirmed)
        case .delete?:
            app.confirmImmediateDeletion(sources, volumeNames: [], requester: client, onCancel: events.declined,
                                         onDelete: enqueueConfirmed)
        }
    }

    func liveOperations() async throws -> [AutomationLiveOperation] {
        try readyApp().operationPresenter.automationOperations
    }

    func control(_ id: UUID, action: AutomationOperationAction, authorize: @escaping AutomationAuthorization) async throws -> Bool {
        let presenter = try readyApp().operationPresenter
        // The row changes in this turn. The queue is told in a later one, in order with the
        // row's enqueue and its earlier controls, and the request is asked again there: a
        // request that lost its standing in between changes nothing in the queue.
        try authorize()
        let accepted = await presenter.controlOperation(id, action: action, permitted: { (try? authorize()) != nil })
        if !accepted { try authorize() }
        return accepted
    }

    func commands() async throws -> [AutomationCommandInfo] {
        let dispatcher = try readyApp().commandDispatcher!
        return dispatcher.commandRegistry.commands.filter { !$0.isMenuGroup }.map { definition in
            AutomationCommandInfo(id: definition.id, title: dispatcher.localizedTitle(for: definition.id) ?? definition.titleKey,
                                  category: definition.category, isAvailable: dispatcher.isAvailable(definition.id))
        }
    }

    func runCommand(_ id: CommandID, authorize: @escaping AutomationAuthorization) async throws {
        // Some commands open a sheet or a modal dialog, so the reply does not wait for the
        // command to return. Whether it may run is decided in the turn that invokes it: the
        // app, the command's availability, and the request's authorization are all asked
        // directly before the invocation, with no turn of the main thread in between.
        try await AutomationMainTurn.perform(check: { [weak self] in
            guard let app = try self?.readyApp() else {
                throw AutomationError(.appNotReady, "WS Commander's main window is not available.")
            }
            guard app.commandDispatcher.isAvailable(id) else {
                throw AutomationError(.commandUnavailable, "\(id.rawValue) is not available for the current pane or selection.")
            }
            try authorize()
        }, act: { [weak self] in
            _ = self?.app?.commandDispatcher.invokeForAutomation(id)
        })
    }

    func remoteProfiles() async throws -> [AutomationRemoteProfile] {
        try await readyApp().automationRemoteProfiles()
    }
}
