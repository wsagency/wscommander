import AppKit
import QuickLookUI
import UniformTypeIdentifiers
import WscommanderCore
import Darwin

@MainActor
class AppearanceAwareBackgroundView: NSView {
    override var wantsUpdateLayer: Bool { true }
    override var isOpaque: Bool { true }

    override func updateLayer() {
        super.updateLayer()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
    }
}

@MainActor
final class CommanderWorkspaceViewController: NSViewController, NSSplitViewDelegate {
    let splitController: NSSplitViewController
    private let functionBar: NSStackView
    private let commandLineBar: CommandLineBarViewController
    private let buttonBar: UserCommandBarViewController
    private let contentStack = NSStackView()
    private let rootStack = NSStackView()
    private let outputSplit = NSSplitView()
    private let outputDrawer: NSView

    init(splitController: NSSplitViewController, functionBar: NSStackView,
         commandLineBar: CommandLineBarViewController, buttonBar: UserCommandBarViewController) {
        self.splitController = splitController
        self.functionBar = functionBar
        self.commandLineBar = commandLineBar
        self.buttonBar = buttonBar
        self.outputDrawer = commandLineBar.outputDrawerView
        super.init(nibName: nil, bundle: nil)
        addChild(splitController)
        addChild(commandLineBar)
        addChild(buttonBar)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func loadView() {
        let root = AppearanceAwareBackgroundView()
        contentStack.orientation = .vertical
        contentStack.alignment = .width
        contentStack.distribution = .fill
        contentStack.spacing = 0
        contentStack.autoresizingMask = [.width, .height]
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        commandLineBar.view.setContentHuggingPriority(.required, for: .vertical)
        commandLineBar.view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        splitController.view.setContentHuggingPriority(.defaultLow, for: .vertical)
        splitController.view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        outputSplit.isVertical = false
        outputSplit.dividerStyle = .thin
        outputSplit.delegate = self
        outputSplit.translatesAutoresizingMaskIntoConstraints = false
        outputSplit.setContentHuggingPriority(.defaultLow, for: .vertical)
        rootStack.orientation = .vertical
        rootStack.alignment = .width
        rootStack.distribution = .fill
        rootStack.spacing = 0
        rootStack.addArrangedSubview(contentStack)
        rootStack.addArrangedSubview(functionBar)
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(rootStack)
        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            rootStack.topAnchor.constraint(equalTo: root.topAnchor),
            rootStack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            contentStack.widthAnchor.constraint(equalTo: root.widthAnchor),
            functionBar.heightAnchor.constraint(equalToConstant: 32),
            functionBar.widthAnchor.constraint(equalTo: root.widthAnchor)
        ])
        contentStack.addArrangedSubview(buttonBar.view)
        contentStack.addArrangedSubview(splitController.view)
        contentStack.addArrangedSubview(commandLineBar.view)
        buttonBar.view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        splitController.view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        commandLineBar.view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        buttonBar.view.heightAnchor.constraint(equalToConstant: 32).isActive = true
        commandLineBar.view.heightAnchor.constraint(equalToConstant: 32).isActive = true
        outputDrawer.isHidden = true
        outputDrawer.setContentHuggingPriority(.required, for: .vertical)
        view = root
        commandLineBar.onOutputVisibilityChange = { [weak self] visible in
            self?.setOutputDrawerVisible(visible)
        }
    }
    override func viewDidAppear() {
        super.viewDidAppear()
        setOutputDrawerVisible(commandLineBar.isOutputDrawerVisible)
    }

    func setButtonBarVisible(_ visible: Bool) { buttonBar.view.isHidden = !visible }
    func setOutputDrawerVisible(_ visible: Bool) {
        guard isViewLoaded else { return }
        if visible {
            if !rootStack.arrangedSubviews.contains(where: { $0 === outputSplit }) {
                rootStack.removeArrangedSubview(contentStack)
                contentStack.removeFromSuperview()
                outputSplit.addSubview(contentStack)
                outputSplit.addSubview(outputDrawer)
                rootStack.insertArrangedSubview(outputSplit, at: 0)
            }
            outputDrawer.isHidden = false
            view.layoutSubtreeIfNeeded()
            let height = outputSplit.bounds.height
            if height >= 320 {
                let drawerHeight = min(150, max(100, height * 0.25))
                outputSplit.setPosition(height - drawerHeight, ofDividerAt: 0)
            }
        } else if rootStack.arrangedSubviews.contains(where: { $0 === outputSplit }) {
            outputDrawer.isHidden = true
            outputDrawer.removeFromSuperview()
            contentStack.removeFromSuperview()
            rootStack.removeArrangedSubview(outputSplit)
            outputSplit.removeFromSuperview()
            rootStack.insertArrangedSubview(contentStack, at: 0)
            view.layoutSubtreeIfNeeded()
        }
    }
    func splitView(_ splitView: NSSplitView, constrainSplitPosition proposedPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        guard dividerIndex == 0 else { return proposedPosition }
        guard outputDrawer.superview === splitView else { return splitView.bounds.height }
        return min(max(220, proposedPosition), max(220, splitView.bounds.height - 100))
    }
}
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSToolbarDelegate, UserCommandContextProvider {
    var applicationLauncher: any ExternalApplicationLaunching = WorkspaceApplicationLauncher()
    var networkVolumeMountOperation: NetworkConnectionWindowController.MountOperation = { address, allowUserInteraction in
        try await NetworkVolumeMounter().mount(address, allowUserInteraction: allowUserInteraction)
    }
    var networkRecentServersFileURL: URL?
    private var window: NSWindow!
    private var splitController: NSSplitViewController!
    private var workspaceController: CommanderWorkspaceViewController!
    var leftPane: PaneViewController!
    var rightPane: PaneViewController!
    private var servicesProvider: WscommanderServicesProvider?
    private var commandLineBar: CommandLineBarViewController!
    private var userCommandBar: UserCommandBarViewController!
    private var functionBarView: NSStackView!
    private var hotlistMenuController: HotlistMenuController!
    private var utilityMenuController: CommanderUtilityMenus!
    private var treePanelController: DirectoryTreeViewController?
    private var treePanelItem: NSSplitViewItem?
    private var treeChooserSource: DirectoryTreeViewController?
    var settingsCoordinator: SettingsCoordinator!
    private var commandRegistry: CommandRegistry!
    var commandDispatcher: CommandDispatcher!
    private var commandMenuBuilder: CommandMenuBuilder!
    private var pendingSettingsDiagnostic: String?
    private var didPresentSettingsDiagnostic = false
    private var store: WorkspaceStore!
    private var remoteProfileStore: RemoteProfileStore!
    private var pendingRemoteProfileStoreError: String?
    private var didPresentRemoteProfileStoreError = false
    private let remoteSessions = RemotePaneSessionRegistry()
    private let remoteCredentials: any RemoteCredentialStore = KeychainRemoteCredentialStore()
    var remoteFileSystemFactory: RemotePaneLocationProvider.FileSystemFactory?
    private var operationPresenter = FileOperationPresenter()
    private var showHiddenFiles = false
    private var persistenceWorkItem: DispatchWorkItem?
    private var activePaneIndex = 0
    private var searchWindowController: SearchWindowController?
    private var settingsWindowController: SettingsWindowController?
    private var commandPaletteWindowController: CommandPaletteWindowController?
    private var batchRenameWindowController: BatchRenameWindowController?
    private var remoteConnectionWindowController: RemoteConnectionWindowController?
    private(set) var networkConnectionWindowController: NetworkConnectionWindowController?
    private var networkUnmountInProgress = false
    private var fileInspectorWindowController: FileInspectorWindowController?
    private var inspectorStagingURL: URL?
    private var inspectorStagingRoots: Set<URL> = []
    private var operationSummaries: [FileOperationReport] = []
    private var paneOperationSummaries: [PaneOperationReport] = []
    private var folderSelectionAfterSummary: (url: URL, pane: PaneViewController, name: String)?
    private var isShowingOperationSummary = false
    private var isTerminating = false
    private var clipboardCutReferences: [PaneEntryReference] = []
    private var filePromiseDelegates: [UUID: PaneFilePromiseDelegate] = [:]
    private var quickViewController: QuickViewPaneViewController?
    private var quickViewItem: NSSplitViewItem?
    private var quickViewReplacedItem: NSSplitViewItem?
    private var quickViewItemIndex: Int?
    private var quickViewActivePaneIndex: Int?
    private var quickViewUpdateWork: DispatchWorkItem?
    private weak var packCompressionChoice: NSPopUpButton?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Wscommander", isDirectory: true)
        settingsCoordinator = SettingsCoordinator(url: support.appendingPathComponent("settings.json"))
        commandRegistry = try! CommandRegistry(definitions: BuiltInCommands.definitions)
        let settingsLoad: SettingsLoadResult
        do {
            settingsLoad = try settingsCoordinator.load()
        } catch {
            settingsLoad = SettingsLoadResult(settings: .default, diagnostic: error.localizedDescription)
        }
        ApplicationLog.setLevel(settingsCoordinator.settings.advanced.logLevel)
        if settingsLoad.diagnostic != nil {
            ApplicationLog.record("Settings were recovered from an invalid or unsupported document.", level: .warnings)
        }
        pendingSettingsDiagnostic = settingsLoad.diagnostic
        settingsCoordinator.onPersistenceError = { [weak self] error in
            self?.pendingSettingsDiagnostic = "Could not save settings: \(error.localizedDescription)"
            self?.presentPendingSettingsDiagnostic()
        }
        store = WorkspaceStore(fileURL: support.appendingPathComponent("workspace.json"))
        remoteProfileStore = RemoteProfileStore(fileURL: support.appendingPathComponent("remote-profiles.json"))
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let saved = (try? store.load()) ?? WorkspaceState(leftLocation: .local(home), rightLocation: .local(home))
        if settingsLoad.wasMissing, saved.showHiddenFiles {
            var importedSettings = settingsCoordinator.settings
            importedSettings.general.showHiddenFiles = true
            if let result = try? settingsCoordinator.replace(with: importedSettings, changedKeys: [.showHiddenFiles]) {
                _ = result
            } else {
                pendingSettingsDiagnostic = "The existing hidden-file preference could not be imported into settings."
            }
        }
        showHiddenFiles = settingsCoordinator.settings.general.showHiddenFiles
        let leftLocations = settingsCoordinator.settings.general.startupLeft.map { [$0] } ?? saved.leftTabLocations
        let rightLocations = settingsCoordinator.settings.general.startupRight.map { [$0] } ?? saved.rightTabLocations
        let leftActiveIndex = settingsCoordinator.settings.general.startupLeft == nil ? saved.leftActiveTabIndex : 0
        let rightActiveIndex = settingsCoordinator.settings.general.startupRight == nil ? saved.rightActiveTabIndex : 0
        let leftViewModes = settingsCoordinator.settings.general.startupLeft == nil ? saved.leftTabViewModes : [.full]
        let rightViewModes = settingsCoordinator.settings.general.startupRight == nil ? saved.rightTabViewModes : [.full]
        leftPane = PaneViewController(paneID: "left", tabLocations: leftLocations, activeTabIndex: leftActiveIndex,
                                      sort: saved.leftSort, showHidden: showHiddenFiles, recents: saved.recentLocations,
                                      tabViewModes: leftViewModes, router: locationRouter(),
                                      applicationLauncher: applicationLauncher)
        rightPane = PaneViewController(paneID: "right", tabLocations: rightLocations, activeTabIndex: rightActiveIndex,
                                       sort: saved.rightSort, showHidden: showHiddenFiles, recents: saved.recentLocations,
                                       tabViewModes: rightViewModes, router: locationRouter(),
                                       applicationLauncher: applicationLauncher)
        let currentSettings = settingsCoordinator.settings
        leftPane.applySettings(panels: currentSettings.panels, quickSearchMode: currentSettings.general.quickSearchMode)
        rightPane.applySettings(panels: currentSettings.panels, quickSearchMode: currentSettings.general.quickSearchMode)
        wire(leftPane, index: 0)
        wire(rightPane, index: 1)
        commandDispatcher = CommandDispatcher(registry: commandRegistry, settings: settingsCoordinator) { [weak self] in
            self?.commandAvailabilityContext() ?? CommandAvailabilityContext()
        }
        registerCommandHandlers()
        commandMenuBuilder = CommandMenuBuilder(registry: commandRegistry, dispatcher: commandDispatcher,
                                                stateProvider: { [weak self] in self?.menuState(for: $0) })
        NotificationCenter.default.addObserver(self, selector: #selector(settingsDidChange(_:)),
                                               name: SettingsCoordinator.didChangeNotification, object: settingsCoordinator)
        UserDefaults.standard.register(defaults: ["WscommanderShowUserCommandBar": false])
        commandLineBar = CommandLineBarViewController(directory: home, applicationLauncher: applicationLauncher)
        commandLineBar.terminalBundleIdentifierProvider = { [weak self] in
            self?.settingsCoordinator.settings.viewerEditorTerminal.terminalBundleIdentifier
        }
        commandLineBar.onRouteCommand = { [weak self] event, scope in
            self?.commandDispatcher.route(event, scope: scope) ?? false
        }
        commandLineBar.onInvokeCommand = { [weak self] id in self?.commandDispatcher.invoke(id) ?? false }
        commandLineBar.onChangeDirectory = { [weak self] url in self?.activePane.goToLocation(.local(url)) }
        commandLineBar.onOpen = { [weak self] url in self?.openCommandLineItem(url) }
        commandLineBar.currentFilePathProvider = { [weak self] in
            guard let self, let entry = self.activePane.selectedEntries.first else { return nil }
            return self.activePane.localURLs(for: [entry]).first
        }
        commandLineBar.currentFileNameProvider = { [weak self] in self?.activePane.selectedEntries.first?.name }
        commandLineBar.onCommand = { [weak self] command in self?.handleNonLocalCommand(command) ?? false }
        commandLineBar.onCancel = { [weak self] in self?.activePane.focusTable() }
        userCommandBar = UserCommandBarViewController(commandDispatcher: commandDispatcher, applicationLauncher: applicationLauncher)
        userCommandBar.onCommandsChanged = { [weak self] hasCommands in
            guard let self else { return }
            let enabled = UserDefaults.standard.bool(forKey: "WscommanderShowUserCommandBar")
            self.workspaceController?.setButtonBarVisible(hasCommands || enabled)
        }
        userCommandBar.contextProvider = self
        userCommandBar.onStatus = { [weak self] message in self?.activePane.setStatus(message) }
        userCommandBar.onInternalCommand = { [weak self] identifier in self?.runInternalUserCommand(identifier) }
        hotlistMenuController = HotlistMenuController { [weak self] in
            guard let self, case .local(let url) = self.activePane.navigation.location else { return nil }
            return url
        }

        splitController = NSSplitViewController()
        splitController.splitView.isVertical = true
        splitController.splitView.dividerStyle = .thin
        NotificationCenter.default.addObserver(self, selector: #selector(treePanelDidResizeSubviews(_:)),
                                               name: NSSplitView.didResizeSubviewsNotification, object: splitController.splitView)
        let leftItem = NSSplitViewItem(viewController: leftPane)
        let rightItem = NSSplitViewItem(viewController: rightPane)
        leftItem.minimumThickness = 280
        rightItem.minimumThickness = 280
        splitController.addSplitViewItem(leftItem)
        splitController.addSplitViewItem(rightItem)

        let styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        let savedFrame = NSRect(x: saved.windowX, y: saved.windowY, width: max(saved.windowWidth, 760), height: max(saved.windowHeight, 520))
        let contentRect = NSWindow.contentRect(forFrameRect: savedFrame, styleMask: styleMask)
        window = NSWindow(contentRect: contentRect, styleMask: styleMask, backing: .buffered, defer: false)
        window.title = "Wscommander"
        window.minSize = NSSize(width: 760, height: 520)
        window.delegate = self
        workspaceController = CommanderWorkspaceViewController(splitController: splitController, functionBar: makeFunctionBar(), commandLineBar: commandLineBar, buttonBar: userCommandBar)
        workspaceController.setButtonBarVisible(UserDefaults.standard.bool(forKey: "WscommanderShowUserCommandBar") || userCommandBar.hasCommands)
        window.contentViewController = workspaceController
        let toolbar = NSToolbar(identifier: "Wscommander.Toolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.setFrame(savedFrame, display: false)
        if saved.windowX == 0 && saved.windowY == 0 { window.center() }
        operationPresenter = FileOperationPresenter()
        operationPresenter.configurePaneOperations(PaneFileOperations(remote: locationRouter().remote))
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        splitController.view.layoutSubtreeIfNeeded()
        setActivePane(0)
        window.contentView?.layoutSubtreeIfNeeded()
        splitController.view.layoutSubtreeIfNeeded()
        centerPaneSplit()
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, window.isVisible else { return }
            window.contentView?.layoutSubtreeIfNeeded()
            self.splitController.view.layoutSubtreeIfNeeded()
            self.centerPaneSplit()
        }
        leftPane.focusTable()
        servicesProvider = WscommanderServicesProvider(appDelegate: self)
        NSApp.servicesProvider = servicesProvider
        NSUpdateDynamicServices()
        installMenus()
        presentPendingSettingsDiagnostic()
        presentPendingRemoteProfileStoreError()
    }
    func windowDidResize(_ notification: Notification) {
        if window.frame.width < 900 {
            if treePanelItem != nil { removeTreePanel() }
        } else if treePanelItem == nil, treePanelController != nil,
                  case .local = activePane.navigation.location {
            insertTreePanel()
            NSApplication.shared.mainMenu?.items.compactMap(\.submenu).first(where: { $0.title == "View" })?
                .item(withTitle: "Toggle Directory Tree")?.state = .on
        }
        persistTreePanelWidth()
        centerPaneSplit()
        schedulePersistence()
    }
    @objc private func treePanelDidResizeSubviews(_ notification: Notification) {
        persistTreePanelWidth()
        schedulePersistence()
    }
    private func centerPaneSplit() {
        guard let splitView = splitController?.splitView, splitView.bounds.width > 0 else { return }
        let divider = splitView.dividerThickness
        if let treePanelItem {
            let treeWidth = treePanelItem.viewController.view.frame.width
            let paneWidth = max(0, splitView.bounds.width - treeWidth - 2 * divider)
            splitView.setPosition(treeWidth + divider + paneWidth / 2, ofDividerAt: 1)
        } else {
            splitView.setPosition(splitView.bounds.width / 2, ofDividerAt: 0)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard operationPresenter.hasPendingOperations else {
            NestedArchiveCache.cleanupSession()
            return .terminateNow
        }
        isTerminating = true
        operationPresenter.cancelOperationsForTermination {
            NestedArchiveCache.cleanupSession()
            NSApplication.shared.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSWindow === window else { return }
        persistenceWorkItem?.cancel()
        persistWorkspace()
    }

    func windowDidMove(_ notification: Notification) { schedulePersistence() }

    var activePane: PaneViewController { activePaneIndex == 0 ? leftPane : rightPane }
    var otherPane: PaneViewController { activePaneIndex == 0 ? rightPane : leftPane }
    private func commandAvailabilityContext() -> CommandAvailabilityContext {
        func kind(_ location: PaneLocation) -> PaneLocationKind {
            switch location {
            case .local: .local
            case .archive: .archive
            case .remote: .remote
            }
        }
        let ubiquitousCount: Int
        if case .local(let directory) = activePane.navigation.location,
           UbiquitousContainerPath.isInside(path: directory.path, homeDirectory: NSHomeDirectory()) {
            ubiquitousCount = activePane.selectedEntries.reduce(into: 0) { count, entry in
                guard case .local(let url) = entry.reference,
                      (try? url.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem) == true else { return }
                count += 1
            }
        } else {
            ubiquitousCount = 0
        }
        return CommandAvailabilityContext(locationKind: kind(activePane.navigation.location),
                                          capabilities: activePane.currentCapabilities,
                                          selectionCount: activePane.selectedEntries.count,
                                          ubiquitousSelectionCount: ubiquitousCount,
                                          otherPaneLocationKind: kind(otherPane.navigation.location))
    }
    private func menuState(for id: CommandID) -> NSControl.StateValue? {
        switch id.rawValue {
        case "view.toggleHiddenFiles": return showHiddenFiles ? .on : .off
        case "view.toggleUserCommandBar": return userCommandBar?.view.isHidden == false ? .on : .off
        case "view.toggleDirectoryTree": return treePanelItem == nil ? .off : .on
        case "view.branch": return activePane.isBranchViewActive && !activePane.isSelectedBranchViewActive ? .on : .off
        case "view.branchSelectedDirectories": return activePane.isSelectedBranchViewActive ? .on : .off
        case "view.quickViewPane": return quickViewController == nil ? .off : .on
        case "mark.showOnlySelected": return activePane.isShowingOnlySelected ? .on : .off
        case "view.modeFull": return activePane.viewMode == .full ? .on : .off
        case "view.modeBrief": return activePane.viewMode == .brief ? .on : .off
        case "view.modeThumbnails": return activePane.viewMode == .thumbnails ? .on : .off
        default: return nil
        }
    }

    @objc private func settingsDidChange(_ notification: Notification) {
        guard let changed = notification.userInfo?["changedKeys"] as? Set<SettingsChangedKey> else { return }
        if changed.contains(.showHiddenFiles) {
            showHiddenFiles = settingsCoordinator.settings.general.showHiddenFiles
            leftPane.showHiddenFiles = showHiddenFiles
            rightPane.showHiddenFiles = showHiddenFiles
            leftPane.refresh()
            rightPane.refresh()
            persistWorkspace()
        }
        if changed.contains(.panels) || changed.contains(.quickSearchMode) {
            let current = settingsCoordinator.settings
            leftPane.applySettings(panels: current.panels, quickSearchMode: current.general.quickSearchMode)
            rightPane.applySettings(panels: current.panels, quickSearchMode: current.general.quickSearchMode)
        }
        if changed.contains(.showHiddenFiles) || changed.contains(.keyboardPreset) || changed.contains(.keyBindings) {
            refreshCommandSurfaces()
        }
        if changed.contains(.logging) {
            ApplicationLog.setLevel(settingsCoordinator.settings.advanced.logLevel)
        }
    }

    private func presentPendingSettingsDiagnostic() {
        guard !didPresentSettingsDiagnostic, let message = pendingSettingsDiagnostic,
              let window, window.isVisible else { return }
        didPresentSettingsDiagnostic = true
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = settingsCoordinator.persistenceBlocked ? "Settings could not be safely loaded" : "Settings were recovered"
        let backup = settingsCoordinator.backupURL.map { "\nBackup: \($0.path)" } ?? ""
        alert.informativeText = message + backup
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window)
    }
    private func locationRouter() -> PaneLocationRouter {
        let remoteSettings = settingsCoordinator.settings.remote
        let factory: RemotePaneLocationProvider.FileSystemFactory
        if let remoteFileSystemFactory {
            factory = remoteFileSystemFactory
        } else {
            let credentials = remoteCredentials
            factory = { profile in
                switch profile.protocolKind {
                case .ftp: return FTPClient(profile: profile, credentials: credentials, remoteSettings: remoteSettings)
                case .sftp: return SFTPClient(profile: profile, remoteSettings: remoteSettings)
                }
            }
        }
        let remote = RemotePaneLocationProvider(profiles: loadRemoteProfiles(), sessions: remoteSessions,
                                                credentials: remoteCredentials, factory: factory)
        return PaneLocationRouter(remote: remote)
    }

    private func loadRemoteProfiles() -> [RemoteConnectionProfile] {
        do {
            return try remoteProfileStore.load()
        } catch {
            if pendingRemoteProfileStoreError == nil {
                pendingRemoteProfileStoreError = error.localizedDescription
            }
            presentPendingRemoteProfileStoreError()
            return []
        }
    }

    private func presentPendingRemoteProfileStoreError() {
        guard !didPresentRemoteProfileStoreError,
              let message = pendingRemoteProfileStoreError,
              let window,
              window.isVisible else { return }
        didPresentRemoteProfileStoreError = true
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Could not load saved remote profiles"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window)
    }

    private func showRemoteConnectionWindow(profileID: String? = nil) {
        let profiles = loadRemoteProfiles()
        let controller = RemoteConnectionWindowController(profiles: profiles, credentialStore: remoteCredentials,
                                                          selectedProfileID: profileID,
                                                          remoteSettings: settingsCoordinator.settings.remote)
        controller.onConnect = { [weak self] profile, password in self?.connectRemote(profile, password: password) }
        controller.onDisconnect = { [weak self] in self?.disconnectRemote() }
        remoteConnectionWindowController = controller
        controller.showWindow(self)
        controller.window?.makeKeyAndOrderFront(self)
        presentPendingRemoteProfileStoreError()
    }

    private func reconnectRemote(_ profileID: String) {
        guard loadRemoteProfiles().contains(where: { $0.id == profileID }) else {
            activePane.setStatus("The saved remote profile is unavailable. Open Connect to choose another profile.")
            return
        }
        showRemoteConnectionWindow(profileID: profileID)
    }

    private func connectRemote(_ profile: RemoteConnectionProfile, password: String?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                if profile.protocolKind == .ftp, let password, !password.isEmpty {
                    try await remoteCredentials.setPassword(password, for: profile.id)
                }
                try remoteProfileStore.upsert(profile)
                let router = locationRouter()
                leftPane.router = router
                rightPane.router = router
                operationPresenter.configurePaneOperations(PaneFileOperations(remote: router.remote))
                try await router.remote.connect(profileID: profile.id)
                let location = PaneLocation.remote(profileID: profile.id, path: profile.initialPath)
                activePane.goToLocation(location)
                activePane.setStatus("Connected to \(router.displayString(for: location))")
                persistWorkspace()
            } catch {
                ApplicationLog.record("Remote connection failed.", level: .errors)
                activePane.setStatus(error.localizedDescription)
            }
        }
    }
    private func disconnectRemote() {
        guard case .remote(let profileID, _) = activePane.navigation.location else {
            activePane.setStatus("The active pane is not remote.")
            return
        }
        Task { @MainActor in
            await remoteSessions.disconnect(profileID: profileID)
            activePane.refresh()
            activePane.setStatus("Remote location disconnected.")
        }
    }
    private func showNetworkConnectionWindow() {
        guard networkConnectionWindowController == nil else { return }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Wscommander", isDirectory: true)
        let recentURL = networkRecentServersFileURL ?? support.appendingPathComponent("recent-network-servers.json")
        let controller = NetworkConnectionWindowController(
            recentStore: RecentServersStore(fileURL: recentURL),
            mountOperation: networkVolumeMountOperation
        )
        controller.onMounted = { [weak self] mountURL in
            guard let self else { return }
            activePane.goToLocation(.local(mountURL))
            activePane.setStatus("Connected to \(mountURL.absoluteString)")
            persistWorkspace()
        }
        networkConnectionWindowController = controller
        controller.present(asSheetFor: window) { [weak self, weak controller] in
            if self?.networkConnectionWindowController === controller {
                self?.networkConnectionWindowController = nil
            }
        }
    }

    private func mountedNetworkVolume(containing location: PaneLocation) -> NetworkVolumeInfo? {
        guard case .local(let url) = location else { return nil }
        let path = url.standardizedFileURL.path
        return NetworkVolumeMounter.mountedNetworkVolumes().first { volume in
            let root = volume.url.standardizedFileURL.path
            return path == root || path.hasPrefix(root == "/" ? "/" : root + "/")
        }
    }

    private func disconnectNetworkVolume() {
        guard !networkUnmountInProgress,
              let volume = mountedNetworkVolume(containing: activePane.navigation.location) else { return }
        let pane = activePane
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Disconnect Network Volume"
        alert.informativeText = "Disconnect \(volume.name) from \(volume.serverURL?.absoluteString ?? volume.url.path)?"
        alert.addButton(withTitle: "Disconnect")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self, weak pane] response in
            guard response == .alertFirstButtonReturn, let self, let pane else { return }
            self.networkUnmountInProgress = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.networkUnmountInProgress = false }
                do {
                    try await NetworkVolumeMounter().unmount(volume.url)
                    if case .local(let currentURL) = pane.navigation.location {
                        let currentPath = currentURL.standardizedFileURL.path
                        let rootPath = volume.url.standardizedFileURL.path
                        if currentPath == rootPath || currentPath.hasPrefix(rootPath == "/" ? "/" : rootPath + "/") {
                            pane.goHome()
                        }
                    }
                    pane.setStatus("Disconnected network volume \(volume.name).")
                    self.persistWorkspace()
                } catch {
                    pane.setStatus(error.localizedDescription)
                }
            }
        }
    }

    private func registerCommandHandlers() {
        let dispatcher = commandDispatcher!
        dispatcher.register("application.about") { _ in NSApplication.shared.orderFrontStandardAboutPanel(nil) }
        dispatcher.register("application.quit") { _ in NSApplication.shared.terminate(nil) }
        dispatcher.register("settings.open") { [weak self] _ in self?.showSettings() }
        dispatcher.register("commandPalette.show") { [weak self] _ in self?.showCommandPalette() }
        dispatcher.register("commandPalette.execute") { [weak self] _ in self?.commandPaletteWindowController?.runSelectedCommand() }
        dispatcher.register("commandPalette.cancel") { [weak self] _ in self?.commandPaletteWindowController?.closePalette() }
        dispatcher.register("navigation.openLocation") { [weak self] _ in self?.activePane.focusPathField() }
        dispatcher.register("navigation.openHotlist") { [weak self] _ in self?.openHotlist(nil) }
        dispatcher.register("search.find") { [weak self] _ in self?.find(nil) }
        dispatcher.register("net.connectServer") { [weak self] _ in self?.showNetworkConnectionWindow() }
        dispatcher.register("net.disconnect", handler: { [weak self] _ in self?.disconnectNetworkVolume() },
                            validator: { [weak self] in
            guard let self else { return false }
            return !networkUnmountInProgress && mountedNetworkVolume(containing: activePane.navigation.location) != nil
        })
        dispatcher.register("remote.connect") { [weak self] _ in self?.showRemoteConnectionWindow() }
        dispatcher.register("remote.connectSaved") { [weak self] _ in self?.showRemoteConnectionWindow() }
        dispatcher.register("remote.disconnect") { [weak self] _ in self?.disconnectRemote() }
        dispatcher.register("file.copy") { [weak self] _ in self?.copySelection() }
        dispatcher.register("file.move") { [weak self] _ in self?.moveSelection() }
        dispatcher.register("archive.pack") { [weak self] _ in self?.packSelection() }
        dispatcher.register("archive.unpack") { [weak self] _ in self?.unpackSelection() }
        dispatcher.register("file.rename") { [weak self] _ in self?.renameSelection() }
        dispatcher.register("file.batchRename") { [weak self] sender in self?.batchRenameSelection(sender) }
        dispatcher.register("file.undoLastBatchRename") { [weak self] _ in self?.undoLastMultiRename(nil) }
        dispatcher.register("file.inspect") { [weak self] _ in self?.inspectSelectedFile(nil) }
        dispatcher.register("file.downloadNow") { [weak self] _ in self?.downloadSelectedUbiquitousItems() }
        dispatcher.register("file.removeDownload") { [weak self] _ in self?.removeSelectedUbiquitousDownloads() }
        dispatcher.register("file.createFolder") { [weak self] _ in self?.createFolder() }
        dispatcher.register("file.trash") { [weak self] _ in self?.trashSelection() }
        dispatcher.register("file.edit") { [weak self] _ in self?.editSelectedFile(nil) }
        dispatcher.register("file.newTextFile") { [weak self] _ in self?.createTextFile(nil) }
        dispatcher.register("file.revealFinder") { [weak self] _ in self?.revealInFinder(nil) }
        dispatcher.register("file.openTerminal") { [weak self] _ in self?.openInTerminal(nil) }
        dispatcher.register("lister.close", handler: { [weak self] _ in self?.fileInspectorWindowController?.closeInspector() },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("lister.nextFile", handler: { [weak self] _ in self?.fileInspectorWindowController?.moveToNextFile() },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("lister.previousFile", handler: { [weak self] _ in self?.fileInspectorWindowController?.moveToPreviousFile() },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("lister.toggleWrap", handler: { [weak self] _ in self?.fileInspectorWindowController?.toggleInspectorWordWrap() },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("lister.find", handler: { [weak self] _ in self?.fileInspectorWindowController?.showInspectorFind() },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("lister.findNext", handler: { [weak self] _ in self?.fileInspectorWindowController?.findNextInInspector() },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("lister.findPrevious", handler: { [weak self] _ in self?.fileInspectorWindowController?.findNextInInspector(backwards: true) },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("lister.goToOffset", handler: { [weak self] _ in self?.fileInspectorWindowController?.showInspectorGoToOffset() },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("lister.pageDown", handler: { [weak self] _ in self?.fileInspectorWindowController?.loadNextInspectorPage() },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("lister.pageUp", handler: { [weak self] _ in self?.fileInspectorWindowController?.loadPreviousInspectorPage() },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("lister.modeText", handler: { [weak self] _ in self?.fileInspectorWindowController?.setInspectorMode(0) },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("lister.modeHex", handler: { [weak self] _ in self?.fileInspectorWindowController?.setInspectorMode(1) },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("lister.modeImage", handler: { [weak self] _ in self?.fileInspectorWindowController?.setInspectorMode(2) },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("lister.modePreview", handler: { [weak self] _ in self?.fileInspectorWindowController?.setInspectorMode(3) },
                            validator: { [weak self] in self?.fileInspectorWindowController != nil })
        dispatcher.register("lister.imageActualSize", handler: { [weak self] _ in self?.fileInspectorWindowController?.showImageActualSize() },
                            validator: { [weak self] in self?.fileInspectorWindowController?.isImageMode == true })
        dispatcher.register("lister.imageFit", handler: { [weak self] _ in self?.fileInspectorWindowController?.fitInspectorImage() },
                            validator: { [weak self] in self?.fileInspectorWindowController?.isImageMode == true })
        dispatcher.register("lister.imageZoomIn", handler: { [weak self] _ in self?.fileInspectorWindowController?.zoomInspectorImage(by: 0.1) },
                            validator: { [weak self] in self?.fileInspectorWindowController?.isImageMode == true })
        dispatcher.register("lister.imageZoomOut", handler: { [weak self] _ in self?.fileInspectorWindowController?.zoomInspectorImage(by: -0.1) },
                            validator: { [weak self] in self?.fileInspectorWindowController?.isImageMode == true })
        dispatcher.register("lister.fontIncrease", handler: { [weak self] _ in self?.fileInspectorWindowController?.changeInspectorFontSize(by: 1) },
                            validator: { [weak self] in self?.fileInspectorWindowController?.canAdjustInspectorFont == true })
        dispatcher.register("lister.fontDecrease", handler: { [weak self] _ in self?.fileInspectorWindowController?.changeInspectorFontSize(by: -1) },
                            validator: { [weak self] in self?.fileInspectorWindowController?.canAdjustInspectorFont == true })
        dispatcher.register("file.share") { [weak self] _ in self?.shareSelection(nil) }
        dispatcher.register("pane.newTab") { [weak self] _ in self?.createPaneTab(nil) }
        dispatcher.register("pane.closeTab") { [weak self] _ in self?.closeActiveTab(nil) }
        dispatcher.register("window.close") { [weak self] _ in self?.window.performClose(nil) }
        dispatcher.register("commandLine.historyPrevious") { [weak self] _ in self?.commandLineBar.goToPreviousCommand() }
        dispatcher.register("commandLine.historyNext") { [weak self] _ in self?.commandLineBar.goToNextCommand() }
        dispatcher.register("commandLine.execute") { [weak self] _ in self?.commandLineBar.executeCommandLine() }
        dispatcher.register("commandLine.cancel") { [weak self] _ in self?.commandLineBar.cancelCommandLine() }
        dispatcher.register("commandLine.insertCurrentName") { [weak self] _ in self?.commandLineBar.insertCurrentFileName() }
        dispatcher.register("commandLine.insertCurrentPath") { [weak self] _ in self?.commandLineBar.insertCurrentFilePath() }
        dispatcher.register("directoryChooser.choose") { sender in
            (sender as? DirectoryChooserCommandTarget)?.chooseDirectory()
        }
        dispatcher.register("directoryChooser.cancel") { sender in
            (sender as? DirectoryChooserCommandTarget)?.cancelDirectoryChoice()
        }
        dispatcher.register("userCommandEditor.save") { sender in
            (sender as? UserCommandDialogCommandTarget)?.saveUserCommand()
        }
        dispatcher.register("userCommandEditor.cancel") { sender in
            (sender as? UserCommandDialogCommandTarget)?.cancelUserCommand()
        }
        dispatcher.register("edit.undo") { sender in _ = NSApplication.shared.sendAction(NSSelectorFromString("undo:"), to: nil, from: sender) }
        dispatcher.register("edit.redo") { sender in _ = NSApplication.shared.sendAction(NSSelectorFromString("redo:"), to: nil, from: sender) }
        dispatcher.register("file.cutClipboard") { [weak self] _ in if let self { self.writeClipboard(from: self.activePane, cutting: true) } }
        dispatcher.register("file.copyClipboard") { [weak self] _ in if let self { self.writeClipboard(from: self.activePane, cutting: false) } }
        dispatcher.register("file.pasteClipboard") { [weak self] _ in if let self { self.pasteClipboard(into: self.activePane, forceMove: false) } }
        dispatcher.register("file.pasteMove") { [weak self] _ in if let self { self.pasteClipboard(into: self.activePane, forceMove: true) } }
        dispatcher.register("pane.selectAll") { [weak self] _ in self?.activePane.selectAllVisibleEntries() }
        dispatcher.register("pane.selectGroup") { [weak self] _ in self?.promptForGroupSelection(selecting: true) }
        dispatcher.register("pane.unselectGroup") { [weak self] _ in self?.promptForGroupSelection(selecting: false) }
        dispatcher.register("navigation.back") { [weak self] _ in self?.goBack(nil) }
        dispatcher.register("navigation.forward") { [weak self] _ in self?.goForward(nil) }
        dispatcher.register("navigation.goParent") { [weak self] _ in self?.goUp(nil) }
        dispatcher.register("navigation.goHome") { [weak self] _ in self?.goHome(nil) }
        dispatcher.register("navigation.refresh") { [weak self] _ in self?.activePane.refresh() }
        dispatcher.register("pane.swap") { [weak self] _ in
            guard let self else { return }
            self.leftPane.exchangeContents(with: self.rightPane)
            self.persistWorkspace()
            self.refreshAdvancedBars()
            self.refreshCommandSurfaces()
            self.scheduleQuickViewUpdate()
        }
        dispatcher.register("pane.targetEqualsSource") { [weak self] _ in self?.targetSource(nil) }
        dispatcher.register("pane.nextTab") { [weak self] _ in self?.goToNextTab(nil) }
        dispatcher.register("pane.previousTab") { [weak self] _ in self?.goToPreviousTab(nil) }
        dispatcher.register("pane.openDirectoryInNewTab") { [weak self] _ in self?.activePane.openUnderCursorInNewTab(inOtherPane: false) }
        dispatcher.register("pane.openDirectoryInOtherPaneTab") { [weak self] _ in self?.activePane.openUnderCursorInNewTab(inOtherPane: true) }
        dispatcher.register("pane.switch") { [weak self] _ in self?.switchPane() }
        dispatcher.register("pane.open") { [weak self] _ in self?.activePane.openSelectedEntry() }
        dispatcher.register("pane.cursorLeft", handler: { [weak self] sender in self?.moveBriefCursor(.left, sender: sender) },
                            validator: { [weak self] in self?.activePane.canUseBriefNavigation == true })
        dispatcher.register("pane.cursorRight", handler: { [weak self] sender in self?.moveBriefCursor(.right, sender: sender) },
                            validator: { [weak self] in self?.activePane.canUseBriefNavigation == true })
        dispatcher.register("pane.cursorUp", handler: { [weak self] sender in self?.moveBriefCursor(.up, sender: sender) },
                            validator: { [weak self] in self?.activePane.canUseBriefNavigation == true })
        dispatcher.register("pane.cursorDown", handler: { [weak self] sender in self?.moveBriefCursor(.down, sender: sender) },
                            validator: { [weak self] in self?.activePane.canUseBriefNavigation == true })
        dispatcher.register("pane.markCurrent") { [weak self] _ in self?.activePane.toggleCurrentMarkAndAdvance() }
        dispatcher.register("pane.invertSelection") { [weak self] _ in self?.activePane.invertSelection() }
        dispatcher.register("view.cancelBranchListing", handler: { [weak self] _ in _ = self?.activePane.cancelBranchListing() },
                            validator: { [weak self] in self?.activePane.canCancelBranchListing == true })
        dispatcher.register("view.toggleHiddenFiles") { [weak self] sender in
            guard let self else { return }
            self.setHiddenFiles(!self.showHiddenFiles, sender: sender)
        }
        dispatcher.register("view.toggleDirectoryTree") { [weak self] sender in
            guard let self else { return }
            self.toggleTreePanel(sender)
            self.refreshCommandSurfaces()
        }
        dispatcher.register("view.toggleCommandOutput") { [weak self] sender in self?.toggleCommandOutput(sender) }
        dispatcher.register("view.chooseDirectoryFromTree") { [weak self] sender in self?.chooseDirectoryFromTree(sender) }
        dispatcher.register("view.toggleUserCommandBar") { [weak self] sender in
            guard let self else { return }
            self.toggleUserCommandBar(sender)
            self.refreshCommandSurfaces()
        }
        dispatcher.register("view.modeFull") { [weak self] _ in self?.setPaneViewMode(.full) }
        dispatcher.register("view.modeBrief") { [weak self] _ in self?.setPaneViewMode(.brief) }
        dispatcher.register("view.modeThumbnails") { [weak self] _ in self?.setPaneViewMode(.thumbnails) }
        dispatcher.register("view.branch") { [weak self] sender in
            guard let self else { return }
            self.toggleBranchView(sender)
            self.refreshCommandSurfaces()
        }
        dispatcher.register("view.branchSelectedDirectories") { [weak self] sender in
            guard let self else { return }
            self.toggleSelectedBranchView(sender)
            self.refreshCommandSurfaces()
        }
        dispatcher.register("view.quickLook") { [weak self] _ in self?.activePane.toggleQuickLook() }
        dispatcher.register("view.quickViewPane") { [weak self] sender in
            guard let self else { return }
            self.toggleQuickViewPane(sender)
            self.refreshCommandSurfaces()
        }
        dispatcher.register("view.sortAscending") { [weak self] _ in self?.sortAscending(nil) }
        dispatcher.register("view.sortDescending") { [weak self] _ in self?.sortDescending(nil) }
        dispatcher.register("mark.compareDirectories") { [weak self] sender in self?.compareDirectories(sender) }
        dispatcher.register("mark.showOnlySelected") { [weak self] sender in
            guard let self else { return }
            self.toggleShowOnlySelected(sender)
            self.refreshCommandSurfaces()
        }
        dispatcher.register("mark.restoreView") { [weak self] sender in
            guard let self else { return }
            self.restoreSelectedView(sender)
            self.refreshCommandSurfaces()
        }
        dispatcher.register("window.showOperations") { [weak self] _ in self?.toggleOperations(nil) }
        dispatcher.register("navigation.hotlistEntry") { [weak self] payload in
            guard let self, let path = payload as? String else { return }
            self.activePane.goToLocation(.local(URL(fileURLWithPath: path, isDirectory: true)))
        }
        dispatcher.register("navigation.hotlistAddCurrent") { [weak self] _ in self?.hotlistMenuController.addCurrentDirectory() }
        dispatcher.register("navigation.hotlistConfigure") { [weak self] _ in self?.hotlistMenuController.configure() }
        utilityMenuController = CommanderUtilityMenus.registerCommands(
            on: dispatcher,
            activePane: { [unowned self] in self.activePane },
            otherPane: { [unowned self] in self.otherPane },
            leftPane: { [unowned self] in self.leftPane },
            rightPane: { [unowned self] in self.rightPane },
            trashURLs: { [unowned self] urls, afterRefresh in
                self.run(.trash(sources: urls), afterRefresh: afterRefresh)
            },
            applicationLauncher: applicationLauncher
        )
    }
    private func showSettings() {
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController(settings: settingsCoordinator,
                                                                registry: commandRegistry)
        }
        settingsWindowController?.showWindow(self)
        settingsWindowController?.window?.makeKeyAndOrderFront(self)
    }
    private func showCommandPalette() {
        if commandPaletteWindowController == nil {
            commandPaletteWindowController = CommandPaletteWindowController(registry: commandRegistry,
                                                                            dispatcher: commandDispatcher,
                                                                            settings: settingsCoordinator)
        }
        commandPaletteWindowController?.showPalette()
    }
    private func moveBriefCursor(_ direction: KeyDirection, sender: Any?) {
        guard let event = sender as? NSEvent,
              let binding = AppKitKeyBindingAdapter.binding(for: event, scope: .paneBrief) else { return }
        _ = activePane.moveBriefCursor(direction, modifiers: binding.modifiers)
    }
    private func wire(_ pane: PaneViewController, index: Int) {
        pane.onColumnsChanged = { [weak self, weak pane] columns in
            guard let self, let pane else { return }
            var updated = self.settingsCoordinator.settings
            if index == 0 { updated.panels.leftColumns = columns }
            else { updated.panels.rightColumns = columns }
            do {
                _ = try self.settingsCoordinator.replace(with: updated, changedKeys: [.panels])
            } catch {
                pane.setStatus("Could not save columns: \(error.localizedDescription)")
            }
        }
        pane.onActivate = { [weak self] in
            guard let self, self.activePaneIndex != index else { return }
            self.setActivePane(index)
        }
        pane.onRouteCommand = { [weak self, weak pane] event in
            guard let self, let pane else { return false }
            return self.commandDispatcher.route(event, scope: pane.commandBindingScope)
        }
        pane.onViewModeChanged = { [weak self] in self?.syncPaneViewModeToolbar() }
        pane.onCursorChanged = { [weak self] in
            self?.refreshCommandSurfaces()
            self?.scheduleQuickViewUpdate()
        }
        pane.onNavigationChanged = { [weak self] in
            guard let self else { return }
            self.persistWorkspace()
            self.refreshAdvancedBars()
            self.refreshCommandSurfaces()
            self.scheduleQuickViewUpdate()
        }
        pane.onReconnectRemote = { [weak self] profileID in self?.reconnectRemote(profileID) }
        pane.onDropEntries = { [weak self, weak pane] references, destination, move in
            guard let self, let pane else { return }
            pane.onActivate?()
            self.enqueueDrop(references, to: destination, move: move, pane: pane)
        }
        pane.onOpenInNewTab = { [weak self, weak pane] location, other in
            guard let self, let pane else { return }
            (other ? self.otherPane : pane).createTab(at: location)
        }
        pane.onCreateFilePromise = { [weak self, weak pane] reference, name, isDirectory in
            guard let self, let pane else { return nil }
            return self.makeFilePromise(reference: reference, name: name, isDirectory: isDirectory, pane: pane)
        }
    }
    @objc private func openRemoteConnection(_ sender: Any?) { showRemoteConnectionWindow() }
    @objc private func disconnectRemoteCommand(_ sender: Any?) { disconnectRemote() }

    private func setActivePane(_ index: Int) {
        if quickViewController != nil, quickViewActivePaneIndex != index { restoreQuickViewPane() }
        let tree = treePanelController
        if treePanelItem != nil { removeTreePanel() }
        activePaneIndex = index
        syncPaneViewModeToolbar()
        leftPane?.setActive(index == 0)
        rightPane?.setActive(index == 1)
        refreshAdvancedBars()
        if tree != nil, case .local = activePane.navigation.location {
            insertTreePanel()
            NSApplication.shared.mainMenu?.items.compactMap(\.submenu).first(where: { $0.title == "View" })?
                .item(withTitle: "Toggle Directory Tree")?.state = .on
        }
        updateKeyboardFocusCycle()
        refreshCommandSurfaces()
    }
    private func switchPane() {
        setActivePane(activePaneIndex == 0 ? 1 : 0)
        activePane.focusTable()
    }
    private func refreshAdvancedBars() {
        let location = activePane.navigation.location
        let prompt = activePane.router.displayString(for: location) + " ›"
        if case .local(let url) = location {
            commandLineBar.setCurrentDirectory(url)
            commandLineBar.setPrompt(prompt)
            treePanelController?.reveal(url)
        } else {
            let reason: String
            if case .archive = location { reason = "Shell commands are unavailable in ZIP archives; use cd to navigate." }
            else { reason = "Shell commands are unavailable for remote locations; use cd to navigate." }
            commandLineBar.setPrompt(prompt, shellUnavailableMessage: reason)
            removeTreePanel()
        }
    }

    @objc private func openHotlist(_ sender: Any?) {
        guard let content = window.contentView else { return }
        hotlistMenuController.makeMenu(dispatcher: commandDispatcher).popUp(positioning: nil, at: NSPoint(x: content.bounds.midX, y: content.bounds.midY), in: content)
    }
    @objc private func toggleTreePanel(_ sender: Any?) {
        guard case .local(let location) = activePane.navigation.location else {
            activePane.setStatus("The directory tree is available only for local locations.")
            return
        }
        if treePanelItem != nil {
            removeTreePanel()
            treePanelController = nil
            (sender as? NSMenuItem)?.state = .off
            return
        }
        if window.frame.width < 900 {
            treePanelController = nil
            (sender as? NSMenuItem)?.state = .off
            activePane.setStatus("Widen the window to at least 900 points to show the directory tree.")
            return
        }
        do {
            if treePanelController == nil {
                let tree = try DirectoryTreeViewController(root: URL(fileURLWithPath: "/", isDirectory: true))
                tree.onSelectDirectory = { [weak self] url in
                    guard let self, self.activePane.navigation.location != .local(url) else { return }
                    self.activePane.goToLocation(.local(url))
                }
                treePanelController = tree
            }
            insertTreePanel()
            (sender as? NSMenuItem)?.state = .on
            treePanelController?.reveal(location)
            schedulePersistence()
        } catch {
            activePane.setStatus("Could not open directory tree: \(error.localizedDescription)")
        }
    }
    @objc private func chooseDirectoryFromTree(_ sender: Any?) {
        guard case .local(let location) = activePane.navigation.location else {
            activePane.setStatus("Choose Directory from Tree is available only for local locations.")
            return
        }
        guard let tree = treePanelController ?? (try? DirectoryTreeViewController(root: URL(fileURLWithPath: "/", isDirectory: true))) else {
            activePane.setStatus("Could not open directory tree.")
            return
        }
        treeChooserSource = tree
        tree.presentDirectoryChooser(from: window, commandDispatcher: commandDispatcher, revealing: location) { [weak self] url in
            guard let self else { return }
            self.treeChooserSource = nil
            if let url { self.activePane.goToLocation(.local(url)) }
        }
    }
    private func insertTreePanel() {
        guard let treePanelController, treePanelItem == nil, window.frame.width >= 900 else { return }
        let item = NSSplitViewItem(viewController: treePanelController)
        item.minimumThickness = 190
        let splitView = splitController.splitView
        let maximumTreeWidth = min(260, max(190, splitView.bounds.width - 568))
        item.maximumThickness = maximumTreeWidth
        let savedWidth = UserDefaults.standard.double(forKey: "WscommanderTreePanelWidth")
        splitController.insertSplitViewItem(item, at: 0)
        treePanelItem = item
        splitController.view.layoutSubtreeIfNeeded()
        if splitView.bounds.width > 0 {
            let requestedWidth = CGFloat(savedWidth >= 190 ? min(savedWidth, Double(maximumTreeWidth)) : min(210, Double(maximumTreeWidth)))
            splitView.setPosition(requestedWidth, ofDividerAt: 0)
            splitController.view.layoutSubtreeIfNeeded()
            let actualWidth = treePanelController.view.frame.width
            if abs(actualWidth - requestedWidth) > 0.5 {
                splitView.setPosition(max(190, requestedWidth - (actualWidth - requestedWidth)), ofDividerAt: 0)
            }
        }
        centerPaneSplit()
    }
    private func removeTreePanel() {
        persistTreePanelWidth()
        if let treePanelItem { splitController.removeSplitViewItem(treePanelItem) }
        treePanelItem = nil
        splitController.view.layoutSubtreeIfNeeded()
        centerPaneSplit()
        NSApplication.shared.mainMenu?.items.compactMap(\.submenu).first(where: { $0.title == "View" })?
            .item(withTitle: "Toggle Directory Tree")?.state = .off
        schedulePersistence()
    }
    private func persistTreePanelWidth() {
        guard let item = treePanelItem else { return }
        let width = item.viewController.view.frame.width
        if width >= 190 { UserDefaults.standard.set(width, forKey: "WscommanderTreePanelWidth") }
    }
    @objc private func toggleCommandOutput(_ sender: Any?) {
        let show = !commandLineBar.isOutputDrawerVisible
        commandLineBar.setOutputDrawerVisible(show)
        (sender as? NSMenuItem)?.state = commandLineBar.isOutputDrawerVisible ? .on : .off
    }
    private func updateKeyboardFocusCycle() {
        guard window != nil, leftPane != nil else { return }
        leftPane.view.nextKeyView = commandLineBar.focusField
        leftPane.setTableNextFocusView(commandLineBar.focusField)
        rightPane.setTableNextFocusView(commandLineBar.focusField)
        rightPane.view.nextKeyView = commandLineBar.focusField
        commandLineBar.focusField.nextKeyView = activePane.view
    }
    @objc private func toggleUserCommandBar(_ sender: Any?) {
        let visible = userCommandBar.view.isHidden
        workspaceController.setButtonBarVisible(visible)
        UserDefaults.standard.set(visible, forKey: "WscommanderShowUserCommandBar")
        (sender as? NSMenuItem)?.state = visible ? .on : .off
    }

    private func openCommandLineItem(_ url: URL) {
        var isDirectory = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            activePane.setStatus("Command target no longer exists: \(url.path)")
            return
        }
        if isDirectory.boolValue { activePane.goToLocation(.local(url)) }
        else if url.pathExtension.lowercased() == "zip" { activePane.goToLocation(.archive(archiveURL: url, innerPath: "")) }
        else { _ = applicationLauncher.open(url) }
    }

    private func handleNonLocalCommand(_ command: String) -> Bool {
        let start = activePane.navigation.location
        guard case .local = start else {
            let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed == "cd" || trimmed.hasPrefix("cd ") else {
                commandLineBar.setCommandStatus("Shell commands are unavailable for this location.")
                return true
            }
            let argument = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !argument.isEmpty else {
                commandLineBar.setCommandStatus("Enter a directory name after cd.")
                return true
            }
            let pane = activePane
            let router = pane.router
            Task { @MainActor [weak self] in
                do {
                    var location = start
                    if argument.hasPrefix("/") {
                        switch start {
                        case .archive(let archiveURL, _): location = .archive(archiveURL: archiveURL, innerPath: "")
                        case .remote(let profileID, _): location = .remote(profileID: profileID, path: "/")
                        case .local: break
                        }
                    }
                    for component in argument.split(separator: "/", omittingEmptySubsequences: true).map(String.init) {
                        if component == "." { continue }
                        if component == ".." {
                            if let parent = router.parent(of: location) { location = parent }
                            continue
                        }
                        let listing = try await router.list(location)
                        guard let directory = listing.entries.first(where: { $0.name == component && $0.kind == .directory }),
                              let next = router.childLocation(for: directory, in: location) else {
                            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "No directory named \(component)."])
                        }
                        location = next
                    }
                    guard let self, self.activePane === pane, pane.navigation.location == start else { return }
                    pane.goToLocation(location)
                } catch {
                    self?.commandLineBar.setCommandStatus("cd failed: \(error.localizedDescription)")
                }
            }
            return true
        }
        return false
    }

    func userCommandParameters() -> UserCommandParameters? {
        guard case .local(let source) = activePane.navigation.location else { return nil }
        let target: String?
        if case .local(let url) = otherPane.navigation.location { target = url.path }
        else { target = nil }
        let selection = activePane.selectedEntries
        let paths = activePane.localURLs(for: selection)
        guard paths.count == selection.count else { return nil }
        return UserCommandParameters(sourcePath: source.path, targetPath: target,
                                    currentFileName: selection.first?.name,
                                    selectedNames: selection.map(\.name), selectedPaths: paths.map(\.path))
    }

    private func runInternalUserCommand(_ identifier: String) {
        guard commandDispatcher.invoke(identifier) else {
            activePane.setStatus("Unknown or unavailable internal command: \(identifier)")
            return
        }
    }
    private func makeFunctionBar() -> NSStackView {
        let bar = NSStackView()
        functionBarView = bar
        bar.setAccessibilityIdentifier("commander-function-key-bar")
        bar.orientation = .horizontal
        bar.distribution = .fillEqually
        bar.spacing = 8
        for id in BuiltInCommands.functionBarOrder {
            guard let definition = commandRegistry.command(id: id),
                  let identifier = definition.functionBarIdentifier else {
                preconditionFailure("Function bar command metadata is incomplete for \(id.rawValue)")
            }
            let title = String(localized: String.LocalizationValue(definition.titleKey))
            let label = commandMenuBuilder.functionKeyLabel(for: id, fallback: title)
            let button = NSButton(title: label, target: commandDispatcher,
                                  action: #selector(CommandDispatcher.dispatchCommand(_:)))
            button.identifier = NSUserInterfaceItemIdentifier(id.rawValue)
            button.bezelStyle = .rounded
            button.setAccessibilityIdentifier("commander-\(identifier)-button")
            button.setAccessibilityLabel(button.title)
            button.toolTip = commandMenuBuilder.menuTooltip(for: id, title: title)
            button.isEnabled = commandDispatcher.isAvailable(id)
            bar.addArrangedSubview(button)
        }
        return bar
    }
    @objc private func targetSource(_ sender: Any?) {
        otherPane.goToLocation(activePane.navigation.location)
    }
    @objc private func createPaneTab(_ sender: Any?) { activePane.createTab() }
    @objc private func closeActiveTab(_ sender: Any?) { activePane.closeTab() }
    @objc private func goToNextTab(_ sender: Any?) { activePane.selectNextTab() }
    @objc private func goToPreviousTab(_ sender: Any?) { activePane.selectPreviousTab() }
    @objc private func toggleOperations(_ sender: Any?) { operationPresenter.toggleOperations(in: window) }

    @objc private func goUp(_ sender: Any?) { activePane.goUp() }
    @objc private func goHome(_ sender: Any?) { activePane.goHome() }
    @objc private func goBack(_ sender: Any?) { activePane.goBack() }
    @objc private func goForward(_ sender: Any?) { activePane.goForward() }
    @objc private func openLocation(_ sender: Any?) { activePane.focusPathField() }
    @objc private func find(_ sender: Any?) {
        guard case .local(let root) = activePane.navigation.location else {
            activePane.setStatus("Find Files is available only for local locations.")
            return
        }
        let selectedDirectories = activePane.selectedEntries.filter(\.isDirectory)
        let selectedRoots = activePane.localURLs(for: selectedDirectories)
        if let searchWindowController {
            searchWindowController.setRoot(root)
            searchWindowController.setSelectedRoots(selectedRoots)
            searchWindowController.showWindow(self)
        } else {
            let controller = SearchWindowController(root: root, commandDispatcher: commandDispatcher)
            controller.revealHandler = { [weak self] fileURL in
                self?.activePane.reveal(fileURL)
            }
            controller.setSelectedRoots(selectedRoots)
            searchWindowController = controller
            controller.showWindow(self)
        }
    }
    @objc private func refresh(_ sender: Any?) { activePane.refresh() }
    @objc private func copySelection(_ sender: Any? = nil) { copySelection() }
    @objc private func moveSelection(_ sender: Any? = nil) { moveSelection() }
    @objc private func renameSelection(_ sender: Any? = nil) { renameSelection() }
    @objc private func createFolder(_ sender: Any? = nil) { createFolder() }
    @objc private func trashSelection(_ sender: Any? = nil) { trashSelection() }
    @objc private func batchRenameSelection(_ sender: Any?) {
        let selected = activePane.selectedEntries
        let selection = activePane.localURLs(for: selected)
        guard !selection.isEmpty, selection.count == selected.count else {
            activePane.setStatus("Batch Rename is available only for selected local files.")
            return
        }
        if let controller = batchRenameWindowController {
            if !controller.isRunning { controller.updateSelection(selection) }
            controller.showWindow(self)
            controller.window?.makeKeyAndOrderFront(self)
            return
        }
        let controller = BatchRenameWindowController(selection: selection)
        controller.onDidApply = { [weak self] in
            self?.leftPane.refresh()
            self?.rightPane.refresh()
        }
        batchRenameWindowController = controller
        controller.showWindow(self)
    }
    @objc private func undoLastMultiRename(_ sender: Any?) {
        do {
            let report = try BatchRenameWindowController.undoLast()
            let restored = report.execution?.items.filter { $0.outcome == .completed }.count ?? 0
            let itemIssues = report.execution?.validationIssues.map(\.message) ?? []
            let conflicts = report.conflicts.map { "\($0.entry.newName): \($0.reason)" } + itemIssues
            activePane.setStatus("Undo restored \(restored) item(s)." + (conflicts.isEmpty ? "" : " Conflicts: " + conflicts.joined(separator: "  ")))
            if restored > 0 {
                leftPane.refresh()
                rightPane.refresh()
            }
        } catch {
            activePane.setStatus("Could not undo the last multi-rename: \(error.localizedDescription)")
        }
    }
    @objc private func inspectSelectedFile(_ sender: Any?) {
        let selected = activePane.selectedEntries
        guard selected.count == 1, let entry = selected.first, !entry.isDirectory else {
            activePane.setStatus("Select one file to inspect.")
            return
        }
        let viewerSettings = settingsCoordinator.settings.viewerEditorTerminal
        if viewerSettings.inspectorBehavior == .externalApplication {
            guard let url = activePane.localURLs(for: [entry]).first else {
                activePane.setStatus("External viewers are available only for local files. Select Internal Lister to inspect archive or remote entries.")
                return
            }
            guard let bundleID = viewerSettings.externalViewerBundleIdentifier,
                  let applicationURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
                activePane.setStatus("Choose an installed external viewer bundle ID in Settings.")
                return
            }
            applicationLauncher.open([url], withApplicationAt: applicationURL) { [weak self] error in
                guard let error else { return }
                Task { @MainActor [weak self] in self?.activePane.setStatus("Could not open external viewer: \(error.localizedDescription)") }
            }
            return
        }
        if let local = activePane.localURLs(for: [entry]).first {
            presentInspector(for: local, orderedFileURLs: activePane.orderedFileURLs)
            return
        }
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("wscommander-inspect-\(UUID().uuidString)", isDirectory: true)
        do { try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false) }
        catch { activePane.setStatus("Could not prepare inspection: \(error.localizedDescription)"); return }
        run(PaneOperation.copy([entry.reference], to: .local(staging))) { [weak self] report in
            guard let self else { try? FileManager.default.removeItem(at: staging); return }
            guard report.succeeded else { try? FileManager.default.removeItem(at: staging); return }
            let materializedPath: String
            switch entry.reference {
            case .archive(_, let path): materializedPath = path
            case .remote(_, let path): materializedPath = (path as NSString).lastPathComponent
            case .local(let url): materializedPath = url.lastPathComponent
            }
            self.inspectorStagingRoots.insert(staging)
            let materialized = staging.appendingPathComponent(materializedPath)
            self.presentInspector(for: materialized, orderedFileURLs: [materialized])
        }
    }
    private func presentInspector(for url: URL, orderedFileURLs: [URL]) {
        let controller: FileInspectorWindowController
        if let existing = fileInspectorWindowController {
            controller = existing
            controller.inspect(url, orderedFileURLs: orderedFileURLs)
        } else {
            controller = FileInspectorWindowController(url: url, orderedFileURLs: orderedFileURLs,
                                                       commandDispatcher: commandDispatcher)
            fileInspectorWindowController = controller
        }
        controller.onWillClose = { [weak self] in
            guard let self else { return }
            for root in inspectorStagingRoots { try? FileManager.default.removeItem(at: root) }
            inspectorStagingRoots.removeAll()
        }
        controller.showWindow(self)
        controller.window?.makeKeyAndOrderFront(self)
    }
    @objc private func editSelectedFile(_ sender: Any?) {
        guard let entry = activePane.selectedEntries.first, !entry.isDirectory,
              let url = activePane.localURLs(for: [entry]).first else {
            activePane.setStatus("Edit is available only for local text files.")
            return
        }
        let type = UTType(filenameExtension: url.pathExtension)
        guard type?.conforms(to: .text) == true else {
            activePane.setStatus("The selected file is not recognized as plain text.")
            return
        }
        if let bundleID = settingsCoordinator.settings.viewerEditorTerminal.editorBundleIdentifier {
            guard let applicationURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
                activePane.setStatus("The configured editor application is not installed.")
                return
            }
            applicationLauncher.open([url], withApplicationAt: applicationURL) { [weak self] error in
                guard let error else { return }
                Task { @MainActor [weak self] in self?.activePane.setStatus("Could not open editor: \(error.localizedDescription)") }
            }
        } else {
            _ = applicationLauncher.open(url)
        }
    }

    @objc private func createTextFile(_ sender: Any?) {
        promptForName(title: "New Text File", message: "Enter a file name.", initialValue: "New Text File.txt") { [weak self] value in
            guard let self, let name = self.validName(value, in: self.activePane) else { return }
            guard case .local(let directory) = self.activePane.navigation.location else {
                self.activePane.setStatus("New text files can only be created in local folders.")
                return
            }
            let url = directory.appendingPathComponent(name)
            let descriptor = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL, mode_t(S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH))
            guard descriptor >= 0 else {
                self.activePane.setStatus("Could not create \(name); an item with that name may already exist.")
                return
            }
            guard Darwin.close(descriptor) == 0 else {
                self.activePane.setStatus("Could not finish creating \(name).")
                return
            }
            self.activePane.refresh()
            if UTType(filenameExtension: url.pathExtension)?.conforms(to: .text) == true { _ = self.applicationLauncher.open(url) }
            else { self.activePane.setStatus("Created \(name); choose a text-file extension to edit it.") }
        }
    }

    @objc private func toggleBranchView(_ sender: Any?) { activePane.toggleBranchView(selectedOnly: false) }
    @objc private func toggleSelectedBranchView(_ sender: Any?) { activePane.toggleBranchView(selectedOnly: true) }
    @objc private func toggleQuickViewPane(_ sender: Any?) {
        if quickViewController != nil {
            restoreQuickViewPane()
            return
        }
        let inactivePane = activePaneIndex == 0 ? rightPane! : leftPane!
        guard let index = splitController.splitViewItems.firstIndex(where: { $0.viewController === inactivePane }) else { return }
        let originalItem = splitController.splitViewItems[index]
        let previewController = QuickViewPaneViewController()
        let previewItem = NSSplitViewItem(viewController: previewController)
        previewItem.minimumThickness = 280
        quickViewItemIndex = index
        quickViewReplacedItem = originalItem
        quickViewController = previewController
        quickViewItem = previewItem
        quickViewActivePaneIndex = activePaneIndex
        splitController.removeSplitViewItem(originalItem)
        splitController.insertSplitViewItem(previewItem, at: min(index, splitController.splitViewItems.count))
        splitController.view.layoutSubtreeIfNeeded()
        scheduleQuickViewUpdate()
    }
    private func restoreQuickViewPane() {
        quickViewUpdateWork?.cancel()
        quickViewUpdateWork = nil
        guard let previewItem = quickViewItem,
              let originalItem = quickViewReplacedItem,
              let index = quickViewItemIndex else { return }
        if splitController.splitViewItems.contains(previewItem) {
            splitController.removeSplitViewItem(previewItem)
        }
        splitController.insertSplitViewItem(originalItem, at: min(index, splitController.splitViewItems.count))
        quickViewController?.clear()
        quickViewController = nil
        quickViewItem = nil
        quickViewReplacedItem = nil
        quickViewItemIndex = nil
        quickViewActivePaneIndex = nil
        splitController.view.layoutSubtreeIfNeeded()
    }
    private func scheduleQuickViewUpdate() {
        guard quickViewController != nil else { return }
        quickViewUpdateWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let quickView = self.quickViewController else { return }
            quickView.show(self.activePane.cursorEntry)
        }
        quickViewUpdateWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    @objc private func revealInFinder(_ sender: Any?) {
        let selected = activePane.localURLs(for: activePane.selectedEntries)
        let urls: [URL]
        if selected.count == activePane.selectedEntries.count && !selected.isEmpty { urls = selected }
        else if case .local(let url) = activePane.navigation.location { urls = [url] }
        else { activePane.setStatus("Finder reveal is available only for local locations."); return }
        applicationLauncher.revealInFinder(urls)
    }

    @objc private func openInTerminal(_ sender: Any?) {
        guard case .local(let location) = activePane.terminalLocation else {
            activePane.setStatus("Terminal is available only for local locations.")
            return
        }
        let bundleID = settingsCoordinator.settings.viewerEditorTerminal.terminalBundleIdentifier
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            activePane.setStatus("The configured terminal application is not installed.")
            return
        }
        applicationLauncher.open([location], withApplicationAt: terminal) { [weak self] error in
            guard let error else { return }
            Task { @MainActor [weak self] in self?.activePane.setStatus("Could not open terminal: \(error.localizedDescription)") }
        }
    }

    @objc private func shareSelection(_ sender: Any?) { activePane.presentSharePicker() }

    private func setHiddenFiles(_ visible: Bool, sender: Any?) {
        do {
            let change = try settingsCoordinator.update(.setShowHiddenFiles(visible))
            if let item = sender as? NSMenuItem {
                item.state = change.settings.general.showHiddenFiles ? .on : .off
            }
        } catch {
            settingsCoordinator.onPersistenceError?(error)
        }
    }

    @objc private func sortAscending(_ sender: Any?) { setSort(.nameAscending) }
    @objc private func sortDescending(_ sender: Any?) { setSort(.nameDescending) }

    private func setSort(_ value: DirectorySort) {
        activePane.sort = value
        persistWorkspace()
    }

    private func copySelection() {
        let selected = activePane.selectedEntries
        guard !selected.isEmpty else { activePane.setStatus("Select one or more items to copy."); return }
        run(PaneOperation.copy(selected.map(\.reference), to: otherPane.navigation.location))
    }

    private func moveSelection() {
        guard activePane.currentCapabilities.contains(.write) else { activePane.setStatus("This location is read-only."); return }
        let selected = activePane.selectedEntries
        guard !selected.isEmpty else { activePane.setStatus("Select one or more items to move."); return }
        run(PaneOperation.move(selected.map(\.reference), to: otherPane.navigation.location))
    }
    private struct ClipboardPayload: Codable {
        let references: [PaneEntryReference]
        let cut: Bool
    }

    private func writeClipboard(from pane: PaneViewController, cutting: Bool) {
        let entries = pane.selectedEntries
        guard !entries.isEmpty else { pane.setStatus("Select one or more items first."); return }
        let references = entries.map(\.reference)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let customType = NSPasteboard.PasteboardType("com.wscommander.pane-entry-references")
        do {
            let data = try JSONEncoder().encode(ClipboardPayload(references: references, cut: cutting))
            let urls = entries.compactMap { entry -> NSURL? in
                guard case .local(let url) = entry.reference else { return nil }
                return url as NSURL
            }
            if !urls.isEmpty { pasteboard.writeObjects(urls) }
            pasteboard.setData(data, forType: customType)
            pasteboard.setString(entries.map(\.name).joined(separator: "\n"), forType: .string)
            clipboardCutReferences = cutting ? references : []
            [leftPane, rightPane].forEach { $0.setCutEntries(clipboardCutReferences) }
            pane.setStatus(cutting ? "Marked \(entries.count) item(s) for moving." : "Copied \(entries.count) item(s) to the clipboard.")
        } catch {
            pane.setStatus("Could not copy selection: \(error.localizedDescription)")
        }
    }

    private func pasteClipboard(into pane: PaneViewController, forceMove: Bool) {
        let pasteboard = NSPasteboard.general
        let customType = NSPasteboard.PasteboardType("com.wscommander.pane-entry-references")
        let clipboardData = pasteboard.data(forType: customType)
        var references: [PaneEntryReference] = []
        var cut = false
        if let clipboardData, let payload = try? JSONDecoder().decode(ClipboardPayload.self, from: clipboardData) {
            references = payload.references
            cut = payload.cut
        } else if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            references = urls.map(PaneEntryReference.local)
        }
        guard !references.isEmpty else { pane.setStatus("The clipboard does not contain files."); return }
        let completion: ((PaneOperationReport) -> Void)? = cut ? { [weak self] report in
            guard let self, !report.wasCancelled, !report.items.isEmpty,
                  report.items.allSatisfy({ $0.outcome == .completed }),
                  pasteboard.data(forType: customType) == clipboardData else { return }
            self.clipboardCutReferences = []
            [self.leftPane, self.rightPane].forEach { $0.clearCutEntries() }
            pasteboard.clearContents()
        } : nil
        enqueueDrop(references, to: pane.navigation.location, move: forceMove || cut, pane: pane,
                    afterCompletion: completion)
    }

    private func enqueueDrop(_ references: [PaneEntryReference], to destination: PaneLocation, move: Bool,
                             pane: PaneViewController, afterCompletion: ((PaneOperationReport) -> Void)? = nil) {
        if case .archive(let archiveURL, _) = destination,
           (try? ArchiveFormat.detect(at: archiveURL))?.isModifiable != true {
            pane.setStatus("This archive format is read-only; choose a writable archive, local, or remote destination.")
            let alert = NSAlert()
            alert.messageText = "Archive format is read-only"
            alert.informativeText = "Choose a writable archive, local, or remote destination for this transfer."
            alert.beginSheetModal(for: window, completionHandler: nil)
            return
        }
        run(move ? .move(references, to: destination) : .copy(references, to: destination)) { report in
            afterCompletion?(report)
        }
    }
    private func makeFilePromise(reference: PaneEntryReference, name: String, isDirectory: Bool,
                                 pane: PaneViewController) -> NSPasteboardWriting {
        let identifier = UUID()
        let fileType = isDirectory ? UTType.folder.identifier :
            (UTType(filenameExtension: URL(fileURLWithPath: name).pathExtension)?.identifier ?? UTType.data.identifier)
        let delegate = PaneFilePromiseDelegate(fileName: name) { [weak self, weak pane] destinationURL, completion in
            guard let self, let pane else {
                completion(NSError(domain: "WscommanderFilePromise", code: 1))
                return
            }
            let folder = destinationURL.deletingLastPathComponent()
            let operation = PaneOperation.copy([reference], to: .local(folder))
                .withSettings(self.settingsCoordinator.settings.operations)
            self.operationPresenter.run(operation, in: self.window) { report in
                self.filePromiseDelegates.removeValue(forKey: identifier)
                pane.refresh()
                let completed = !report.wasCancelled && !report.items.isEmpty
                    && report.items.allSatisfy { $0.outcome == .completed }
                completion(completed ? nil : NSError(domain: "WscommanderFilePromise", code: 2,
                                                       userInfo: [NSLocalizedDescriptionKey: "The entry could not be materialized."]))
            }
        }
        filePromiseDelegates[identifier] = delegate
        return NSFilePromiseProvider(fileType: fileType, delegate: delegate)
    }
    @objc private func copyFilesToClipboard(_ sender: Any?) { writeClipboard(from: activePane, cutting: false) }
    @objc private func cutFilesToClipboard(_ sender: Any?) { writeClipboard(from: activePane, cutting: true) }
    @objc private func pasteFilesFromClipboard(_ sender: Any?) { pasteClipboard(into: activePane, forceMove: false) }
    @objc private func pasteMoveFromClipboard(_ sender: Any?) { pasteClipboard(into: activePane, forceMove: true) }

    @objc private func openDirectoryInNewTab(_ sender: Any?) {
        activePane.openUnderCursorInNewTab(inOtherPane: false)
    }
    @objc private func openDirectoryInOtherPaneTab(_ sender: Any?) {
        activePane.openUnderCursorInNewTab(inOtherPane: true)
    }

    @objc private func toggleShowOnlySelected(_ sender: Any?) {
        let enabled = !activePane.isShowingOnlySelected
        activePane.setShowOnlySelected(enabled)
        (sender as? NSMenuItem)?.state = enabled ? .on : .off
    }
    @objc private func restoreSelectedView(_ sender: Any?) {
        activePane.setShowOnlySelected(false)
        NSApplication.shared.mainMenu?.items.compactMap(\.submenu)
            .first(where: { $0.title == "Mark" })?.item(withTitle: "Show Only Selected")?.state = .off
    }

    @objc private func compareDirectories(_ sender: Any?) {
        guard case .local(let left) = leftPane.navigation.location,
              case .local(let right) = rightPane.navigation.location else {
            activePane.setStatus("Compare Directories is available only for local directories.")
            return
        }
        let sizes = NSButton(checkboxWithTitle: "Compare file sizes", target: nil, action: nil)
        let contents = NSButton(checkboxWithTitle: "Compare file contents when sizes match", target: nil, action: nil)
        let options = NSStackView(views: [sizes, contents])
        options.orientation = .vertical
        options.alignment = .leading
        let alert = NSAlert()
        alert.messageText = "Compare Directories"
        alert.informativeText = "Mark unique and newer files in both panes. Directory contents are not traversed."
        alert.accessoryView = options
        alert.addButton(withTitle: "Compare")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            do {
                let result = try DirectorySync().compare(left: left, right: right, recursive: false,
                                                         compareContents: contents.state == .on)
                let marks = result.selectionMarks(compareSizes: sizes.state == .on,
                                                  compareContents: contents.state == .on)
                self.leftPane.markEntries(named: marks.leftNames)
                self.rightPane.markEntries(named: marks.rightNames)
                let summary = "Left: \(marks.leftNames.count) marked; Right: \(marks.rightNames.count) marked."
                self.leftPane.setStatus(summary)
                let notice = NSAlert()
                notice.messageText = "Directory comparison complete"
                notice.informativeText = summary
                notice.beginSheetModal(for: self.window)
            } catch {
                self.activePane.setStatus("Could not compare directories: \(error.localizedDescription)")
            }
        }
    }


    private func packSelection() {
        let entries = activePane.selectedEntries
        guard !entries.isEmpty else {
            activePane.setStatus("Select one or more items to pack.")
            return
        }
        let sources = entries.compactMap { entry -> PaneEntryReference? in
            guard case .local = entry.reference else { return nil }
            return entry.reference
        }
        guard sources.count == entries.count else {
            activePane.setStatus("Pack is currently available for local selections.")
            return
        }
        Task { [weak self] in
            let formats = await Task.detached(priority: .utility) {
                BsdtarCapabilityProbe.writableFormats
            }.value
            guard let self else { return }
            self.promptForArchiveOptions(availableFormats: formats) { [weak self] name, options in
                guard let self, let name,
                      let valid = self.validName(name, in: self.otherPane) else { return }
                let archiveName = options.format.archiveFilename(for: valid)
                self.run(PaneOperation.pack(
                    sources, named: archiveName, into: self.otherPane.navigation.location, options: options
                ))
            }
        }
    }

    private func unpackSelection() {
        let archives = activePane.selectedEntries.compactMap { entry -> PaneEntryReference? in
            guard case .local(let url) = entry.reference, ArchiveFormat.isArchiveFilename(url) else { return nil }
            return .archive(archiveURL: url, path: "")
        }
        guard !archives.isEmpty else {
            activePane.setStatus("Select one or more local archives to unpack.")
            return
        }
        promptForUnpackOptions { [weak self] options in
            guard let self else { return }
            self.run(PaneOperation.extract(archives, to: self.otherPane.navigation.location, options: options))
        }
    }

    private func promptForArchiveOptions(
        availableFormats: Set<ArchiveFormat>,
        completion: @escaping (String?, ArchivePackOptions) -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = "Pack Selection"
        alert.informativeText = "Choose an archive format and packing options."
        alert.addButton(withTitle: "Pack")
        alert.addButton(withTitle: "Cancel")
        let name = NSTextField(string: "Archive.zip")
        name.setAccessibilityIdentifier("pack-archive-name")
        let formatChoice = NSPopUpButton()
        formatChoice.setAccessibilityIdentifier("pack-format")
        let formats: [ArchiveFormat] = [.zip, .tar, .tarGzip, .tarXZ, .tarBzip2, .sevenZip]
            .filter(availableFormats.contains)
        for format in formats {
            formatChoice.addItem(withTitle: packFormatTitle(format))
            formatChoice.lastItem?.representedObject = format
        }
        let compression = NSPopUpButton()
        compression.addItems(withTitles: ["Deflate", "Store"])
        compression.setAccessibilityIdentifier("pack-compression")
        compression.target = self
        formatChoice.target = self
        formatChoice.action = #selector(packFormatChanged(_:))
        packCompressionChoice = compression
        compression.isEnabled = (formats.first == .zip)

        let move = NSButton(checkboxWithTitle: "Move to archive", target: nil, action: nil)
        move.setAccessibilityIdentifier("pack-move")
        let separate = NSButton(checkboxWithTitle: "Create separate archive for each selected item", target: nil, action: nil)
        separate.setAccessibilityIdentifier("pack-separate")
        let includeSubdirectories = NSButton(checkboxWithTitle: "Include subdirectories", target: nil, action: nil)
        includeSubdirectories.setAccessibilityIdentifier("pack-include-subdirectories")
        includeSubdirectories.state = .on

        let formatRow = NSStackView(views: [formatChoice, compression])
        formatRow.orientation = .horizontal
        formatRow.spacing = 8
        let accessory = NSStackView(views: [name, formatRow, move, separate, includeSubdirectories])
        accessory.orientation = .vertical
        accessory.spacing = 8
        alert.accessoryView = accessory
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else {
                completion(nil, ArchivePackOptions())
                return
            }
            let format = formatChoice.selectedItem?.representedObject as? ArchiveFormat ?? .zip
            let method: ArchiveCompressionMethod = compression.indexOfSelectedItem == 0 ? .deflate : .store
            completion(name.stringValue, ArchivePackOptions(
                format: format,
                compressionMethod: method,
                moveSources: move.state == .on,
                separateArchives: separate.state == .on,
                includeSubdirectories: includeSubdirectories.state == .on
            ))
            self?.packCompressionChoice = nil
        }
    }

    @objc private func packFormatChanged(_ sender: NSPopUpButton) {
        let format = sender.selectedItem?.representedObject as? ArchiveFormat
        packCompressionChoice?.isEnabled = format == .zip
    }

    private func packFormatTitle(_ format: ArchiveFormat) -> String {
        switch format {
        case .zip: "ZIP"
        case .tar: "TAR"
        case .tarGzip: "TAR.GZ"
        case .tarXZ: "TAR.XZ"
        case .tarBzip2: "TAR.BZ2"
        case .sevenZip: "7z"
        default: format.rawValue
        }
    }

    private func promptForUnpackOptions(completion: @escaping (ArchiveUnpackOptions) -> Void) {
        let alert = NSAlert()
        alert.messageText = "Unpack Archives"
        alert.informativeText = "Choose where archive contents are unpacked and which names to include."
        alert.addButton(withTitle: "Unpack")
        alert.addButton(withTitle: "Cancel")
        let separate = NSButton(checkboxWithTitle: "Unpack each archive to a separate subdirectory", target: nil, action: nil)
        separate.setAccessibilityIdentifier("unpack-separate-subdirectories")
        let fileMask = NSTextField(string: "*")
        fileMask.setAccessibilityIdentifier("unpack-file-mask")
        fileMask.placeholderString = "File mask (for example *.txt;*.md)"
        let accessory = NSStackView(views: [separate, fileMask])
        accessory.orientation = .vertical
        accessory.spacing = 8
        alert.accessoryView = accessory
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            completion(ArchiveUnpackOptions(
                separateSubdirectories: separate.state == .on,
                fileMask: fileMask.stringValue
            ))
        }
    }

    private func renameSelection() {
        let selected = activePane.selectedEntries
        guard activePane.currentCapabilities.contains(.rename) else { activePane.setStatus("This location is read-only."); return }
        guard selected.count == 1, let entry = selected.first else {
            activePane.setStatus("Select exactly one item to rename.")
            return
        }
        promptForName(title: "Rename Item", message: "Enter the new name for \(entry.name).", initialValue: entry.name) { [weak self] name in
            guard let self, let name = self.validName(name, in: self.activePane) else { return }
            self.run(PaneOperation.rename(entry.reference, to: name))
        }
    }

    @objc private func selectGroupMenu(_ sender: Any?) { promptForGroupSelection(selecting: true) }
    @objc private func unselectGroupMenu(_ sender: Any?) { promptForGroupSelection(selecting: false) }
    private func promptForGroupSelection(selecting: Bool) {
        promptForName(title: selecting ? "Select Group" : "Unselect Group", message: "Enter wildcard patterns (separate multiple patterns with semicolons).", initialValue: "*.txt") { [weak self] pattern in
            guard let self, let pattern, !pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            self.activePane.selectGroup(pattern: pattern, selecting: selecting)
        }
    }
    private func createFolder() {
        guard activePane.currentCapabilities.contains(.create) else {
            activePane.setStatus("This location does not support creating directories.")
            return
        }
        promptForName(title: "New Folder", message: "Enter a name for the new folder.", initialValue: "") { [weak self] name in
            guard let self, let name = self.validName(name, in: self.activePane) else { return }
            let pane = self.activePane
            pane.selectEntry(named: name)
            self.run(PaneOperation.createDirectory(named: name, in: pane.navigation.location)) { _ in pane.refresh(selecting: name) }
        }
    }
    private func validName(_ input: String?, in pane: PaneViewController) -> String? {
        guard let name = input?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains(":"), !name.contains("\0") else {
            pane.setStatus("Enter a valid single-item name.")
            return nil
        }
        return name
    }

    private func promptForName(title: String, message: String, initialValue: String, completion: @escaping (String?) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(string: initialValue)
        field.frame = NSRect(x: 0, y: 0, width: 330, height: 24)
        alert.accessoryView = field
        alert.beginSheetModal(for: window) { response in
            completion(response == .alertFirstButtonReturn ? field.stringValue : nil)
        }
        window.makeFirstResponder(field)
        field.selectText(nil)
    }

    private func selectedUbiquitousURLs() -> [URL] {
        guard case .local(let directory) = activePane.navigation.location,
              UbiquitousContainerPath.isInside(path: directory.path, homeDirectory: NSHomeDirectory()) else { return [] }
        return activePane.localURLs(for: activePane.selectedEntries).filter {
            (try? $0.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem) == true
        }
    }

    private func downloadSelectedUbiquitousItems() {
        let urls = selectedUbiquitousURLs()
        guard !urls.isEmpty else { activePane.setStatus("Select an iCloud Drive item to download."); return }
        for url in urls {
            do { try FileManager.default.startDownloadingUbiquitousItem(at: url) }
            catch { activePane.setStatus("Could not download \(url.lastPathComponent): \(error.localizedDescription)"); return }
        }
        activePane.setStatus("Download requested for \(urls.count) item(s).")
        activePane.refresh()
    }

    private func removeSelectedUbiquitousDownloads() {
        let urls = selectedUbiquitousURLs()
        guard !urls.isEmpty else { activePane.setStatus("Select an iCloud Drive item to remove its download."); return }
        let alert = NSAlert()
        alert.messageText = "Remove local downloads?"
        alert.informativeText = "The selected items remain in iCloud Drive and may need to download again before opening."
        alert.addButton(withTitle: "Remove Download")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        for url in urls {
            do { try FileManager.default.evictUbiquitousItem(at: url) }
            catch { activePane.setStatus("Could not remove download for \(url.lastPathComponent): \(error.localizedDescription)"); return }
        }
        activePane.setStatus("Removed local downloads for \(urls.count) item(s).")
        activePane.refresh()
    }

    private func trashSelection() {
        let selected = activePane.selectedEntries
        guard !selected.isEmpty else { activePane.setStatus("Select one or more items to delete."); return }
        if case .archive = activePane.navigation.location,
           !activePane.currentCapabilities.contains(.delete) {
            activePane.setStatus("Archives are read-only.")
            return
        }
        let pane = activePane
        let location = pane.navigation.location
        let settings = settingsCoordinator.settings
        let isLocalLocation: Bool
        if case .local = location { isLocalLocation = true } else { isLocalLocation = false }
        let usesTrash = settings.operations.deleteBehavior == .trash && isLocalLocation
        let requiresConfirmation = settings.general.confirmDestructiveOperations
            || (!usesTrash && settings.operations.confirmPermanentDelete)
        let performDelete = { [weak self] in
            guard let self else { return }
            if usesTrash {
                let urls = pane.localURLs(for: selected)
                guard urls.count == selected.count else { return }
                self.run(.trash(sources: urls))
            } else {
                self.run(PaneOperation.delete(selected.map(\.reference)))
            }
        }
        guard requiresConfirmation else { performDelete(); return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = usesTrash ? "Move \(selected.count) item(s) to Trash?" : "Permanently delete \(selected.count) item(s)?"
        alert.informativeText = usesTrash
            ? "Items can be restored from Trash."
            : "This cannot be undone."
        alert.addButton(withTitle: usesTrash ? "Move to Trash" : "Permanently Delete")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { performDelete() }
        }
    }
    private func run(_ operation: PaneOperation, afterRefresh: ((PaneOperationReport) -> Void)? = nil) {
        let operation = operation.withSettings(settingsCoordinator.settings.operations)
        operationPresenter.run(operation, in: window) { [weak self] report in
            guard let self else { return }
            leftPane.refresh()
            rightPane.refresh()
            afterRefresh?(report)
            let failures = report.items.filter {
                if case .failed = $0.outcome { return true }
                if case .unsupported = $0.outcome { return true }
                return false
            }.count
            if failures > 0 { ApplicationLog.record("A pane operation failed or was unsupported.", level: .errors) }
            let cancelled = report.wasCancelled || report.items.contains { $0.outcome == .cancelled }
            let firstIssue = report.items.compactMap { item -> String? in
                switch item.outcome {
                case .failed(let message), .unsupported(let message): message
                default: nil
                }
            }.first
            if let unsupported = report.items.compactMap({ item -> String? in
                if case .unsupported(let message) = item.outcome { return message }
                return nil
            }).first {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "Unsupported operation"
                alert.informativeText = unsupported
                alert.addButton(withTitle: "OK")
                alert.beginSheetModal(for: window)
                return
            }
            activePane.setStatus(cancelled ? "Operation cancelled." : (failures > 0 ? firstIssue ?? "Operation finished with issues." : "Operation complete."))
            if !isTerminating { showPaneOperationSummary(report) }
        }
    }

    private func showPaneOperationSummary(_ report: PaneOperationReport) {
        paneOperationSummaries.append(report)
        presentNextPaneOperationSummary()
    }
    private func presentNextPaneOperationSummary() {
        guard !isTerminating, window.attachedSheet == nil, !isShowingOperationSummary,
              let report = paneOperationSummaries.first else { return }
        paneOperationSummaries.removeFirst()
        let lines = report.items.map { item -> String in
            let name: String
            switch item.source ?? item.destination {
            case .local(let url): name = url.lastPathComponent
            case .archive(_, let path), .remote(_, let path): name = (path as NSString).lastPathComponent
            case nil: name = "Folder"
            }
            switch item.outcome {
            case .completed: return "\(name) — Completed"
            case .skipped: return "\(name) — Skipped"
            case .cancelled: return "\(name) — Cancelled"
            case .failed(let message), .unsupported(let message): return "\(name) — \(message)"
            }
        }
        let hasFailure = report.items.contains { if case .failed = $0.outcome { true } else if case .unsupported = $0.outcome { true } else { false } }
        let alert = NSAlert()
        alert.alertStyle = hasFailure ? .warning : (report.wasCancelled ? .warning : .informational)
        alert.messageText = report.wasCancelled ? "Operation cancelled" : (hasFailure ? "Operation finished with issues" : "Operation complete")
        alert.informativeText = lines.isEmpty ? "No items were selected." : lines.joined(separator: "\n")
        let button = alert.addButton(withTitle: "OK")
        button.setAccessibilityIdentifier("operation-summary-acknowledge")
        isShowingOperationSummary = true
        alert.beginSheetModal(for: window) { [weak self] _ in
            guard let self else { return }
            isShowingOperationSummary = false
            DispatchQueue.main.async { [weak self] in
                self?.presentNextPaneOperationSummary()
                self?.presentNextOperationSummary()
            }
        }
    }

    private func run(_ operation: FileOperation, afterRefresh: (() -> Void)? = nil) {
        operationPresenter.run(operation, in: window) { [weak self] report in
            guard let self else { return }
            leftPane.refresh()
            rightPane.refresh()
            afterRefresh?()
            if !isTerminating { showOperationSummary(report) }
        }
    }

    private func showOperationSummary(_ report: FileOperationReport) {
        operationSummaries.append(report)
        presentNextOperationSummary()
    }

    private func presentNextOperationSummary() {
        guard !isTerminating, window.attachedSheet == nil,
              !operationSummaries.isEmpty else { return }
        let report = operationSummaries.removeFirst()
        let lines = report.items.map { result -> String in
            let name = result.source?.lastPathComponent ?? result.destination?.lastPathComponent ?? "Folder"
            switch result.outcome {
            case .completed: return "\(name) — Completed"
            case .skipped: return "\(name) — Skipped"
            case .cancelled: return "\(name) — Cancelled"
            case .failed(let reason): return "\(name) — Failed: \(reason)"
            case .partialOutput(let path, let reason): return "\(name) — Partial at \(path?.path ?? "unknown location"): \(reason)"
            }
        }
        let hasFailures = report.items.contains { result in
            if case .failed = result.outcome { return true }
            if case .partialOutput = result.outcome { return true }
            return false
        }
        let alert = NSAlert()
        alert.alertStyle = hasFailures ? .warning : .informational
        alert.messageText = report.wasCancelled ? "Operation cancelled" : (hasFailures ? "Operation finished with issues" : "Operation complete")
        alert.informativeText = lines.isEmpty ? "No items were selected." : lines.joined(separator: "\n")
        let dismissButton = alert.addButton(withTitle: "OK")
        dismissButton.setAccessibilityIdentifier("operation-summary-acknowledge")
        isShowingOperationSummary = true
        alert.beginSheetModal(for: window) { [weak self] _ in
            guard let self else { return }
            isShowingOperationSummary = false
            if let selection = folderSelectionAfterSummary,
               FileManager.default.fileExists(atPath: selection.url.path) {
                selection.pane.selectEntry(named: selection.name)
                folderSelectionAfterSummary = nil
            }
            DispatchQueue.main.async { [weak self] in self?.presentNextOperationSummary() }
        }
    }

    private func persistWorkspace() {
        guard let window, let leftPane, let rightPane, let store else { return }
        let recent = Array((leftPane.recentLocations + rightPane.recentLocations).reduce(into: [PaneLocation]()) { result, location in
            if !result.contains(location) { result.append(location) }
        }.suffix(20))
        let state = WorkspaceState(
            leftLocation: leftPane.navigation.location,
            rightLocation: rightPane.navigation.location,
            leftTabLocations: leftPane.tabs.navigations.map(\.location),
            rightTabLocations: rightPane.tabs.navigations.map(\.location),
            leftTabViewModes: leftPane.tabs.viewModes,
            rightTabViewModes: rightPane.tabs.viewModes,
            leftSort: leftPane.sort,
            rightSort: rightPane.sort,
            windowX: window.frame.minX,
            windowY: window.frame.minY,
            windowWidth: window.frame.width,
            windowHeight: window.frame.height,
            showHiddenFiles: showHiddenFiles,
            recentLocations: recent,
            leftActiveTabIndex: leftPane.tabs.activeIndex,
            rightActiveTabIndex: rightPane.tabs.activeIndex
        )
        try? store.save(state)
    }

    private func schedulePersistence() {
        persistenceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.persistWorkspace() }
        persistenceWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        let items = BuiltInCommands.toolbarOrder.map { entry -> NSToolbarItem.Identifier in
            switch entry {
            case .command(let id): NSToolbarItem.Identifier(rawValue: id.rawValue)
            case .paneViewModes: NSToolbarItem.Identifier(rawValue: BuiltInCommands.toolbarViewModesIdentifier)
            }
        }
        return Array(items.prefix(3)) + [.flexibleSpace] + Array(items.dropFirst(3))
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.space, .flexibleSpace]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if itemIdentifier.rawValue == BuiltInCommands.toolbarViewModesIdentifier {
            let labels = BuiltInCommands.toolbarViewModeCommandIDs.compactMap { commandRegistry.command(id: $0) }
                .map { String(localized: String.LocalizationValue($0.titleKey)) }
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            let control = NSSegmentedControl(labels: labels, trackingMode: .selectOne,
                                             target: self, action: #selector(paneViewModeToolbarAction(_:)))
            control.controlSize = .small
            control.setWidth(48, forSegment: 0)
            control.setWidth(52, forSegment: 1)
            control.setWidth(78, forSegment: 2)
            control.selectedSegment = BuiltInCommands.toolbarViewModeCommandIDs.firstIndex(of: commandID(for: activePane.viewMode)) ?? 0
            control.setAccessibilityLabel(String(localized: "Active pane view mode"))
            item.label = String(localized: "Pane View")
            item.paletteLabel = item.label
            item.toolTip = String(localized: "Change the active pane's view mode")
            item.view = control
            return item
        }
        let id = CommandID(itemIdentifier.rawValue)
        guard let definition = commandRegistry.command(id: id) else { return nil }
        let title = String(localized: String.LocalizationValue(definition.titleKey))
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = title
        item.paletteLabel = title
        if let symbol = definition.symbolName {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        }
        item.toolTip = commandMenuBuilder.menuTooltip(for: id, title: title)
        item.target = commandDispatcher
        item.action = #selector(CommandDispatcher.dispatchCommand(_:))
        item.isEnabled = commandDispatcher.isAvailable(id)
        return item
    }

    @objc private func paneViewModeToolbarAction(_ sender: Any?) {
        let index = (sender as? NSToolbarItemGroup)?.selectedIndex
            ?? (sender as? NSSegmentedControl)?.selectedSegment
            ?? -1
        guard BuiltInCommands.toolbarViewModeCommandIDs.indices.contains(index) else { return }
        _ = commandDispatcher.invoke(BuiltInCommands.toolbarViewModeCommandIDs[index], sender: sender)
    }

    private func commandID(for mode: PaneViewMode) -> CommandID {
        switch mode {
        case .full: "view.modeFull"
        case .brief: "view.modeBrief"
        case .thumbnails: "view.modeThumbnails"
        }
    }

    private func setPaneViewMode(_ mode: PaneViewMode) { activePane.setViewMode(mode) }

    private func syncPaneViewModeToolbar() {
        guard let control = window?.toolbar?.items.first(where: {
            $0.itemIdentifier.rawValue == BuiltInCommands.toolbarViewModesIdentifier
        })?.view as? NSSegmentedControl else { return }
        control.selectedSegment = BuiltInCommands.toolbarViewModeCommandIDs.firstIndex(of: commandID(for: activePane.viewMode)) ?? 0
    }
    private func refreshCommandSurfaces() {
        commandMenuBuilder.refreshBindings()
        for case let button as NSButton in functionBarView.arrangedSubviews {
            guard let rawID = button.identifier?.rawValue,
                  let definition = commandRegistry.command(id: rawID) else { continue }
            let id = definition.id
            let title = String(localized: String.LocalizationValue(definition.titleKey))
            button.title = commandMenuBuilder.functionKeyLabel(for: id, fallback: title)
            button.setAccessibilityLabel(button.title)
            button.toolTip = commandMenuBuilder.menuTooltip(for: id, title: title)
            button.isEnabled = commandDispatcher.isAvailable(id)
        }
        for item in window.toolbar?.items ?? [] {
            let id = CommandID(item.itemIdentifier.rawValue)
            guard let definition = commandRegistry.command(id: id) else { continue }
            let title = String(localized: String.LocalizationValue(definition.titleKey))
            item.toolTip = commandMenuBuilder.menuTooltip(for: id, title: title)
            item.isEnabled = commandDispatcher.isAvailable(id)
        }
        syncPaneViewModeToolbar()
    }

    private func installMenus() {
        let main = commandMenuBuilder.buildMainMenu()
        commandMenuBuilder.menuItem(for: "navigation.hotlistMenu")?.submenu =
            hotlistMenuController.makeMenu(dispatcher: commandDispatcher)
        NSApplication.shared.mainMenu = main
    }
}

@MainActor
private final class QuickViewPaneViewController: NSViewController {
    private let previewView = QLPreviewView(frame: .zero, style: .normal)
    private let message = NSTextField(wrappingLabelWithString: "Select a local file to preview.")

    override func loadView() {
        let root = AppearanceAwareBackgroundView()
        message.setAccessibilityIdentifier("quick-view-message")
        message.translatesAutoresizingMaskIntoConstraints = false
        message.alignment = .center
        root.addSubview(message)
        var constraints = [
            message.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor, constant: 16),
            message.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -16),
            message.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: root.centerYAnchor)
        ]
        if let previewView {
            previewView.translatesAutoresizingMaskIntoConstraints = false
            previewView.setAccessibilityIdentifier("quick-view-preview")
            previewView.isHidden = true
            root.addSubview(previewView)
            constraints.append(contentsOf: [
                previewView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                previewView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                previewView.topAnchor.constraint(equalTo: root.topAnchor),
                previewView.bottomAnchor.constraint(equalTo: root.bottomAnchor)
            ])
        } else {
            message.stringValue = "Quick Look preview is unavailable."
        }
        NSLayoutConstraint.activate(constraints)
        view = root
    }

    func show(_ entry: PaneEntry?) {
        if !isViewLoaded { _ = view }
        guard let previewView else {
            message.stringValue = "Quick Look preview is unavailable."
            message.isHidden = false
            return
        }
        guard let entry else {
            previewView.previewItem = nil
            previewView.isHidden = true
            message.stringValue = "Select a local file to preview."
            message.isHidden = false
            return
        }
        guard case .local(let url) = entry.reference, !entry.isDirectory else {
            previewView.previewItem = nil
            previewView.isHidden = true
            message.stringValue = "Preview requires a local file."
            message.isHidden = false
            return
        }
        message.isHidden = true
        previewView.isHidden = false
        previewView.previewItem = url as NSURL
        previewView.refreshPreviewItem()
    }

    func clear() {
        guard isViewLoaded else { return }
        previewView?.previewItem = nil
    }
}

private final class PaneFilePromiseDelegate: NSObject, NSFilePromiseProviderDelegate {
    private let fileName: String
    private let write: (URL, @escaping (Error?) -> Void) -> Void

    init(fileName: String, write: @escaping (URL, @escaping (Error?) -> Void) -> Void) {
        self.fileName = fileName
        self.write = write
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        fileName
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping (Error?) -> Void) {
        write(url, completionHandler)
    }

    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        .main
    }
}
