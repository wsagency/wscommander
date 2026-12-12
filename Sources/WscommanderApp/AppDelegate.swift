import AppKit
import QuickLookUI
import UniformTypeIdentifiers
import WscommanderCore
import Darwin

private let selectionConflictDescription: @Sendable (LocalSelectionConflict) -> String = { conflict in
    switch conflict {
    case .nestedItems:
        return String(localized: "Select folders separately from their contents.")
    case .duplicateName(let name):
        return String(localized: "More than one item would be named “\(name)”. Rename the items or transfer them separately.")
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSToolbarDelegate, UserCommandContextProvider {
    var applicationLauncher: any ExternalApplicationLaunching = WorkspaceApplicationLauncher()
    var networkNearbyBrowserFactory: () -> any NearbyServiceBrowsing = { BonjourNearbyServiceBrowser() }
    var networkVolumeMountOperation: NetworkConnectionWindowController.MountOperation = { address, allowUserInteraction in
        try await NetworkVolumeMounter().mount(address, allowUserInteraction: allowUserInteraction)
    }
    var networkMountedVolumes: @Sendable () -> [NetworkVolumeInfo] = { NetworkVolumeMounter.mountedNetworkVolumes() }
    var networkVolumeUnmountOperation: (URL) async throws -> Void = { try await NetworkVolumeMounter().unmount($0) }
    var networkRecentServersFileURL: URL?
    var window: NSWindow!
    private var splitController: NSSplitViewController!
    private var workspaceController: CommanderWorkspaceViewController!
    var leftPane: PaneViewController!
    var rightPane: PaneViewController!
    private var servicesProvider: WscommanderServicesProvider?
    var commandLineBar: CommandLineBarViewController!
    private var userCommandBar: UserCommandBarViewController!
    private var functionBarView: NSStackView!
    var hotlistMenuController: HotlistMenuController!
    var utilityMenuController: CommanderUtilityMenus!
    private var treePanelController: DirectoryTreeViewController?
    private var treePanelItem: NSSplitViewItem?
    private var treeChooserSource: DirectoryTreeViewController?
    var settingsCoordinator: SettingsCoordinator!
    private var commandRegistry: CommandRegistry!
    var commandDispatcher: CommandDispatcher!
    private var commandMenuBuilder: CommandMenuBuilder!
    private var pendingSettingsDiagnostic: String?
    private var didPresentSettingsDiagnostic = false
    private var workspacePersistenceCoordinator: WorkspacePersistenceCoordinator!
    private var remoteProfileStore: RemoteProfileStore!
    private var pendingRemoteProfileStoreError: String?
    private var didPresentRemoteProfileStoreError = false
    private let remoteSessions = RemotePaneSessionRegistry()
    var remoteCredentials: any RemoteCredentialStore = KeychainRemoteCredentialStore()
    var remoteFileSystemFactory: RemotePaneLocationProvider.FileSystemFactory?
    var operationPresenter = FileOperationPresenter()
    var directCopyHelper: URL? = Bundle.main.url(forResource: "wsc-direct-copy", withExtension: nil, subdirectory: "bin")
    private(set) var automationController: AutomationController?
    var trashCapabilityProvider: any TrashCapabilityProviding = SystemTrashCapabilityProvider()
    var showHiddenFiles = false
    private var commandLineTemporarilyRevealed = false
    private var activePaneIndex = 0
    private var searchWindowController: SearchWindowController?
    private(set) var settingsWindowController: SettingsWindowController?
    private var onboardingSheetController: OnboardingWindowController?
    private var updateWindowController: UpdateWindowController?
    private(set) var helpWindowController: HelpWindowController?
    var externalURLOpener: (URL) -> Void = { NSWorkspace.shared.open($0) }
    var terminateApplicationHandler: () -> Void = { NSApplication.shared.terminate(nil) }
    private var automaticUpdateCheckTask: Task<Void, Never>?
    private var pendingUpdateRelaunch: PendingUpdateRelaunch?
    var commandPaletteWindowController: CommandPaletteWindowController?
    private var batchRenameWindowController: BatchRenameWindowController?
    private var remoteConnectionWindowController: RemoteConnectionWindowController?
    private var remoteConnectionTask: Task<Void, Never>?
    private(set) var networkConnectionWindowController: NetworkConnectionWindowController?
    private(set) var networkVolumesWindowController: NetworkVolumesWindowController?
    private weak var networkVolumesPane: PaneViewController?
    private var isWorkspaceClosed = false
    var networkUnmountInProgress = false
    var fileInspectorWindowController: FileInspectorWindowController?
    private var inspectorStagingURL: URL?
    private var inspectorStagingRoots: Set<URL> = []
    private struct FileOpenRequest {
        let id = UUID()
        let pane: PaneViewController
        let tabID: UUID
        let location: PaneLocation
        let allowsExternal: Bool
    }
    private var fileOpenRequest: FileOpenRequest?
    private var automaticViewerHandoffID: UUID?
    private var builtInEdit: (url: URL, externalApplication: FileOpenApplication?)?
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
    private static let operationsToolbarIdleWidth: CGFloat = 32
    private static let operationsToolbarActiveMinButtonWidth: CGFloat = 176
    private static let operationsToolbarIndicatorSlotWidth: CGFloat = 16
    private weak var operationsToolbarButton: NSButton?
    private weak var operationsToolbarIndicator: OperationProgressIndicator?
    private weak var operationsToolbarContainer: NSStackView?
    private var operationsToolbarButtonWidthConstraint: NSLayoutConstraint?
    private var operationsToolbarActiveReservedWidth: CGFloat = 0
    private var operationsToolbarDefaultToolTip: String = ""
    var functionKeyModeBackend: any SystemFunctionKeyModeBackend = ProcessInfo.processInfo.environment["WSCOMMANDER_SMOKE_HOME"] == nil ? IOKitFunctionKeyModeBackend() : NoopFunctionKeyModeBackend()
    private(set) var functionKeyModeController: FunctionKeyModeController?
    private var appearanceObservation: NSKeyValueObservation?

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
        functionKeyModeController = FunctionKeyModeController(
            backend: functionKeyModeBackend,
            isEnabled: settingsCoordinator.settings.keyboard.automaticStandardFunctionKeys
        )
        NetworkVolumeHostCache().record(volumes: NetworkVolumeMounter.mountedVolumes())
        let workspaceNotifications = NSWorkspace.shared.notificationCenter
        workspaceNotifications.addObserver(self, selector: #selector(workspaceDidWake(_:)),
                                           name: NSWorkspace.didWakeNotification, object: nil)
        workspaceNotifications.addObserver(self, selector: #selector(workspaceDidMountVolume(_:)),
                                           name: NSWorkspace.didMountNotification, object: nil)
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.applyApplicationIcon() }
        }
        applyApplicationIcon()
        if NSApp.isActive {
            functionKeyModeController?.applicationDidBecomeActive()
        }
        let staleBackups = TextDocumentFile.removeStaleBackups()
        if staleBackups > 0 {
            ApplicationLog.record("Removed \(staleBackups) stale editor backup(s).", level: .information)
        }
        if settingsLoad.diagnostic != nil {
            ApplicationLog.record("Settings were recovered from an invalid or unsupported document.", level: .warnings)
        }
        pendingSettingsDiagnostic = settingsLoad.diagnostic
        settingsCoordinator.onPersistenceError = { [weak self] error in
            self?.pendingSettingsDiagnostic = String(localized: "Could not save settings: \(error.localizedDescription)", comment: "Settings save failure diagnostic.")
            self?.presentPendingSettingsDiagnostic()
        }
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        workspacePersistenceCoordinator = WorkspacePersistenceCoordinator(
            store: WorkspaceStore(fileURL: support.appendingPathComponent("workspace.json"))
        )
        workspacePersistenceCoordinator.onSaveError = { [weak self] error in
            self?.recordWorkspaceSaveError(error)
        }
        remoteProfileStore = RemoteProfileStore(fileURL: support.appendingPathComponent("remote-profiles.json"))
        let saved = (try? workspacePersistenceCoordinator.restore(defaultLocation: .local(home)))
            ?? WorkspaceState(leftLocation: .local(home), rightLocation: .local(home))
        if settingsLoad.wasMissing, saved.showHiddenFiles {
            var importedSettings = settingsCoordinator.settings
            importedSettings.general.showHiddenFiles = true
            if let result = try? settingsCoordinator.replace(with: importedSettings, changedKeys: [.showHiddenFiles]) {
                _ = result
            } else {
                pendingSettingsDiagnostic = String(localized: "The existing hidden-file preference could not be imported into settings.", comment: "Settings import diagnostic.")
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
        leftPane.applyColumnLayouts(currentSettings.paneColumnLayouts)
        rightPane.applyColumnLayouts(currentSettings.paneColumnLayouts)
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
        commandLineBar.currentFileNameProvider = { [weak self] in
            guard let pane = self?.activePane, let entry = pane.selectedEntries.first else { return nil }
            if pane.isShowingSearchResults, case .local(let url) = entry.reference { return url.path }
            return entry.name
        }
        commandLineBar.onCommand = { [weak self] command in self?.handleNonLocalCommand(command) ?? false }
        commandLineBar.onCancel = { [weak self] in
            guard let self else { return }
            if self.commandLineTemporarilyRevealed && !self.settingsCoordinator.effectivePanels.showCommandLine {
                self.commandLineTemporarilyRevealed = false
                self.workspaceController.setCommandLineVisible(false)
            }
            self.activePane.focusTable()
        }
        userCommandBar = UserCommandBarViewController(commandDispatcher: commandDispatcher, applicationLauncher: applicationLauncher)
        userCommandBar.onCommandsChanged = { [weak self] hasCommands in
            guard let self else { return }
            let enabled = UserDefaults.standard.bool(forKey: "WscommanderShowUserCommandBar")
            self.workspaceController?.setButtonBarVisible(hasCommands || enabled)
        }
        userCommandBar.contextProvider = self
        userCommandBar.onStatus = { [weak self] message in self?.activePane.setStatus(message) }
        userCommandBar.onInternalCommand = { [weak self] identifier in self?.runInternalUserCommand(identifier) }
        userCommandBar.onDirectCopy = { [weak self] routePath, selection in
            self?.copyUsingButton(routePath: routePath, selection: selection)
        }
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
        window = CommanderWorkspaceWindow(contentRect: contentRect, styleMask: styleMask, backing: .buffered, defer: false)
        // The quit callback still needs the workspace window after AppKit closes it.
        window.isReleasedWhenClosed = false
        window.title = String(localized: "WS Commander")
        window.minSize = NSSize(width: 760, height: 520)
        window.delegate = self
        workspaceController = CommanderWorkspaceViewController(splitController: splitController, functionBar: makeFunctionBar(), commandLineBar: commandLineBar, buttonBar: userCommandBar)
        workspaceController.setButtonBarVisible(UserDefaults.standard.bool(forKey: "WscommanderShowUserCommandBar") || userCommandBar.hasCommands)
        window.contentViewController = workspaceController
        window.initialFirstResponder = leftPane.focusView
        let toolbar = NSToolbar(identifier: "Wscommander.Toolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        applyWorkspaceTheme()
        applyChromeSettings(settingsCoordinator.effectivePanels)
        window.setFrame(savedFrame, display: false)
        if saved.windowX == 0 && saved.windowY == 0 { window.center() }
        operationPresenter = FileOperationPresenter()
        operationPresenter.configurePaneOperations(PaneFileOperations(remote: locationRouter().remote, conflictDescription: selectionConflictDescription))
        operationPresenter.onActivityChange = { [weak self] in
            guard let self else { return }
            self.refreshPaneTransferControls()
            self.updateToolbarTransferIndicators()
        }
        operationPresenter.onSummaryDismissed = { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window?.attachedSheet == nil, !self.isTerminating else { return }
                self.activePane.focusTable()
            }
        }
        operationPresenter.onOpenDestination = { [weak self] location, inNewTab in
            guard let self, !self.isTerminating else { return }
            if inNewTab {
                self.activePane.createTab(at: location)
            } else {
                self.activePane.goToLocation(location)
            }
            self.window.makeKeyAndOrderFront(nil)
            self.activePane.focusTable()
        }
        refreshPaneTransferControls()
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
        automationController = AutomationController(app: self, supportDirectory: support)
        // Changes from a client's operation can move the cursor when a pane is refreshed.
        ViewChangeTurn.hasUnfinishedAutomationOperation = { [weak self] in self?.operationPresenter.hasUnfinishedAutomationOperation ?? false }
        automationController?.applySettings()
        presentPendingSettingsDiagnostic()
        presentPendingRemoteProfileStoreError()
        DispatchQueue.main.async { [weak self] in
            self?.showOnboarding(force: false)
            self?.scheduleAutomaticUpdateCheckIfNeeded()
        }
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        functionKeyModeController?.applicationDidBecomeActive()
        onboardingSheetController?.refreshFullDiskAccessStatus()
        leftPane?.refreshPermissionPrompt()
        rightPane?.refreshPermissionPrompt()
    }
    func applicationWillResignActive(_ notification: Notification) {
        functionKeyModeController?.applicationWillResignActive()
    }
    func applicationDidHide(_ notification: Notification) {
        functionKeyModeController?.applicationWillResignActive()
    }
    @objc private func workspaceDidWake(_ notification: Notification) {
        functionKeyModeController?.systemDidWake()
    }
    @objc private func workspaceDidMountVolume(_ notification: Notification) {
        NetworkVolumeHostCache().record(volumes: NetworkVolumeMounter.mountedVolumes())
    }
    func applicationWillTerminate(_ notification: Notification) {
        automaticUpdateCheckTask?.cancel()
        automaticUpdateCheckTask = nil
        functionKeyModeController?.applicationWillTerminate()
        appearanceObservation = nil
        let workspaceNotifications = NSWorkspace.shared.notificationCenter
        workspaceNotifications.removeObserver(self, name: NSWorkspace.didWakeNotification, object: nil)
        workspaceNotifications.removeObserver(self, name: NSWorkspace.didMountNotification, object: nil)
        closeNetworkWindows()
        automationController?.stop()
        removeInspectorStaging()
        if let pending = pendingUpdateRelaunch {
            pendingUpdateRelaunch = nil
            do {
                try AppUpdateInstaller.launchRelaunchHelper(pending)
            } catch {
                ApplicationLog.record("Failed to launch update relaunch helper: \(error.localizedDescription)", level: .errors)
            }
        }
    }
    func windowDidResize(_ notification: Notification) {
        if window.frame.width < 900 {
            if treePanelItem != nil { removeTreePanel() }
        } else if treePanelItem == nil, treePanelController != nil,
                  case .local = activePane.navigation.location {
            insertTreePanel()
            commandMenuBuilder?.menuItem(for: "view.toggleDirectoryTree")?.state = .on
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
            splitView.setPosition((splitView.bounds.width - divider) / 2, ofDividerAt: 0)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating else {
            persistWorkspace()
            return .terminateLater
        }
        if textEditors.hasUnsavedChanges {
            textEditors.reviewUnsavedChanges { [weak self] proceed in
                if proceed {
                    self?.scheduleApplicationTermination()
                } else {
                    self?.cancelPendingUpdateRelaunch()
                }
            }
            return .terminateCancel
        }
        isTerminating = true
        functionKeyModeController?.applicationWillTerminate()
        operationPresenter.cancelOperationsForTermination(in: window) {
            NestedArchiveCache.cleanupSession()
            sender.reply(toApplicationShouldTerminate: true)
        }
        closeNetworkWindows()
        automationController?.stop()
        persistWorkspace()
        return .terminateLater
    }

    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSWindow === window else { return }
        closeNetworkWindows()
        persistWorkspace()
    }

    private func closeNetworkWindows() {
        isWorkspaceClosed = true
        networkConnectionWindowController?.dismiss()
        networkVolumesWindowController?.close()
        remoteConnectionWindowController?.close()
        leftPane?.cancelPendingDirectoryListing()
        rightPane?.cancelPendingDirectoryListing()
    }
    func windowDidEndSheet(_ notification: Notification) {
        guard !isWorkspaceClosed, notification.object as? NSWindow === window else { return }
        operationPresenter.scheduleSheetPresentation()
    }

    func windowDidMove(_ notification: Notification) { schedulePersistence() }

    var activePane: PaneViewController { activePaneIndex == 0 ? leftPane : rightPane }
    var otherPane: PaneViewController { activePaneIndex == 0 ? rightPane : leftPane }
    var operationTerminalSnapshot: FileOperationTerminalSnapshot { operationPresenter.terminalSnapshot }
    @discardableResult
    func observeOperationTerminal(_ observer: @escaping (FileOperationTerminalSnapshot) -> Void) -> UUID {
        operationPresenter.observeTerminal(observer)
    }
    func removeOperationTerminalObserver(_ id: UUID) { operationPresenter.removeTerminalObserver(id) }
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
        case "view.toggleFunctionBar": return settingsCoordinator?.effectivePanels.showFunctionBar != false ? .on : .off
        case "view.toggleCommandLine": return settingsCoordinator?.effectivePanels.showCommandLine != false ? .on : .off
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
        if changed.contains(.workspaceTheme) { applyWorkspaceTheme() }
        if !changed.isDisjoint(with: [.panels, .quickSearchMode, .workspaceTheme]) {
            let panels = settingsCoordinator.effectivePanels
            let general = (notification.userInfo?["settings"] as? ApplicationSettings)?.general ?? settingsCoordinator.settings.general
            leftPane.applySettings(panels: panels, quickSearchMode: general.quickSearchMode)
            rightPane.applySettings(panels: panels, quickSearchMode: general.quickSearchMode)
            applyChromeSettings(panels)
            applyApplicationIcon()
        }
        if changed.contains(.showHiddenFiles) || changed.contains(.keyboardPreset) || changed.contains(.keyBindings) {
            refreshCommandSurfaces()
        }
        if changed.contains(.automaticFunctionKeys) {
            functionKeyModeController?.setEnabled(settingsCoordinator.settings.keyboard.automaticStandardFunctionKeys)
        }
        if changed.contains(.logging) {
            ApplicationLog.setLevel(settingsCoordinator.settings.advanced.logLevel)
        }
        if changed.contains(.automation) { automationController?.applySettings() }
        if changed.contains(.paneColumnLayouts) {
            let layouts = settingsCoordinator.settings.paneColumnLayouts
            leftPane.applyColumnLayouts(layouts)
            rightPane.applyColumnLayouts(layouts)
        }
        if changed.contains(.viewerEditorTerminal) {
            let viewerSettings = settingsCoordinator.settings.viewerEditorTerminal
            fileInspectorWindowController?.applyViewerSettings(
                markdownImagePolicy: viewerSettings.markdownImagePolicy,
                syntaxHighlightingEnabled: viewerSettings.syntaxHighlightingEnabled
            )
            textEditors.applyViewerSettings(
                markdownImagePolicy: viewerSettings.markdownImagePolicy,
                syntaxHighlightingEnabled: viewerSettings.syntaxHighlightingEnabled
            )
        }
    }

    /// Whether the app can take automation requests that need the main window.
    var acceptsAutomationWork: Bool { !isTerminating && window != nil && leftPane != nil && rightPane != nil }

    /// Saved remote profiles without credentials, with their current connection state.
    func automationRemoteProfiles() async -> [AutomationRemoteProfile] {
        var result: [AutomationRemoteProfile] = []
        for profile in (try? remoteProfileStore.load()) ?? [] {
            let state = await remoteSessions.state(profileID: profile.id)
            result.append(AutomationRemoteProfile(profile: profile, isConnected: state == .connected))
        }
        return result
    }

    private func presentPendingSettingsDiagnostic() {
        guard !didPresentSettingsDiagnostic, let message = pendingSettingsDiagnostic,
              let window, window.isVisible else { return }
        didPresentSettingsDiagnostic = true
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: settingsCoordinator.persistenceBlocked ? "Settings could not be safely loaded" : "Settings were recovered")
        let backup = settingsCoordinator.backupURL.map {
            String.localizedStringWithFormat(String(localized: "\nBackup: %1$@"), $0.path)
        } ?? ""
        alert.informativeText = message + backup
        alert.addButton(withTitle: String(localized: "OK"))
        alert.beginSheetModal(for: window)
    }
    private func locationRouter(sftpPassword: String? = nil) -> PaneLocationRouter {
        let remoteSettings = settingsCoordinator.settings.remote
        let factory: RemotePaneLocationProvider.FileSystemFactory
        if let remoteFileSystemFactory {
            factory = remoteFileSystemFactory
        } else {
            let credentials = remoteCredentials
            factory = { profile in
                switch profile.protocolKind {
                case .ftp: return FTPClient(profile: profile, credentials: credentials, remoteSettings: remoteSettings)
                case .sftp:
                    return SFTPClient(profile: profile, remoteSettings: remoteSettings,
                                      credentials: credentials, password: sftpPassword)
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
        alert.messageText = String(localized: "Could not load saved remote profiles")
        alert.informativeText = message
        alert.addButton(withTitle: String(localized: "OK"))
        alert.beginSheetModal(for: window)
    }

    @MainActor
    private struct NetworkDestination {
        let pane: PaneViewController
        let tabID: UUID
        let requestID: UUID

        init(_ pane: PaneViewController) {
            self.pane = pane
            tabID = pane.tabs.activeID
            requestID = pane.navigationRequestID
        }

        var isCurrent: Bool {
            pane.tabs.activeID == tabID && pane.navigationRequestID == requestID && !pane.hasPendingLocationChange
        }
    }

    private var canUseNetworkWindows: Bool { !isWorkspaceClosed && !isTerminating && window != nil }

    func showRemoteConnectionWindow(profileID: String? = nil, address: URL? = nil, from pane: PaneViewController? = nil) {
        guard canUseNetworkWindows else { return }
        let originatingPane = pane ?? activePane
        presentRemoteConnection(profileID: profileID, address: address) { NetworkDestination(originatingPane) }
    }

    private func presentRemoteConnection(profileID: String? = nil, address: URL? = nil,
                                         destination: @escaping () -> NetworkDestination) {
        guard canUseNetworkWindows else { return }
        remoteConnectionWindowController?.close()
        let controller = RemoteConnectionWindowController(profiles: loadRemoteProfiles(), credentialStore: remoteCredentials,
                                                          selectedProfileID: profileID, address: address,
                                                          remoteSettings: settingsCoordinator.settings.remote)
        controller.onConnect = { [weak self, weak controller] profile, password, remember in
            guard let controller else { return }
            self?.connectRemote(profile, password: password, rememberPassword: remember, controller: controller,
                                to: destination())
        }
        controller.onDisconnect = { [weak self, weak controller] in
            guard let self, let controller, let parent = controller.window, parent.attachedSheet == nil else { return }
            guard let profile = controller.matchingProfile(in: loadRemoteProfiles()) else {
                controller.showValidation(String(localized: "No connected session matches this server and account."))
                return
            }
            Task { [weak self, weak controller] in
                guard let self else { return }
                do { try await confirmRemoteDisconnect(profile, in: parent) }
                catch is CancellationError {} catch { controller?.showValidation(error.localizedDescription) }
            }
        }
        controller.onClose = { [weak self, weak controller] in
            guard let self, remoteConnectionWindowController === controller else { return }
            remoteConnectionTask?.cancel()
            remoteConnectionTask = nil
            remoteConnectionWindowController = nil
        }
        remoteConnectionWindowController = controller
        controller.showWindow(self)
        WindowCentering.center(controller.window, on: window)
        controller.window?.makeKeyAndOrderFront(self)
        presentPendingRemoteProfileStoreError()
    }

    private func reconnectRemote(_ profileID: String, in pane: PaneViewController) {
        guard loadRemoteProfiles().contains(where: { $0.id == profileID }) else {
            pane.setStatus(String(localized: "The saved remote profile is unavailable. Open Connect to choose another profile."))
            return
        }
        showRemoteConnectionWindow(profileID: profileID, from: pane)
    }

    private func connectRemote(_ profile: RemoteConnectionProfile, password: String?,
                               rememberPassword: Bool, controller: RemoteConnectionWindowController,
                               to destination: NetworkDestination) {
        guard canUseNetworkWindows, remoteConnectionWindowController === controller, remoteConnectionTask == nil else { return }
        remoteConnectionTask = Task { @MainActor [weak self, weak controller] in
            guard let self else { return }
            defer {
                if let controller, remoteConnectionWindowController === controller { remoteConnectionTask = nil }
            }
            do {
                try Task.checkCancellation()
                if let password, !password.isEmpty,
                   profile.protocolKind == .ftp || rememberPassword {
                    try await remoteCredentials.setPassword(password, for: profile.id)
                }
                try Task.checkCancellation()
                try remoteProfileStore.upsert(profile)
                let router = locationRouter(sftpPassword: profile.protocolKind == .sftp ? password : nil)
                leftPane.router = router
                rightPane.router = router
                await operationPresenter.updatePaneExecutor(PaneFileOperations(remote: router.remote, conflictDescription: selectionConflictDescription))
                do {
                    try await router.remote.connect(profileID: profile.id)
                } catch let error as RemoteFileSystemError {
                    guard case .hostKeyConfirmationRequired(let host, let port) = error else { throw error }
                    do {
                        try Task.checkCancellation()
                        let scanned = try SSHHostKeySupport.scan(host: host, port: port)
                        guard await controller?.confirmHostKey(scanned) == true else {
                            controller?.showValidation(String(localized: "The SSH host key was not trusted; connection cancelled."))
                            return
                        }
                        try Task.checkCancellation()
                        try SSHHostKeySupport.trust(scanned)
                        try await router.remote.connect(profileID: profile.id)
                    } catch {
                        controller?.showValidation(error.localizedDescription)
                        throw error
                    }
                }
                try Task.checkCancellation()
                guard canUseNetworkWindows else { return }
                networkVolumesWindowController?.refreshConnections()
                guard destination.isCurrent else { return }
                let location = PaneLocation.remote(profileID: profile.id, path: profile.initialPath)
                let destinationPane = destination.pane
                ViewChangeTurn.user { destinationPane.goToLocation(location) }
                destinationPane.setStatus(String.localizedStringWithFormat(
                    String(localized: "Connected to %1$@"), router.displayString(for: location)
                ))
                persistWorkspace()
            } catch is CancellationError {} catch {
                guard canUseNetworkWindows, !Task.isCancelled else { return }
                ApplicationLog.record("Remote connection failed.", level: .errors)
                controller?.showValidation(error.localizedDescription)
                if destination.isCurrent { destination.pane.setStatus(error.localizedDescription) }
                networkVolumesWindowController?.refreshConnections()
            }
        }
    }
    func disconnectRemote() {
        disconnectRemote(in: activePane)
    }

    private func disconnectRemote(in pane: PaneViewController) {
        guard case .remote(let profileID, _) = pane.navigation.location else {
            pane.setStatus(String(localized: "The active pane is not remote."))
            return
        }
        Task { [weak self] in await self?.disconnectRemote(profileID: profileID) }
    }

    private func disconnectRemote(profileID: String) async {
        await remoteSessions.disconnect(profileID: profileID)
        await refreshAfterRemoteDisconnect(profileID: profileID)
    }

    private func confirmRemoteDisconnect(_ profile: RemoteConnectionProfile, in parent: NSWindow) async throws {
        guard let connected = await remoteSessions.connectedProfile(profileID: profile.id), profile.matchesAccount(connected.profile) else {
            throw RemoteFileSystemError.io(String(localized: "No connected session matches this server and account."))
        }
        try Task.checkCancellation()
        guard canUseNetworkWindows, parent.isVisible, parent.attachedSheet == nil else { throw CancellationError() }
        try await confirmDisconnect(.remote(profile), in: parent)
        guard canUseNetworkWindows, parent.isVisible else { throw CancellationError() }
        guard await remoteSessions.disconnect(profileID: profile.id, expectedGeneration: connected.generationID) else {
            throw RemoteFileSystemError.io(String(localized: "The remote session changed. Select it again to disconnect."))
        }
        await refreshAfterRemoteDisconnect(profileID: profile.id)
    }

    private func refreshAfterRemoteDisconnect(profileID: String) async {
        let state = await remoteSessions.state(profileID: profileID)
        guard canUseNetworkWindows else { return }
        for pane in [leftPane, rightPane].compactMap({ $0 }) {
            guard case .remote(let currentProfileID, _) = pane.navigation.location, currentProfileID == profileID else { continue }
            pane.refresh()
            if state == .disconnected { pane.setStatus(String(localized: "Remote location disconnected.")) }
        }
        networkVolumesWindowController?.refreshConnections()
    }

    func showNetworkConnectionWindow() {
        guard canUseNetworkWindows else { return }
        let pane = activePane
        presentNetworkConnection(asSheetFor: window) { NetworkDestination(pane) }
    }

    private func presentNetworkConnection(asSheetFor parent: NSWindow, address: URL? = nil, startConnecting: Bool = false,
                                          destination captureDestination: @escaping () -> NetworkDestination) {
        guard canUseNetworkWindows else { return }
        if let controller = networkConnectionWindowController {
            controller.window?.sheetParent?.makeKeyAndOrderFront(nil)
            return
        }
        let destination = captureDestination()
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Wscommander", isDirectory: true)
        let recentURL = networkRecentServersFileURL ?? support.appendingPathComponent("recent-network-servers.json")
        let controller = NetworkConnectionWindowController(
            recentStore: RecentServersStore(fileURL: recentURL),
            mountOperation: networkVolumeMountOperation, nearbyBrowser: networkNearbyBrowserFactory()
        )
        controller.onRemoteAddress = { [weak self] address in
            guard destination.isCurrent else { return }
            self?.presentRemoteConnection(address: address, destination: captureDestination)
        }
        controller.onMountsChanged = { [weak self] in self?.networkVolumesWindowController?.refreshConnections() }
        controller.onMounted = { [weak self] mountURL in
            guard let self, canUseNetworkWindows, destination.isCurrent else { return }
            let destinationPane = destination.pane
            ViewChangeTurn.user { destinationPane.goToLocation(.local(mountURL)) }
            destinationPane.setStatus(String.localizedStringWithFormat(
                String(localized: "Connected to %1$@"), mountURL.absoluteString
            ))
            persistWorkspace()
        }
        networkConnectionWindowController = controller
        controller.present(asSheetFor: parent, address: address, startConnecting: startConnecting) { [weak self, weak controller] in
            if self?.networkConnectionWindowController === controller {
                self?.networkConnectionWindowController = nil
            }
        }
    }

    private func showNetworkVolumes(from pane: PaneViewController) {
        guard canUseNetworkWindows else { return }
        pane.onActivate?()
        if let controller = networkVolumesWindowController {
            if !controller.isPerformingAction && controller.window?.attachedSheet == nil { networkVolumesPane = pane }
            controller.window?.makeKeyAndOrderFront(self)
            controller.refreshConnections()
            controller.startBrowsingIfNeeded()
            return
        }
        networkVolumesPane = pane
        let sessions = remoteSessions
        let store = remoteProfileStore!
        let controller = NetworkVolumesWindowController(browser: networkNearbyBrowserFactory(), mountedVolumes: networkMountedVolumes) {
            let profiles = try await Task.detached { try store.load() }.value
            var connected: [RemoteConnectionProfile] = []
            for profile in profiles {
                try Task.checkCancellation()
                if let session = await sessions.connectedProfile(profileID: profile.id) {
                    connected.append(profile.matchesAccount(session.profile) ? profile : session.profile)
                }
            }
            return connected
        }
        controller.onOpen = { [weak self] item in
            guard let self, let pane = networkVolumesPane else { return }
            let destination = NetworkDestination(pane)
            switch item {
            case .mounted(let volume):
                guard await isStillMounted(volume) else { throw NetworkVolumeError.noLongerMounted }
            case .remote(let profile):
                guard let session = await remoteSessions.connectedProfile(profileID: profile.id), profile.matchesAccount(session.profile) else {
                    throw RemoteFileSystemError.io(String(localized: "Remote location disconnected."))
                }
            }
            try Task.checkCancellation()
            guard canUseNetworkWindows, destination.isCurrent else { throw CancellationError() }
            window.makeKeyAndOrderFront(nil)
            pane.onActivate?()
            ViewChangeTurn.user { pane.goToLocation(item.location) }
            pane.focusTable()
        }
        controller.onDisconnect = { [weak self, weak controller] item in
            guard let self, let parent = controller?.window else { return }
            switch item {
            case .mounted(let volume):
                try await confirmDisconnect(item, in: parent)
                try await unmountNetworkVolume(volume)
            case .remote(let profile): try await confirmRemoteDisconnect(profile, in: parent)
            }
        }
        controller.prepareConnect = { [weak self, weak controller] type in
            guard let self, canUseNetworkWindows, let pane = networkVolumesPane,
                  let parent = controller?.window else { return nil }
            let destination = NetworkDestination(pane)
            return { [weak self, weak parent] endpoint in
                guard let self, let parent, canUseNetworkWindows, destination.isCurrent else { throw CancellationError() }
                guard let url = BonjourAddressFormatter.url(for: type, host: endpoint.host, port: endpoint.port) else {
                    throw NearbyResolutionError.missingAddress
                }
                if type.usesRemoteConnectionWindow {
                    presentRemoteConnection(address: url) { destination }
                } else {
                    presentNetworkConnection(asSheetFor: parent, address: url, startConnecting: type == .smb || type == .afp) {
                        destination
                    }
                }
            }
        }
        controller.onConnectByAddress = { [weak self, weak controller] in
            guard let self, let pane = networkVolumesPane, let parent = controller?.window else { return }
            presentNetworkConnection(asSheetFor: parent) { NetworkDestination(pane) }
        }
        controller.onClose = { [weak self, weak controller] in
            guard let self, let controller, networkVolumesWindowController === controller else { return }
            networkVolumesWindowController = nil
            networkVolumesPane = nil
            if let parent = networkConnectionWindowController?.presentationParent, parent === controller.window {
                networkConnectionWindowController?.dismiss()
            }
        }
        networkVolumesWindowController = controller
        WindowCentering.center(controller.window, on: window)
        controller.showWindow(self)
        controller.refreshConnections()
        controller.startBrowsingIfNeeded()
    }

    func mountedNetworkVolume(containing location: PaneLocation) -> NetworkVolumeInfo? {
        guard case .local(let url) = location else { return nil }
        return MountedVolume.containing(url, among: NetworkVolumeMounter.mountedVolumes())?.networkVolume
    }

    func disconnectNetworkVolume() {
        guard !networkUnmountInProgress,
              let volume = mountedNetworkVolume(containing: activePane.navigation.location) else { return }
        let pane = activePane
        Task { [weak self, weak pane] in
            guard let self else { return }
            do {
                try await confirmDisconnect(.mounted(volume), in: window)
                try await unmountNetworkVolume(volume)
                pane?.setStatus(String.localizedStringWithFormat(
                    String(localized: "Disconnected network volume %1$@."), volume.name
                ))
            } catch is CancellationError {} catch {
                pane?.setStatus(error.localizedDescription)
            }
        }
    }

    private func confirmDisconnect(_ item: ConnectedNetworkLocation, in parent: NSWindow) async throws {
        let alert = NSAlert()
        alert.alertStyle = .warning
        let server: String
        switch item {
        case .mounted(let volume):
            alert.messageText = String(localized: "Disconnect Network Volume")
            server = volume.serverURL?.absoluteString ?? volume.url.path
        case .remote(let profile):
            alert.messageText = String(localized: "Disconnect Remote")
            server = "\(item.protocolName) \(profile.host):\(profile.port)"
        }
        alert.informativeText = String.localizedStringWithFormat(
            String(localized: "Disconnect %1$@ from %2$@?"), item.name, server
        )
        alert.addButton(withTitle: String(localized: "Disconnect"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let response = await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: parent) { response in
                continuation.resume(returning: response)
            }
        }
        guard response == .alertFirstButtonReturn else { throw CancellationError() }
        try Task.checkCancellation()
    }

    private func isStillMounted(_ volume: NetworkVolumeInfo) async -> Bool {
        let snapshot = networkMountedVolumes
        return await Task.detached {
            snapshot().contains { $0.url == volume.url && $0.serverURL == volume.serverURL && $0.protocolName == volume.protocolName }
        }.value
    }

    private func unmountNetworkVolume(_ volume: NetworkVolumeInfo) async throws {
        guard !networkUnmountInProgress else { throw NetworkVolumeError.disconnectInProgress }
        networkUnmountInProgress = true
        defer {
            networkUnmountInProgress = false
            refreshCommandSurfaces()
            networkVolumesWindowController?.refreshConnections()
        }
        guard await isStillMounted(volume) else { throw NetworkVolumeError.noLongerMounted }
        try Task.checkCancellation()
        try await networkVolumeUnmountOperation(volume.url)
        let root = volume.url.standardizedFileURL.pathComponents
        for pane in [leftPane, rightPane].compactMap({ $0 }) {
            let url: URL
            switch pane.navigation.location {
            case .local(let local): url = local
            case .archive(let archive, _): url = archive
            case .remote: continue
            }
            if url.standardizedFileURL.pathComponents.starts(with: root) { pane.goHome() }
        }
        persistWorkspace()
    }

    private func registerCommandHandlers() {
        registerApplicationCommandFamily()
        registerConnectionCommandFamily()
        registerFileOperationCommandFamily()
        registerPaneCommandFamily()
        registerViewCommandFamily()
        registerUtilityCommandFamily()
    }
    func showSettings() {
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController(settings: settingsCoordinator,
                                                                registry: commandRegistry,
                                                                automation: automationController)
            settingsWindowController?.columnLocation = { [weak self] paneID in
                (paneID == "left" ? self?.leftPane : self?.rightPane)?.navigation.location
            }
            settingsWindowController?.onCheckForUpdates = { [weak self] in
                self?.checkForUpdates(userInitiated: true)
            }
            settingsWindowController?.onOpenHelp = { [weak self] topic in
                self?.showHelp(topic: topic)
            }
        }
        settingsWindowController?.showWindow(self)
        WindowCentering.center(settingsWindowController?.window, on: window)
        settingsWindowController?.window?.makeKeyAndOrderFront(self)
    }
    func showOnboarding(force: Bool = false) {
        if !force {
            let completedVersion = UserDefaults.standard.integer(forKey: FullDiskAccessInspector.onboardingCompletionDefaultsKey)
            guard FullDiskAccessInspector.shouldPresentOnboardingOnLaunch(
                completedVersion: completedVersion,
                environment: ProcessInfo.processInfo.environment,
                arguments: ProcessInfo.processInfo.arguments
            ) else { return }
        }
        guard !isTerminating,
              let window,
              window.attachedSheet == nil,
              onboardingSheetController == nil else { return }
        let controller = OnboardingWindowController()
        guard let sheetWindow = controller.window else { return }
        onboardingSheetController = controller
        controller.onComplete = { [weak self, weak window, weak sheetWindow] in
            if let window, let sheetWindow {
                window.endSheet(sheetWindow)
            }
            UserDefaults.standard.set(
                FullDiskAccessInspector.currentOnboardingVersion,
                forKey: FullDiskAccessInspector.onboardingCompletionDefaultsKey
            )
            self?.onboardingSheetController = nil
            self?.activePane.focusTable()
        }
        window.beginSheet(sheetWindow) { [weak self] _ in
            UserDefaults.standard.set(
                FullDiskAccessInspector.currentOnboardingVersion,
                forKey: FullDiskAccessInspector.onboardingCompletionDefaultsKey
            )
            self?.onboardingSheetController = nil
            self?.activePane.focusTable()
        }
    }
    func scheduleAutomaticUpdateCheckIfNeeded() {
        let timestamp = UserDefaults.standard.object(forKey: UpdateCheckPolicy.lastCheckDefaultsKey) as? Double
        let lastDate = timestamp.map(Date.init(timeIntervalSince1970:))
        guard UpdateCheckPolicy.shouldRunAutomaticCheck(
            isEnabled: settingsCoordinator.settings.general.automaticallyCheckForUpdates,
            lastCheckDate: lastDate
        ) else { return }

        automaticUpdateCheckTask?.cancel()
        let currentVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0.0"
        let currentBuild = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap(Int.init)
        let skipped = UserDefaults.standard.string(forKey: UpdateCheckPolicy.skippedVersionDefaultsKey)

        automaticUpdateCheckTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 3_000_000_000)
                guard let self, !self.isTerminating else { return }
                let release = try await AppUpdateChecker.fetchRelease()
                try Task.checkCancellation()
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: UpdateCheckPolicy.lastCheckDefaultsKey)
                let outcome = AppUpdateChecker.evaluate(
                    release: release,
                    currentVersion: currentVersion,
                    currentBuild: currentBuild,
                    skippedVersion: skipped,
                    userInitiated: false
                )
                guard !self.isTerminating,
                      case .updateAvailable(let availableRelease) = outcome else {
                    return
                }
                let controller = self.ensureUpdateWindowController()
                controller.presentAvailableRelease(availableRelease)
                controller.showWindow(self)
                WindowCentering.center(controller.window, on: self.window)
                controller.window?.makeKeyAndOrderFront(self)
            } catch {
                // Silent failure for background update checks; manual Check for Updates surfaces errors.
            }
        }
    }

    func checkForUpdates(userInitiated: Bool) {
        automaticUpdateCheckTask?.cancel()
        automaticUpdateCheckTask = nil
        let controller = ensureUpdateWindowController()
        controller.showWindow(self)
        WindowCentering.center(controller.window, on: window)
        controller.window?.makeKeyAndOrderFront(self)
        controller.startCheck(userInitiated: userInitiated)
    }

    private func ensureUpdateWindowController() -> UpdateWindowController {
        if let existing = updateWindowController {
            return existing
        }
        let controller = UpdateWindowController()
        controller.onRequestInstallAndRelaunch = { [weak self] pending in
            guard let self else { return }
            self.pendingUpdateRelaunch = pending
            self.scheduleApplicationTermination()
        }
        controller.onSkipVersion = { version in
            UserDefaults.standard.set(version, forKey: UpdateCheckPolicy.skippedVersionDefaultsKey)
        }
        updateWindowController = controller
        return controller
    }

    /// Schedules application termination on `RunLoop.main` outside any active
    /// `DispatchQueue.main` / `@MainActor` Swift `Task` turn so `applicationShouldTerminate(_:)`'s
    /// `.terminateLater` nested run loop can drain async `@MainActor` shutdown tasks without deadlocking.
    func scheduleApplicationTermination() {
        NSObject.cancelPreviousPerformRequests(
            withTarget: self,
            selector: #selector(performScheduledTermination),
            object: nil
        )
        perform(#selector(performScheduledTermination), with: nil, afterDelay: 0, inModes: [.common])
    }

    @objc private func performScheduledTermination() {
        terminateApplicationHandler()
    }

    private func cancelPendingUpdateRelaunch() {
        NSObject.cancelPreviousPerformRequests(
            withTarget: self,
            selector: #selector(performScheduledTermination),
            object: nil
        )
        if let pending = pendingUpdateRelaunch {
            pendingUpdateRelaunch = nil
            try? FileManager.default.removeItem(at: pending.stagingRootURL)
        }
        updateWindowController?.cancelPendingRelaunchAndClose()
    }
    func showCommandPalette() {
        if commandPaletteWindowController == nil {
            commandPaletteWindowController = CommandPaletteWindowController(registry: commandRegistry,
                                                                            dispatcher: commandDispatcher,
                                                                            settings: settingsCoordinator)
        }
        commandPaletteWindowController?.showPalette()
        WindowCentering.center(commandPaletteWindowController?.window, on: window)
    }

    func showHelp(topic: HelpTopicID = .gettingStarted, sectionAnchor: String? = nil) {
        if helpWindowController == nil {
            helpWindowController = HelpWindowController(
                commandRegistry: commandRegistry,
                bindingsProvider: { [weak self] id in
                    self?.commandDispatcher.effectiveBindings(for: id) ?? []
                },
                onOpenURL: { [weak self] url in
                    self?.externalURLOpener(url)
                }
            )
        }
        helpWindowController?.selectTopic(topic, sectionAnchor: sectionAnchor)
        helpWindowController?.showWindow(self)
        WindowCentering.center(helpWindowController?.window, on: window)
        helpWindowController?.window?.makeKeyAndOrderFront(self)
    }
    func moveBriefCursor(_ direction: KeyDirection, sender: Any?) {
        guard let event = sender as? NSEvent,
              let binding = AppKitKeyBindingAdapter.binding(for: event, scope: .paneBrief) else { return }
        _ = activePane.moveBriefCursor(direction, modifiers: binding.modifiers)
    }
    private func refreshPaneTransferControls() {
        guard let leftPane, let rightPane else { return }
        let left = operationPresenter.paneTransferControlsState(for: leftPane.navigation.location)
        let right = operationPresenter.paneTransferControlsState(for: rightPane.navigation.location)
        leftPane.setTransferControls(visible: left.visible, paused: left.paused)
        rightPane.setTransferControls(visible: right.visible, paused: right.paused)
    }

    private func wire(_ pane: PaneViewController, index: Int) {
        pane.onColumnLayoutEdit = { [weak self, weak pane] edit in
            guard let self, let pane else { return false }
            do {
                try self.settingsCoordinator.update(edit)
                return true
            } catch {
                pane.setStatus(String.localizedStringWithFormat(
                    String(localized: "Could not save columns: %1$@"), error.localizedDescription
                ))
                return false
            }
        }
        pane.onActivate = { [weak self] in
            guard let self, self.activePaneIndex != index else { return }
            self.setActivePane(index)
        }
        pane.onOpenNetworkVolumes = { [weak self, weak pane] in
            guard let pane else { return }
            self?.showNetworkVolumes(from: pane)
        }
        pane.onConnectNetworkServer = { [weak self, weak pane] serverURL in
            guard let self, let pane, self.canUseNetworkWindows, let parent = self.window else { return }
            self.presentNetworkConnection(asSheetFor: parent, address: serverURL, startConnecting: true) {
                NetworkDestination(pane)
            }
        }
        pane.recentNetworkServersProvider = { [weak self] in
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Wscommander", isDirectory: true)
            let recentURL = self?.networkRecentServersFileURL ?? support.appendingPathComponent("recent-network-servers.json")
            return (try? RecentServersStore(fileURL: recentURL).load()) ?? []
        }
        pane.onSwitchPane = { [weak self] in self?.switchPane() }
        pane.onRouteCommand = { [weak self, weak pane] event in
            guard let self, let pane else { return false }
            return self.commandDispatcher.route(event, scope: pane.commandBindingScope)
        }
        pane.onViewModeChanged = { [weak self] in self?.syncPaneViewModeToolbar() }
        pane.onCursorChanged = { [weak self, weak pane] in
            if let pane { self?.invalidateFileOpenRequest(from: pane) }
            self?.refreshCommandSurfaces()
            self?.scheduleQuickViewUpdate()
        }
        pane.onNavigationChanged = { [weak self, weak pane] in
            guard let self else { return }
            if let pane { self.invalidateFileOpenRequest(from: pane) }
            self.persistWorkspace()
            self.refreshAdvancedBars()
            self.refreshCommandSurfaces()
            self.scheduleQuickViewUpdate()
            self.refreshPaneTransferControls()
        }
        pane.onTogglePaneTransfers = { [weak self, weak pane] in
            guard let self, let pane else { return }
            self.operationPresenter.togglePaneTransfers(at: pane.navigation.location)
        }
        pane.onCancelPaneTransfers = { [weak self, weak pane] in
            guard let self, let pane else { return }
            self.operationPresenter.cancelPaneTransfers(at: pane.navigation.location)
        }
        pane.onReconnectRemote = { [weak self, weak pane] profileID in
            guard let pane else { return }
            self?.reconnectRemote(profileID, in: pane)
        }
        pane.onDropEntries = { [weak self, weak pane] references, destination, move, pins in
            guard let self, let pane else { return }
            pane.onActivate?()
            self.enqueueDrop(references, to: destination, move: move, pane: pane, searchSources: pins)
        }
        pane.onOpenInNewTab = { [weak self, weak pane] location, other in
            guard let self, let pane else { return }
            (other ? self.otherPane : pane).createTab(at: location)
        }
        pane.onOpenFullDiskAccessSettings = {
            NSWorkspace.shared.open(FullDiskAccessInspector.systemSettingsURL)
        }
        pane.onCreateFilePromise = { [weak self, weak pane] reference, name, isDirectory in
            guard let self, let pane else { return nil }
            return self.makeFilePromise(reference: reference, name: name, isDirectory: isDirectory, pane: pane)
        }
    }
    @objc private func openRemoteConnection(_ sender: Any?) { showRemoteConnectionWindow() }
    @objc private func disconnectRemoteCommand(_ sender: Any?) { disconnectRemote() }

    private func setActivePane(_ index: Int) {
        if activePaneIndex != index { invalidateFileOpenRequest() }
        if quickViewController != nil, quickViewActivePaneIndex != index { restoreQuickViewPane() }
        let tree = treePanelController
        if treePanelItem != nil { removeTreePanel() }
        activePaneIndex = index
        syncPaneViewModeToolbar()
        leftPane?.setActive(index == 0)
        rightPane?.setActive(index == 1)
        NSAccessibility.post(element: activePane.view, notification: .announcementRequested,
                             userInfo: [.announcement: String(localized: "Active pane"),
                                        .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        refreshAdvancedBars()
        if tree != nil, case .local = activePane.navigation.location {
            insertTreePanel()
            commandMenuBuilder?.menuItem(for: "view.toggleDirectoryTree")?.state = .on
        }
        updateKeyboardFocusCycle()
        refreshCommandSurfaces()
    }
    func switchPane() {
        setActivePane(activePaneIndex == 0 ? 1 : 0)
        activePane.focusTable()
    }
    func refreshAdvancedBars() {
        let location = activePane.navigation.location
        let prompt = activePane.router.displayString(for: location) + " ›"
        if case .local(let url) = location {
            commandLineBar.setCurrentDirectory(url)
            commandLineBar.setPrompt(prompt)
            treePanelController?.reveal(url)
        } else {
            let reason: String
            if case .archive = location { reason = String(localized: "Shell commands are unavailable in ZIP archives; use cd to navigate.", comment: "Command line status in an archive pane.") }
            else { reason = String(localized: "Shell commands are unavailable for remote locations; use cd to navigate.", comment: "Command line status in a remote pane.") }
            commandLineBar.setPrompt(prompt, shellUnavailableMessage: reason)
            removeTreePanel()
        }
    }

    func hotlistPopupAnchor() -> (view: NSView, point: NSPoint)? {
        if let anchor = activePane.hotlistMenuAnchor() {
            return anchor
        }
        guard let content = window?.contentView else { return nil }
        return (content, NSPoint(x: content.bounds.midX, y: content.bounds.midY))
    }

    @objc func openHotlist(_ sender: Any?) {
        guard let anchor = hotlistPopupAnchor() else { return }
        hotlistMenuController.makeMenu(dispatcher: commandDispatcher)
            .popUp(positioning: nil, at: anchor.point, in: anchor.view)
    }
    @objc func toggleTreePanel(_ sender: Any?) {
        guard case .local(let location) = activePane.navigation.location else {
            activePane.setStatus(String(localized: "The directory tree is available only for local locations."))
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
            activePane.setStatus(String(localized: "Widen the window to at least 900 points to show the directory tree."))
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
            activePane.setStatus(String.localizedStringWithFormat(
                String(localized: "Could not open directory tree: %1$@"), error.localizedDescription
            ))
        }
    }
    @objc func chooseDirectoryFromTree(_ sender: Any?) {
        guard case .local(let location) = activePane.navigation.location else {
            activePane.setStatus(String(localized: "Choose Directory from Tree is available only for local locations."))
            return
        }
        guard let tree = treePanelController ?? (try? DirectoryTreeViewController(root: URL(fileURLWithPath: "/", isDirectory: true))) else {
            activePane.setStatus(String(localized: "Could not open directory tree."))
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
        commandMenuBuilder?.menuItem(for: "view.toggleDirectoryTree")?.state = .off
        schedulePersistence()
    }
    private func persistTreePanelWidth() {
        guard let item = treePanelItem else { return }
        let width = item.viewController.view.frame.width
        if width >= 190 { UserDefaults.standard.set(width, forKey: "WscommanderTreePanelWidth") }
    }
    @objc func toggleCommandOutput(_ sender: Any?) {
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
    func focusCommandLine() {
        if !settingsCoordinator.effectivePanels.showCommandLine {
            commandLineTemporarilyRevealed = true
            workspaceController.setCommandLineVisible(true)
        }
        commandLineBar.focusCommandLine()
    }

    private func toolbarSymbolConfiguration(for size: ToolbarSizeOption) -> NSImage.SymbolConfiguration {
        let pointSize: CGFloat = switch size {
        case .compact: 13
        case .regular: 16
        case .large: 20
        }
        return NSImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
    }

    private func toolbarControlSize(for size: ToolbarSizeOption) -> NSControl.ControlSize {
        switch size {
        case .compact: .small
        case .regular: .regular
        case .large: .large
        }
    }

    /// Toolbar Size owns the toolbar region height; the theme only chooses the regular-size style.
    private func applyToolbarStyle(_ panels: PanelSettings) {
        let style: NSWindow.ToolbarStyle = switch panels.toolbarSize {
        case .compact: .unifiedCompact
        case .regular: panels.workspaceAppearance.theme.usesNativeStyle ? .unified : .automatic
        case .large: .expanded
        }
        if window.toolbarStyle != style { window.toolbarStyle = style }
    }

    private func applyChromeSettings(_ panels: PanelSettings) {
        workspaceController?.setFunctionBarVisible(panels.showFunctionBar)
        if panels.showCommandLine {
            commandLineTemporarilyRevealed = false
        }
        workspaceController?.setCommandLineVisible(panels.showCommandLine || commandLineTemporarilyRevealed)
        workspaceController?.applyChromeSettings(panels)

        let uiTypography = UITypography(panels)
        let functionFontSize: CGFloat = switch panels.functionBarSize {
        case .compact: max(10, uiTypography.small.pointSize)
        case .regular: uiTypography.regular.pointSize
        case .large: min(20, uiTypography.regular.pointSize + 2)
        }
        let functionFont = uiTypography.regular.withSize(functionFontSize)
        let functionControlSize: NSControl.ControlSize = switch panels.functionBarSize {
        case .compact: .small
        case .regular: .regular
        case .large: .large
        }
        if let functionBarView {
            for case let button as NSButton in functionBarView.arrangedSubviews {
                button.font = functionFont
                button.controlSize = functionControlSize
            }
        }

        if let toolbar = window?.toolbar {
            let shouldBeVisible = panels.toolbarDisplayMode != .hidden
            if toolbar.isVisible != shouldBeVisible {
                toolbar.isVisible = shouldBeVisible
            }
            // The compact style forces icon-only items, so the display mode is restored after the style.
            applyToolbarStyle(panels)
            toolbar.displayMode = panels.toolbarDisplayMode == .iconAndLabel ? .iconAndLabel : .iconOnly
            // AppKit resizes item controls for the new style during layout; flush it so the sizes below win.
            window.layoutIfNeeded()
            let symbolConfig = toolbarSymbolConfiguration(for: panels.toolbarSize)
            let toolbarControlSize = self.toolbarControlSize(for: panels.toolbarSize)
            for item in toolbar.items {
                if let segmented = item.view as? NSSegmentedControl {
                    segmented.controlSize = toolbarControlSize
                    continue
                }
                let id = CommandID(item.itemIdentifier.rawValue)
                if let symbol = commandRegistry.command(id: id)?.symbolName,
                   let baseImage = NSImage(systemSymbolName: symbol, accessibilityDescription: item.label) {
                    let configured = baseImage.withSymbolConfiguration(symbolConfig) ?? baseImage
                    item.image = configured
                    if let button = item.view as? NSButton
                        ?? (item.view === operationsToolbarContainer ? operationsToolbarButton : nil) {
                        button.image = configured
                        button.controlSize = toolbarControlSize
                    }
                }
            }
        }
    }

    @objc func toggleUserCommandBar(_ sender: Any?) {
        let visible = userCommandBar.view.isHidden
        workspaceController.setButtonBarVisible(visible)
        UserDefaults.standard.set(visible, forKey: "WscommanderShowUserCommandBar")
        (sender as? NSMenuItem)?.state = visible ? .on : .off
    }

    private func openCommandLineItem(_ url: URL) {
        var isDirectory = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            activePane.setStatus(String.localizedStringWithFormat(
                String(localized: "Command target no longer exists: %1$@"), url.path
            ))
            return
        }
        if isDirectory.boolValue { activePane.goToLocation(.local(url)) }
        else if ArchiveFormat.isArchiveFilename(url) { activePane.goToLocation(.archive(archiveURL: url, innerPath: "")) }
        else { _ = applicationLauncher.open(url) }
    }

    private func handleNonLocalCommand(_ command: String) -> Bool {
        let start = activePane.navigation.location
        guard case .local = start else {
            let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed == "cd" || trimmed.hasPrefix("cd ") else {
                commandLineBar.setCommandStatus(String(localized: "Shell commands are unavailable for this location.", comment: "Command line status when only cd is supported."))
                return true
            }
            let argument = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !argument.isEmpty else {
                commandLineBar.setCommandStatus(String(localized: "Enter a directory name after cd.", comment: "Command line status when cd has no argument."))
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
                            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: String(localized: "No directory named \(component).", comment: "Command line cd error for a missing directory.")])
                        }
                        location = next
                    }
                    guard let self, self.activePane === pane, pane.navigation.location == start else { return }
                    pane.goToLocation(location)
                } catch {
                    self?.commandLineBar.setCommandStatus(String(localized: "cd failed: \(error.localizedDescription)", comment: "Command line cd failure status."))
                }
            }
            return true
        }
        return false
    }

    func userCommandParameters() -> UserCommandParameters? {
        // A virtual tab has no working directory for relative command parameters.
        guard !activePane.isShowingSearchResults, case .local(let source) = activePane.navigation.location else { return nil }
        let target: String?
        if !otherPane.isShowingSearchResults, case .local(let url) = otherPane.navigation.location { target = url.path }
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
            activePane.setStatus(String.localizedStringWithFormat(
                String(localized: "Unknown or unavailable internal command: %1$@"), identifier
            ))
            return
        }
    }
    private func makeFunctionBar() -> NSStackView {
        let bar = NSStackView()
        functionBarView = bar
        bar.setAccessibilityIdentifier("commander-function-key-bar")
        bar.setAccessibilityLabel(String(localized: "Function key commands"))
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
            button.setAccessibilityHelp(button.toolTip)
            button.isEnabled = commandDispatcher.isAvailable(id)
            bar.addArrangedSubview(button)
        }
        return bar
    }
    @objc func targetSource(_ sender: Any?) {
        otherPane.goToLocation(activePane.navigation.location)
    }
    @objc func createPaneTab(_ sender: Any?) { activePane.createTab() }
    @objc func closeActiveTab(_ sender: Any?) { activePane.closeTab() }
    @objc func goToNextTab(_ sender: Any?) { activePane.selectNextTab() }
    @objc func goToPreviousTab(_ sender: Any?) { activePane.selectPreviousTab() }
    @objc func toggleOperations(_ sender: Any?) {
        operationPresenter.toggleOperations(in: window)
        if let panel = NSApp.windows.first(where: { $0.title == String(localized: "Operations") && $0.isVisible }) {
            WindowCentering.center(panel, on: window)
        }
    }

    @objc func goUp(_ sender: Any?) { activePane.goUp() }
    @objc func goHome(_ sender: Any?) { activePane.goHome() }
    @objc func goBack(_ sender: Any?) { activePane.goBack() }
    @objc func goForward(_ sender: Any?) { activePane.goForward() }
    @objc private func openLocation(_ sender: Any?) { activePane.focusPathField() }
    @objc func find(_ sender: Any?) {
        guard case .local(let root) = activePane.navigation.location else {
            activePane.setStatus(String(localized: "Find Files is available only for local locations."))
            return
        }
        let selectedDirectories = activePane.selectedEntries.filter(\.isDirectory)
        let selectedRoots = activePane.localURLs(for: selectedDirectories)
        if let searchWindowController {
            searchWindowController.setRoot(root)
            searchWindowController.setSelectedRoots(selectedRoots)
            searchWindowController.showWindow(self)
            WindowCentering.center(searchWindowController.window, on: window)
        } else {
            let controller = SearchWindowController(root: root, commandDispatcher: commandDispatcher)
            controller.feedHandler = { [weak self] results in
                guard let self, activePane.showSearchResults(results) else { return false }
                window.makeKeyAndOrderFront(nil)
                activePane.focusTable()
                return true
            }
            controller.revealHandler = { [weak self] fileURL in
                self?.activePane.reveal(fileURL)
            }
            controller.revealArchiveHandler = { [weak self] archiveURL, parentPath, entryName in
                self?.activePane.reveal(
                    entryNamed: entryName,
                    in: .archive(archiveURL: archiveURL, innerPath: parentPath)
                )
            }
            controller.setSelectedRoots(selectedRoots)
            controller.onOpenHelp = { [weak self] link in
                self?.showHelp(topic: link.topic, sectionAnchor: link.sectionAnchor)
            }
            searchWindowController = controller
            controller.showWindow(self)
            WindowCentering.center(controller.window, on: window)
        }
    }
    @objc private func refresh(_ sender: Any?) { activePane.refresh() }
    @objc private func copySelection(_ sender: Any? = nil) { copySelection() }
    @objc private func moveSelection(_ sender: Any? = nil) { moveSelection() }
    @objc private func renameSelection(_ sender: Any? = nil) { renameSelection() }
    @objc private func createFolder(_ sender: Any? = nil) { createFolder() }
    @objc private func trashSelection(_ sender: Any? = nil) { trashSelection() }
    @objc func batchRenameSelection(_ sender: Any?) {
        let selected = activePane.selectedEntries
        let selection = activePane.localURLs(for: selected)
        guard !selection.isEmpty, selection.count == selected.count else {
            activePane.setStatus(String(localized: "Batch Rename is available only for selected local files."))
            return
        }
        if let controller = batchRenameWindowController {
            if !controller.isRunning { controller.updateSelection(selection, searchSources: SearchSourcePins(selected)) }
            controller.showWindow(self)
            WindowCentering.center(controller.window, on: window)
            controller.window?.makeKeyAndOrderFront(self)
            return
        }
        let controller = BatchRenameWindowController(selection: selection, searchSources: SearchSourcePins(selected))
        controller.onDidApply = { [weak self] report in
            self?.recordSearchRenames(report)
            self?.leftPane.refresh()
            self?.rightPane.refresh()
        }
        controller.onOpenHelp = { [weak self] link in
            self?.showHelp(topic: link.topic, sectionAnchor: link.sectionAnchor)
        }
        batchRenameWindowController = controller
        controller.showWindow(self)
        WindowCentering.center(controller.window, on: window)
        controller.window?.makeKeyAndOrderFront(self)
    }
    private func recordSearchRenames(_ report: BatchRenameReport) {
        var replacements: [String: URL] = [:]
        for item in report.items where item.outcome == .completed {
            if let source = item.source, let destination = item.destination {
                replacements[source.standardizedFileURL.path] = destination
            }
        }
        leftPane.recordSearchRenames(replacements)
        rightPane.recordSearchRenames(replacements)
    }

    @objc func undoLastMultiRename(_ sender: Any?) {
        do {
            let report = try BatchRenameWindowController.undoLast()
            let restored = report.execution?.items.filter { $0.outcome == .completed }.count ?? 0
            let itemIssues = report.execution?.validationIssues.map(\.message) ?? []
            let conflicts = report.conflicts.map { "\($0.entry.newName): \($0.reason)" } + itemIssues
            let restoredStatus = String.localizedStringWithFormat(
                String(localized: "Undo restored %1$lld item(s)."), Int64(restored)
            )
            let conflictStatus = conflicts.isEmpty ? "" :
                String.localizedStringWithFormat(String(localized: " Conflicts: %1$@"), conflicts.joined(separator: "  "))
            activePane.setStatus(restoredStatus + conflictStatus)
            if restored > 0 {
                if let execution = report.execution { recordSearchRenames(execution) }
                leftPane.refresh()
                rightPane.refresh()
            }
        } catch {
            activePane.setStatus(String.localizedStringWithFormat(
                String(localized: "Could not undo the last multi-rename: %1$@"), error.localizedDescription
            ))
        }
    }
    // A selection, tab, or Lister navigation supersedes pending staging and launch failures.
    func invalidateFileOpenRequest(from pane: PaneViewController? = nil) {
        if let pane, fileOpenRequest?.pane !== pane { return }
        fileOpenRequest = nil
        automaticViewerHandoffID = nil
        builtInEdit = nil
    }

    private func beginFileOpen(in pane: PaneViewController, createsFile: Bool = false) -> FileOpenRequest? {
        guard ViewChangeTurn.origin() != .automation, !isTerminating, !pane.hasPendingLocationChange else { return nil }
        let request = FileOpenRequest(pane: pane, tabID: pane.tabs.activeID, location: pane.navigation.location,
                                      allowsExternal: createsFile || !pane.previewProvenance.selectionIsFromAutomation)
        fileOpenRequest = request
        builtInEdit = nil
        return request
    }

    private func isCurrentFileOpen(_ request: FileOpenRequest) -> Bool {
        !isTerminating && fileOpenRequest?.id == request.id && activePane === request.pane
            && request.pane.tabs.activeID == request.tabID && request.pane.navigation.location == request.location
            && !request.pane.hasPendingLocationChange
    }

    @objc func inspectSelectedFile(_ sender: Any?) {
        let pane = activePane
        guard let request = beginFileOpen(in: pane) else { return }
        let selected = pane.selectedEntries
        guard selected.count == 1, let entry = selected.first, !entry.isDirectory else {
            pane.setStatus(String(localized: "Select one file to inspect."))
            return
        }
        guard case .local(let url) = entry.reference else {
            stageForInspection(entry.reference, request: request)
            return
        }
        let preferences = settingsCoordinator.settings.viewerEditorTerminal
        if request.allowsExternal, case .application(let application) = preferences.viewer(for: url) {
            openFile(url, in: application, request: request) { [weak self] message in
                self?.openViewerFallback(for: url, request: request, excluding: application, after: message)
            }
        } else {
            let fallback: ((URL) -> Bool)?
            if request.allowsExternal, preferences.externalViewerFallback != nil || preferences.viewerReadOnlyFallback != nil {
                fallback = { [weak self] failedURL in
                    guard let self, self.isCurrentFileOpen(request) else { return false }
                    self.automaticViewerHandoffID = request.id
                    self.openViewerFallback(for: failedURL, request: request, excluding: nil, after: nil)
                    return true
                }
            } else {
                fallback = nil
            }
            presentInspector(for: url, orderedFileURLs: pane.orderedFileURLs, request: request,
                             initialView: request.allowsExternal ? nil : .text,
                             onAutomaticRenderFailure: fallback)
        }
    }

    private func stageForInspection(_ entry: PaneEntryReference, request: FileOpenRequest) {
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("wscommander-inspect-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            request.pane.setStatus(String.localizedStringWithFormat(
                String(localized: "Could not prepare inspection: %1$@"), error.localizedDescription
            ))
            return
        }
        let operation = PaneOperation.copy([entry], to: .local(staging)).withSettings(settingsCoordinator.settings.operations)
        operationPresenter.run(operation, in: window) { [weak self] report in
            guard let self, self.isCurrentFileOpen(request) else {
                try? FileManager.default.removeItem(at: staging)
                return
            }
            guard let item = report.items.first, item.outcome == .completed, case .local(let url)? = item.destination else {
                try? FileManager.default.removeItem(at: staging)
                switch report.items.first?.outcome {
                case .failed(let message), .unsupported(let message): request.pane.setStatus(message)
                case .cancelled: request.pane.setStatus(String(localized: "Operation cancelled."))
                default: request.pane.setStatus(String(localized: "Could not stage the selected file for viewing."))
                }
                return
            }
            self.inspectorStagingRoots.insert(staging)
            self.presentInspector(for: url, orderedFileURLs: [url], request: request,
                                  initialView: request.allowsExternal ? nil : .text)
        }
    }

    private func openViewerFallback(for url: URL, request: FileOpenRequest,
                                    excluding attempted: FileOpenApplication?, after message: String?) {
        guard isCurrentFileOpen(request), case .local = request.location else { return }
        let preferences = settingsCoordinator.settings.viewerEditorTerminal
        let showReadOnly: (String?) -> Void = { [weak self] failure in
            guard let self, self.isCurrentFileOpen(request) else { return }
            if let failure { request.pane.setStatus(failure) }
            self.presentInspector(for: url, orderedFileURLs: request.pane.orderedFileURLs, request: request,
                                  initialView: preferences.viewerReadOnlyFallback)
        }
        if request.allowsExternal, let fallback = preferences.externalViewerFallback,
           !FileApplicationCatalog.identifiesSameApplication(attempted, fallback) {
            openFile(url, in: fallback, request: request, isViewerFallback: true) { detail in
                showReadOnly(detail ?? message)
            }
        } else {
            showReadOnly(message)
        }
    }

    private func presentInspector(for url: URL, orderedFileURLs: [URL], request: FileOpenRequest,
                                  initialView: ReadOnlyFileView? = nil,
                                  onAutomaticRenderFailure: ((URL) -> Bool)? = nil) {
        guard isCurrentFileOpen(request) else { return }
        automaticViewerHandoffID = nil
        let format: ListerFormat? = initialView.map { $0 == .text ? .text : .hex }
        let controller: FileInspectorWindowController
        let viewSettings = settingsCoordinator.settings.viewerEditorTerminal
        if let existing = fileInspectorWindowController {
            controller = existing
            controller.applyViewerSettings(
                markdownImagePolicy: viewSettings.markdownImagePolicy,
                syntaxHighlightingEnabled: viewSettings.syntaxHighlightingEnabled
            )
            controller.inspect(url, orderedFileURLs: orderedFileURLs, initialFormat: format,
                               selectionIsFromAutomation: !request.allowsExternal,
                               onAutomaticRenderFailure: onAutomaticRenderFailure)
        } else {
            controller = FileInspectorWindowController(url: url, orderedFileURLs: orderedFileURLs,
                                                       commandDispatcher: commandDispatcher,
                                                       wordWrap: viewSettings.inspectorWordWrap,
                                                       fontSize: CGFloat(viewSettings.inspectorFontSize),
                                                       markdownImagePolicy: viewSettings.markdownImagePolicy,
                                                       syntaxHighlightingEnabled: viewSettings.syntaxHighlightingEnabled,
                                                       initialFormat: format,
                                                       selectionIsFromAutomation: !request.allowsExternal,
                                                       onAutomaticRenderFailure: onAutomaticRenderFailure)
            fileInspectorWindowController = controller
        }
        controller.onViewSettingsChanged = { [weak self, weak pane = request.pane] wordWrap, fontSize in
            guard let self else { return }
            var updated = self.settingsCoordinator.settings
            updated.viewerEditorTerminal.inspectorWordWrap = wordWrap
            updated.viewerEditorTerminal.inspectorFontSize = Double(fontSize)
            do {
                _ = try self.settingsCoordinator.replace(with: updated, changedKeys: [.viewerEditorTerminal])
            } catch {
                pane?.setStatus(error.localizedDescription)
            }
        }
        controller.onWillClose = { [weak self] in
            guard let self else { return }
            // The Lister closes when it hands off to the fallback application. Keep that request
            // current so a later launch error can still open the configured read-only view.
            if automaticViewerHandoffID == request.id {
                automaticViewerHandoffID = nil
            } else if fileOpenRequest?.id == request.id {
                invalidateFileOpenRequest()
            }
            removeInspectorStaging()
        }
        controller.showWindow(self)
        WindowCentering.center(controller.window, on: window)
        controller.window?.makeKeyAndOrderFront(self)
    }

    private func removeInspectorStaging() {
        for root in inspectorStagingRoots { try? FileManager.default.removeItem(at: root) }
        inspectorStagingRoots.removeAll()
    }

    private(set) lazy var textEditors = TextEditorCoordinator(actions: .init(
        fontSize: { [unowned self] in CGFloat(self.settingsCoordinator.settings.viewerEditorTerminal.inspectorFontSize) },
        wordWrap: { [unowned self] in self.settingsCoordinator.settings.viewerEditorTerminal.inspectorWordWrap },
        markdownImagePolicy: { [unowned self] in self.settingsCoordinator.settings.viewerEditorTerminal.markdownImagePolicy },
        syntaxHighlightingEnabled: { [unowned self] in self.settingsCoordinator.settings.viewerEditorTerminal.syntaxHighlightingEnabled },
        externalEditorConfigured: { [unowned self] in
            self.fileOpenRequest?.allowsExternal == true && self.builtInEdit?.externalApplication != nil
        },
        viewInLister: { [unowned self] url, hex in
            guard let request = self.currentBuiltInEdit(for: url) else { return }
            self.presentInspector(for: url, orderedFileURLs: [url], request: request,
                                  initialView: hex ? .hex : (request.allowsExternal ? nil : .text))
        },
        openExternally: { [unowned self] url in
            guard let request = self.currentBuiltInEdit(for: url), request.allowsExternal,
                  let application = self.builtInEdit?.externalApplication else { return }
            self.openFile(url, in: application, request: request) { message in
                if let message { request.pane.setStatus(message) }
            }
        },
        openWithDefaultApplication: { [unowned self] url in
            guard let request = self.currentBuiltInEdit(for: url) else { return }
            guard request.allowsExternal else {
                request.pane.setStatus(String(localized: "Select the file in the pane before opening it in another application."))
                return
            }
            // This action is available only from the user's explicit choice in the editor sheet.
            guard let appURL = NSWorkspace.shared.urlForApplication(toOpen: url),
                  let application = FileApplicationCatalog.application(at: appURL) else {
                request.pane.setStatus(String(localized: "No default application is available for this file."))
                return
            }
            self.openFile(url, in: application, request: request) { message in
                if let message { request.pane.setStatus(message) }
            }
        }
    ))

    private func currentBuiltInEdit(for url: URL) -> FileOpenRequest? {
        guard let request = fileOpenRequest, isCurrentFileOpen(request),
              builtInEdit?.url == TextEditorCoordinator.key(for: url) else { return nil }
        return request
    }

    @objc func editSelectedFile(_ sender: Any?) {
        let pane = activePane
        guard let request = beginFileOpen(in: pane) else { return }
        guard let entry = pane.selectedEntries.first, !entry.isDirectory, case .local(let url) = entry.reference else {
            pane.setStatus(String(localized: "Edit is available only for local files."))
            return
        }
        routeEditor(for: url, request: request)
    }

    private func routeEditor(for url: URL, request: FileOpenRequest) {
        guard isCurrentFileOpen(request) else { return }
        if let existing = textEditors.controller(for: url) {
            existing.present()
            return
        }
        let preferences = settingsCoordinator.settings.viewerEditorTerminal
        if request.allowsExternal, case .application(let application) = preferences.editor(for: url) {
            openFile(url, in: application, request: request) { [weak self] message in
                self?.openEditorFallback(for: url, request: request, after: message)
            }
        } else {
            openInBuiltInEditor(url, request: request,
                                externalApplication: request.allowsExternal ? preferences.configuredEditorApplication : nil)
        }
    }

    private func openEditorFallback(for url: URL, request: FileOpenRequest, after message: String?) {
        guard isCurrentFileOpen(request) else { return }
        if let message { request.pane.setStatus(message) }
        if !presentEditorReadOnlyFallback(for: url, request: request) {
            openInBuiltInEditor(url, request: request, externalApplication: nil)
        }
    }

    private func presentEditorReadOnlyFallback(for url: URL, request: FileOpenRequest) -> Bool {
        guard isCurrentFileOpen(request), let mode = settingsCoordinator.settings.viewerEditorTerminal.editorReadOnlyFallback else { return false }
        presentInspector(for: url, orderedFileURLs: [url], request: request, initialView: mode)
        return true
    }

    private func openInBuiltInEditor(_ url: URL, request: FileOpenRequest, externalApplication: FileOpenApplication?) {
        builtInEdit = (TextEditorCoordinator.key(for: url), externalApplication)
        textEditors.open(url, parent: window, mayPresent: { [weak self] in
            self?.isCurrentFileOpen(request) == true
        }, onOpenFailure: { [weak self] failedURL, _ in
            guard let self, self.isCurrentFileOpen(request) else { return true }
            return self.presentEditorReadOnlyFallback(for: failedURL, request: request)
        }) { [weak self] message in
            guard let self, self.isCurrentFileOpen(request) else { return }
            request.pane.setStatus(message)
        }
    }

    private func openFile(_ url: URL, in application: FileOpenApplication, request: FileOpenRequest,
                          isViewerFallback: Bool = false, onFailure: @escaping (String?) -> Void) {
        guard isCurrentFileOpen(request), request.allowsExternal, case .local = request.location else { return }
        let file = url.resolvingSymlinksInPath()
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            onFailure(String(localized: "The selected file is unavailable."))
            return
        }
        guard let applicationURL = FileApplicationCatalog.url(for: application) else {
            onFailure(String(localized: "Application “\(application.bundleIdentifier)” is unavailable."))
            return
        }
        if isViewerFallback,
           application.bundleIdentifier.caseInsensitiveCompare(FileOpenApplication.previewBundleIdentifier) == .orderedSame,
           !FileApplicationCatalog.previewSupports(file, applicationURL: applicationURL) {
            onFailure(nil)
            return
        }
        applicationLauncher.open([url], withApplicationAt: applicationURL) { [weak self] error in
            guard let error else { return }
            Task { @MainActor [weak self] in
                guard let self, self.isCurrentFileOpen(request) else { return }
                let name = FileApplicationCatalog.name(at: applicationURL)
                onFailure(String(localized: "“\(name)” could not open the file. \(error.localizedDescription)"))
            }
        }
    }

    @objc func createTextFile(_ sender: Any?) {
        let pane = activePane
        guard canReceiveFiles(pane) else { return }
        guard let request = beginFileOpen(in: pane, createsFile: true) else { return }
        guard case .local(let directory) = request.location else {
            pane.setStatus(String(localized: "New text files can only be created in local folders."))
            return
        }
        promptForName(title: String(localized: "New Text File"),
                      message: String(localized: "Enter a file name."),
                      initialValue: String(localized: "New Text File.txt")) { [weak self] value in
            guard let self else { return }
            guard self.isCurrentFileOpen(request), let value,
                  let name = self.validName(value, in: pane) else {
                self.activePane.focusTable()
                return
            }
            let url = directory.appendingPathComponent(name)
            let descriptor = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL, mode_t(S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH))
            guard descriptor >= 0 else {
                pane.setStatus(String.localizedStringWithFormat(
                    String(localized: "Could not create %1$@; an item with that name may already exist."), name
                ))
                self.activePane.focusTable()
                return
            }
            guard Darwin.close(descriptor) == 0 else {
                pane.setStatus(String.localizedStringWithFormat(
                    String(localized: "Could not finish creating %1$@."), name
                ))
                self.activePane.focusTable()
                return
            }
            pane.refresh(selecting: name, origin: .user)
            self.routeEditor(for: url, request: request)
        }
    }

    @objc func toggleBranchView(_ sender: Any?) { activePane.toggleBranchView(selectedOnly: false) }
    @objc func toggleSelectedBranchView(_ sender: Any?) { activePane.toggleBranchView(selectedOnly: true) }
    @objc func toggleQuickViewPane(_ sender: Any?) {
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
        // Only the user opens this pane (a client's command is refused): what is under the
        // cursor now is shown, whoever put the cursor there.
        activePane.userRequestedPreview()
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
    func scheduleQuickViewUpdate() {
        guard quickViewController != nil else { return }
        quickViewUpdateWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let quickView = self.quickViewController else { return }
            // Asked when the preview is drawn, not when it was scheduled: an automation client
            // may have moved the cursor in between. Quick Look requests what an HTML file
            // refers to, so the entry a client put under the cursor is not handed to it. The
            // preview shows that it is paused until the user moves the cursor or the selection.
            if self.activePane.previewProvenance.isPausedByAutomation {
                quickView.showPausedByAutomation()
            } else {
                quickView.show(self.activePane.cursorEntry)
            }
        }
        quickViewUpdateWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    @objc func revealInFinder(_ sender: Any?) {
        let selected = activePane.localURLs(for: activePane.selectedEntries)
        let urls: [URL]
        if selected.count == activePane.selectedEntries.count && !selected.isEmpty { urls = selected }
        else if case .local(let url) = activePane.navigation.location { urls = [url] }
        else { activePane.setStatus(String(localized: "Finder reveal is available only for local locations.")); return }
        applicationLauncher.revealInFinder(urls)
    }

    @objc func openInTerminal(_ sender: Any?) {
        guard case .local(let location) = activePane.terminalLocation else {
            activePane.setStatus(String(localized: "Terminal is available only for local locations."))
            return
        }
        let bundleID = settingsCoordinator.settings.viewerEditorTerminal.terminalBundleIdentifier
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            activePane.setStatus(String(localized: "The configured terminal application is not installed."))
            return
        }
        applicationLauncher.open([location], withApplicationAt: terminal) { [weak self] error in
            guard let error else { return }
            Task { @MainActor [weak self] in
                self?.activePane.setStatus(String.localizedStringWithFormat(
                    String(localized: "Could not open terminal: %1$@"), error.localizedDescription
                ))
            }
        }
    }

    @objc func shareSelection(_ sender: Any?) { activePane.presentSharePicker() }

    func setHiddenFiles(_ visible: Bool, sender: Any?) {
        do {
            let change = try settingsCoordinator.update(.setShowHiddenFiles(visible))
            if let item = sender as? NSMenuItem {
                item.state = change.settings.general.showHiddenFiles ? .on : .off
            }
        } catch {
            settingsCoordinator.onPersistenceError?(error)
        }
    }

    @objc func sortAscending(_ sender: Any?) { setSort(.nameAscending) }
    @objc func sortDescending(_ sender: Any?) { setSort(.nameDescending) }

    private func setSort(_ value: DirectorySort) {
        activePane.sort = value
        persistWorkspace()
    }

    private func canReceiveFiles(_ pane: PaneViewController) -> Bool {
        guard !pane.isShowingSearchResults else {
            activePane.setStatus(String(localized: "Exit Search in the destination pane first."))
            return false
        }
        return true
    }

    func copySelection() {
        guard canReceiveFiles(otherPane) else { return }
        guard !isTerminating else { return }
        let sourcePane = activePane
        let selected = sourcePane.selectedEntries
        guard !selected.isEmpty else { sourcePane.setStatus(String(localized: "Select one or more items to copy.")); return }
        if promptForTransferDestination(.copy, entries: selected) { return }
        let destination = otherPane.navigation.location
        let operation = PaneOperation.copy(selected.map(\.reference), to: destination).pinning(SearchSourcePins(selected))
        if !commandDispatcher.isInvokingForAutomation,
           case .local(let sourceFolder) = sourcePane.navigation.location, case .local(let folder) = destination {
            submitUserCopy(operation, sourceFolder: sourceFolder, destination: .intoDirectory(folder), action: .confirm, from: sourcePane)
        } else {
            runUserTransfer(operation, from: sourcePane)
        }
    }

    func moveSelection() {
        guard canReceiveFiles(otherPane) else { return }
        guard !isTerminating else { return }
        guard activePane.currentCapabilities.contains(.write) else { activePane.setStatus(String(localized: "This location is read-only.")); return }
        let selected = activePane.selectedEntries
        guard !selected.isEmpty else { activePane.setStatus(String(localized: "Select one or more items to move.")); return }
        if promptForTransferDestination(.move, entries: selected) { return }
        runUserTransfer(.move(selected.map(\.reference), to: otherPane.navigation.location).pinning(SearchSourcePins(selected)), from: activePane)
    }

    /// A search tab's underlying folder need not contain any selected item.
    static func transferDestination(_ input: String, sources: [URL], relativeTo folder: URL,
                                    fromSearch: Bool) throws -> TransferDestination {
        var base = folder
        if fromSearch, let first = sources.first {
            base = first.deletingLastPathComponent()
            let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty, !text.hasPrefix("/"), text != "~", !text.hasPrefix("~/"),
               sources.contains(where: { $0.deletingLastPathComponent().path != base.path }) {
                throw CocoaError(.fileWriteInvalidFileName, userInfo: [
                    NSLocalizedDescriptionKey: String(localized: "Enter an absolute destination for items from different folders.")
                ])
            }
        }
        return try TransferDestinationResolver.resolve(input, sources: sources, relativeTo: base,
                                                       homeDirectory: URL(fileURLWithPath: NSHomeDirectory()))
    }

    /// Shows the F5/F6 destination sheet for local-to-local transfers; returns `false` to transfer to the other pane directly.
    private func promptForTransferDestination(_ kind: PaneOperationKind, entries: [PaneEntry]) -> Bool {
        let sources = activePane.localURLs(for: entries)
        guard settingsCoordinator.settings.operations.confirmTransferDestination,
              case .local(let folder) = activePane.navigation.location,
              case .local(let otherFolder) = otherPane.navigation.location,
              sources.count == entries.count else { return false }
        let message: String
        if kind == .copy {
            message = entries.count == 1
                ? String.localizedStringWithFormat(String(localized: "Copy “%1$@” to:"), entries[0].name)
                : String.localizedStringWithFormat(String(localized: "Copy %1$lld items to:"), Int64(entries.count))
        } else {
            message = entries.count == 1
                ? String.localizedStringWithFormat(String(localized: "Move/Rename “%1$@” to:"), entries[0].name)
                : String.localizedStringWithFormat(String(localized: "Move/Rename %1$lld items to:"), Int64(entries.count))
        }
        let text = otherFolder.path.hasSuffix("/") ? otherFolder.path : otherFolder.path + "/"
        let sourcePane = activePane
        let pins = SearchSourcePins(entries)
        let mayUseDirectCopy = kind == .copy && !sourcePane.isShowingSearchResults && !commandDispatcher.isInvokingForAutomation
        TransferDestinationSheet.present(
            on: window, message: message, confirmTitle: kind == .copy ? String(localized: "Copy") : String(localized: "Move"),
            text: text, selection: NSRange(location: 0, length: (text as NSString).length),
            resolve: { input in
                try Self.transferDestination(input, sources: sources, relativeTo: folder, fromSearch: !pins.isEmpty)
            },
            submit: { [weak self, weak sourcePane] destination, action in
                guard let sourcePane else { return }
                let operation = TransferDestinationResolver.operation(kind, sources: sources, destination: destination).pinning(pins)
                if mayUseDirectCopy {
                    self?.submitUserCopy(operation, sourceFolder: folder, destination: destination, action: action, from: sourcePane)
                } else {
                    self?.runUserTransfer(operation, action: action, from: sourcePane)
                }
            }
        )
        return true
    }

    private func submitUserCopy(_ operation: PaneOperation, sourceFolder: URL, destination: TransferDestination,
                                action: TransferDestinationSheet.Action, from sourcePane: PaneViewController) {
        guard !sourcePane.isShowingSearchResults, let readPaths = userCommandBar.captureDirectCopyPaths() else {
            runUserTransfer(operation, action: action, from: sourcePane)
            return
        }
        let helper = directCopyHelper
        runUserTransfer(operation, action: action, from: sourcePane, prepare: { operation in
            let paths = await readPaths()
            let route = try await Task.detached(priority: .userInitiated) {
                try DirectCopyRoute.resolve(paths: paths, source: sourceFolder, destination: destination)
            }.value
            guard let route else { return operation }
            // Compare the spelling the helper will use. Swift String equality also considers
            // some names with different filesystem bytes equal.
            let name: String?
            if case .item(let url) = destination, case .local(let source) = operation.sources.first,
               !source.lastPathComponent.utf8.elementsEqual(url.lastPathComponent.utf8) {
                name = url.lastPathComponent
            } else {
                name = operation.name
            }
            return Self.directCopyOperation(operation, route: route, sourceFolder: sourceFolder, helper: helper, name: name)
        })
    }

    private func copyUsingButton(routePath: String, selection: UserCommandParameters) {
        guard canReceiveFiles(otherPane) else { return }
        guard !isTerminating, let source = selection.sourcePath, let target = selection.targetPath else { return }
        let sourceFolder = URL(fileURLWithPath: source, isDirectory: true)
        let folder = URL(fileURLWithPath: target, isDirectory: true)
        let references = selection.selectedPaths.map { PaneEntryReference.local(URL(fileURLWithPath: $0)) }
        let helper = directCopyHelper
        runUserTransfer(.copy(references, to: .local(folder)), from: activePane, prepare: { operation in
            let route = try await Task.detached(priority: .userInitiated) { try DirectCopyRoute(path: routePath) }.value
            return Self.directCopyOperation(operation, route: route, sourceFolder: sourceFolder, helper: helper)
        })
    }

    private static func directCopyOperation(_ copy: PaneOperation, route: DirectCopyRoute, sourceFolder: URL,
                                           helper: URL?, name: String? = nil) -> PaneOperation {
        PaneOperation(id: copy.id, kind: .copy, sources: copy.sources, destination: copy.destination, name: name,
                      settings: copy.settings, directCopy: DirectCopyPlan(route: route, sourceFolder: sourceFolder, helper: helper))
    }

    private func runUserTransfer(_ operation: PaneOperation, action: TransferDestinationSheet.Action = .confirm,
                                 from sourcePane: PaneViewController,
                                 prepare: ((PaneOperation) async throws -> PaneOperation)? = nil) {
        guard !isTerminating else { return }
        let operation = operation.withSettings(settingsCoordinator.settings.operations)
        operationPresenter.runUserTransfer(operation, action: action, in: window, prepare: prepare,
            onStatus: { [weak sourcePane] in sourcePane?.setStatus($0) }
        ) { [weak self, weak sourcePane] report, presentsSummary, directCopyDestination in
            self?.finishPaneOperation(report, presentsSummary: presentsSummary, statusPane: sourcePane,
                directCopyDestination: directCopyDestination)
        }
    }
    private struct ClipboardPayload: Codable {
        let references: [PaneEntryReference]
        let cut: Bool
        var searchSources: SearchSourcePins?
    }

    func writeClipboard(from pane: PaneViewController, cutting: Bool) {
        let entries = pane.selectedEntries
        guard !entries.isEmpty else { pane.setStatus(String(localized: "Select one or more items first.")); return }
        let references = entries.map(\.reference)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let customType = NSPasteboard.PasteboardType("com.wscommander.pane-entry-references")
        do {
            let data = try JSONEncoder().encode(ClipboardPayload(references: references, cut: cutting, searchSources: SearchSourcePins(entries)))
            let urls = entries.compactMap { entry -> NSURL? in
                guard case .local(let url) = entry.reference else { return nil }
                return url as NSURL
            }
            if !urls.isEmpty { pasteboard.writeObjects(urls) }
            pasteboard.setData(data, forType: customType)
            pasteboard.setString(entries.map(\.name).joined(separator: "\n"), forType: .string)
            clipboardCutReferences = cutting ? references : []
            [leftPane, rightPane].forEach { $0.setCutEntries(clipboardCutReferences) }
            let status = cutting
                ? String.localizedStringWithFormat(String(localized: "Marked %1$lld item(s) for moving."), Int64(entries.count))
                : String.localizedStringWithFormat(String(localized: "Copied %1$lld item(s) to the clipboard."), Int64(entries.count))
            pane.setStatus(status)
        } catch {
            pane.setStatus(String.localizedStringWithFormat(
                String(localized: "Could not copy selection: %1$@"), error.localizedDescription
            ))
        }
    }

    func pasteClipboard(into pane: PaneViewController, forceMove: Bool) {
        guard canReceiveFiles(pane) else { return }
        let pasteboard = NSPasteboard.general
        let customType = NSPasteboard.PasteboardType("com.wscommander.pane-entry-references")
        let clipboardData = pasteboard.data(forType: customType)
        var references: [PaneEntryReference] = []
        var cut = false
        var pins = SearchSourcePins()
        if let clipboardData, let payload = try? JSONDecoder().decode(ClipboardPayload.self, from: clipboardData) {
            references = payload.references
            cut = payload.cut
            pins = payload.searchSources ?? [:]
        } else if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            references = urls.map(PaneEntryReference.local)
        }
        guard !references.isEmpty else { pane.setStatus(String(localized: "The clipboard does not contain files.")); return }
        let completion: ((PaneOperationReport) -> Void)? = cut ? { [weak self] report in
            guard let self, !report.wasCancelled, !report.items.isEmpty,
                  report.items.allSatisfy({ $0.outcome == .completed }),
                  pasteboard.data(forType: customType) == clipboardData else { return }
            self.clipboardCutReferences = []
            [self.leftPane, self.rightPane].forEach { $0.clearCutEntries() }
            pasteboard.clearContents()
        } : nil
        enqueueDrop(references, to: pane.navigation.location, move: forceMove || cut, pane: pane, searchSources: pins,
                    afterCompletion: completion)
    }

    private func enqueueDrop(_ references: [PaneEntryReference], to destination: PaneLocation, move: Bool,
                             pane: PaneViewController, searchSources: SearchSourcePins, afterCompletion: ((PaneOperationReport) -> Void)? = nil) {
        if case .archive(let archiveURL, _) = destination,
           (try? ArchiveFormat.detect(at: archiveURL))?.isModifiable != true {
            pane.setStatus(String(localized: "This archive format is read-only; choose a writable archive, local, or remote destination."))
            let alert = NSAlert()
            alert.messageText = String(localized: "Archive format is read-only")
            alert.informativeText = String(localized: "Choose a writable archive, local, or remote destination for this transfer.")
            alert.beginSheetModal(for: window, completionHandler: nil)
            return
        }
        let operation = move ? PaneOperation.move(references, to: destination) : .copy(references, to: destination)
        run(operation.pinning(searchSources), afterRefresh: afterCompletion)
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
                                                       userInfo: [NSLocalizedDescriptionKey: String(localized: "The entry could not be materialized.", comment: "Drag file-promise failure.")]))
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

    @objc func toggleShowOnlySelected(_ sender: Any?) {
        let enabled = !activePane.isShowingOnlySelected
        activePane.setShowOnlySelected(enabled)
        (sender as? NSMenuItem)?.state = enabled ? .on : .off
    }
    @objc func restoreSelectedView(_ sender: Any?) {
        activePane.setShowOnlySelected(false)
        commandMenuBuilder?.menuItem(for: "mark.showOnlySelected")?.state = .off
    }

    @objc func compareDirectories(_ sender: Any?) {
        guard !leftPane.isShowingSearchResults, !rightPane.isShowingSearchResults,
              case .local(let left) = leftPane.navigation.location,
              case .local(let right) = rightPane.navigation.location else {
            activePane.setStatus(String(localized: "Compare Directories is available only for local directories."))
            return
        }
        let sizes = NSButton(checkboxWithTitle: String(localized: "Compare file sizes"), target: nil, action: nil)
        let contents = NSButton(checkboxWithTitle: String(localized: "Compare file contents when sizes match"), target: nil, action: nil)
        let options = NSStackView(views: [sizes, contents])
        options.orientation = .vertical
        options.alignment = .leading
        options.spacing = 6
        options.layoutSubtreeIfNeeded()
        let optionsFit = options.fittingSize
        options.frame = NSRect(x: 0, y: 0, width: max(300, ceil(optionsFit.width)), height: ceil(optionsFit.height))
        let alert = NSAlert()
        alert.messageText = String(localized: "Compare Directories")
        alert.informativeText = String(localized: "Mark unique and newer files in both panes. Directory contents are not traversed.")
        alert.accessoryView = options
        alert.addButton(withTitle: String(localized: "Compare"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            do {
                let result = try DirectorySync().compare(left: left, right: right, recursive: false,
                                                         compareContents: contents.state == .on)
                let marks = result.selectionMarks(compareSizes: sizes.state == .on,
                                                  compareContents: contents.state == .on)
                self.leftPane.markEntries(named: marks.leftNames)
                self.rightPane.markEntries(named: marks.rightNames)
                let summary = String.localizedStringWithFormat(
                    String(localized: "Left marked: %1$lld; right marked: %2$lld."),
                    Int64(marks.leftNames.count), Int64(marks.rightNames.count)
                )
                self.leftPane.setStatus(summary)
                let notice = NSAlert()
                notice.messageText = String(localized: "Directory comparison complete")
                notice.informativeText = summary
                notice.beginSheetModal(for: self.window)
            } catch {
                self.activePane.setStatus(String.localizedStringWithFormat(
                    String(localized: "Could not compare directories: %1$@"), error.localizedDescription
                ))
            }
        }
    }


    func packSelection() {
        guard canReceiveFiles(otherPane) else { return }
        let entries = activePane.selectedEntries
        guard !entries.isEmpty else {
            activePane.setStatus(String(localized: "Select one or more items to pack."))
            return
        }
        let sources = entries.compactMap { entry -> PaneEntryReference? in
            guard case .local = entry.reference else { return nil }
            return entry.reference
        }
        guard sources.count == entries.count else {
            activePane.setStatus(String(localized: "Pack is currently available for local selections."))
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
                ).pinning(SearchSourcePins(entries)))
            }
        }
    }

    func unpackSelection() {
        guard canReceiveFiles(otherPane) else { return }
        let entries = activePane.selectedEntries
        let archives = entries.compactMap { entry -> PaneEntryReference? in
            guard case .local(let url) = entry.reference, ArchiveFormat.isArchiveFilename(url) else { return nil }
            return .archive(archiveURL: url, path: "")
        }
        guard !archives.isEmpty else {
            activePane.setStatus(String(localized: "Select one or more local archives to unpack."))
            return
        }
        promptForUnpackOptions { [weak self] options in
            guard let self else { return }
            self.run(PaneOperation.extract(archives, to: self.otherPane.navigation.location, options: options).pinning(SearchSourcePins(entries)))
        }
    }

    private func promptForArchiveOptions(
        availableFormats: Set<ArchiveFormat>,
        completion: @escaping (String?, ArchivePackOptions) -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Pack Selection")
        alert.informativeText = String(localized: "Choose an archive format and packing options.")
        alert.addButton(withTitle: String(localized: "Pack"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let name = NSTextField(string: String(localized: "Archive.zip", comment: "Suggested archive filename."))
        name.setAccessibilityIdentifier("pack-archive-name")
        name.widthAnchor.constraint(equalToConstant: 340).isActive = true
        let formatChoice = NSPopUpButton()
        formatChoice.setAccessibilityIdentifier("pack-format")
        let formats: [ArchiveFormat] = [.zip, .tar, .tarGzip, .tarXZ, .tarBzip2, .sevenZip]
            .filter(availableFormats.contains)
        for format in formats {
            formatChoice.addItem(withTitle: packFormatTitle(format))
            formatChoice.lastItem?.representedObject = format
        }
        let compression = NSPopUpButton()
        compression.addItems(withTitles: [String(localized: "Deflate", comment: "ZIP compression method in the Pack dialog."), String(localized: "Store", comment: "ZIP compression method in the Pack dialog.")])
        compression.setAccessibilityIdentifier("pack-compression")
        compression.target = self
        formatChoice.target = self
        formatChoice.action = #selector(packFormatChanged(_:))
        packCompressionChoice = compression
        compression.isEnabled = (formats.first == .zip)

        let move = NSButton(checkboxWithTitle: String(localized: "Move to archive"), target: nil, action: nil)
        move.setAccessibilityIdentifier("pack-move")
        let separate = NSButton(checkboxWithTitle: String(localized: "Create separate archive for each selected item"), target: nil, action: nil)
        separate.setAccessibilityIdentifier("pack-separate")
        let includeSubdirectories = NSButton(checkboxWithTitle: String(localized: "Include subdirectories"), target: nil, action: nil)
        includeSubdirectories.setAccessibilityIdentifier("pack-include-subdirectories")
        includeSubdirectories.state = .on

        let formatRow = NSStackView(views: [formatChoice, compression])
        formatRow.orientation = .horizontal
        formatRow.spacing = 8
        let accessory = NSStackView(views: [name, formatRow, move, separate, includeSubdirectories])
        accessory.orientation = .vertical
        accessory.alignment = .leading
        accessory.spacing = 8
        accessory.layoutSubtreeIfNeeded()
        let accessoryFit = accessory.fittingSize
        accessory.frame = NSRect(x: 0, y: 0, width: max(340, ceil(accessoryFit.width)), height: ceil(accessoryFit.height))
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
        alert.messageText = String(localized: "Unpack Archives")
        alert.informativeText = String(localized: "Choose where archive contents are unpacked and which names to include.")
        alert.addButton(withTitle: String(localized: "Unpack"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let separate = NSButton(checkboxWithTitle: String(localized: "Unpack each archive to a separate subdirectory"), target: nil, action: nil)
        separate.setAccessibilityIdentifier("unpack-separate-subdirectories")
        let fileMask = NSTextField(string: "*")
        fileMask.setAccessibilityIdentifier("unpack-file-mask")
        fileMask.placeholderString = String(localized: "File mask (for example *.txt;*.md)")
        fileMask.widthAnchor.constraint(equalToConstant: 340).isActive = true
        let accessory = NSStackView(views: [separate, fileMask])
        accessory.orientation = .vertical
        accessory.alignment = .leading
        accessory.spacing = 8
        accessory.layoutSubtreeIfNeeded()
        let accessoryFit = accessory.fittingSize
        accessory.frame = NSRect(x: 0, y: 0, width: max(340, ceil(accessoryFit.width)), height: ceil(accessoryFit.height))
        alert.accessoryView = accessory
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            completion(ArchiveUnpackOptions(
                separateSubdirectories: separate.state == .on,
                fileMask: fileMask.stringValue
            ))
        }
    }

    func renameSelection() {
        let pane = activePane
        let selected = pane.selectedEntries
        guard pane.currentCapabilities.contains(.rename) else { pane.setStatus(String(localized: "This location is read-only.")); return }
        guard selected.count == 1, let entry = selected.first else {
            pane.setStatus(String(localized: "Select exactly one item to rename."))
            return
        }
        let tab = pane.tabs.activeID
        let location = pane.navigation.location
        Task { [weak self, weak pane] in
            guard let self, let pane else { return }
            do {
                let source = try await InteractiveRenameSource(capturing: entry)
                guard !isTerminating, activePane === pane,
                      pane.showsRenameOrigin(tab: tab, location: location) else { return }
                TransferDestinationSheet.present(on: window,
                    message: String.localizedStringWithFormat(String(localized: "Rename “%1$@” to:"), entry.name),
                    confirmTitle: String(localized: "Rename"), text: entry.name,
                    selection: TransferDestinationResolver.editableNameRange(entry.name, isDirectory: entry.isDirectory),
                    isRename: true
                ) { [weak self] name in
                    guard let self, !name.utf8.elementsEqual(entry.name.utf8) else { return nil }
                    do { try source.validateName(name) }
                    catch { return error.localizedDescription }
                    self.operationPresenter.renameInteractively(source, to: name, settings: self.settingsCoordinator.settings.operations,
                                                                in: self.window) { [weak self] report in
                        self?.finishInteractiveRename(report, tab: tab, location: location)
                    }
                    return nil
                }
            } catch {
                if pane.showsRenameOrigin(tab: tab, location: location) { pane.setStatus(error.localizedDescription) }
            }
        }
    }

    private func finishInteractiveRename(_ report: PaneOperationReport, tab: UUID, location: PaneLocation) {
        guard let item = report.items.first else { return }
        let panes = [leftPane, rightPane].compactMap { $0 }
        let origin = panes.first { $0.showsRenameOrigin(tab: tab, location: location) }
        if item.outcome == .completed, let destination = item.destination {
            if case .local(let source) = item.source, case .local(let renamed) = destination {
                for pane in panes { pane.recordSearchRenames([source.standardizedFileURL.path: renamed]) }
            }
            origin?.refreshAfterRename(selecting: destination)
            let parent: PaneLocation = switch destination {
            case .local(let url): .local(url.deletingLastPathComponent().standardizedFileURL)
            case .archive(let url, let path):
                .archive(archiveURL: url, innerPath: (path as NSString).deletingLastPathComponent)
            case .remote(let profile, let path):
                .remote(profileID: profile, path: (path as NSString).deletingLastPathComponent)
            }
            for pane in panes where pane !== origin && (pane.navigation.location == parent || pane.isShowingSearchResults) && !pane.isListingInProgress {
                pane.refresh(origin: .ambient)
            }
        } else if case .failed(let message) = item.outcome {
            origin?.setStatus(message)
        }
        operationPresenter.presentSummary(.pane(report), in: window)
    }

    @objc private func selectGroupMenu(_ sender: Any?) { promptForGroupSelection(selecting: true) }
    @objc private func unselectGroupMenu(_ sender: Any?) { promptForGroupSelection(selecting: false) }
    func promptForGroupSelection(selecting: Bool) {
        promptForName(title: String(localized: selecting ? "Select Group" : "Unselect Group"),
                      message: String(localized: "Enter wildcard patterns (separate multiple patterns with semicolons)."),
                      initialValue: String(localized: "*.txt")) { [weak self] pattern in
            guard let self else { return }
            defer { self.activePane.focusTable() }
            guard let pattern, !pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            self.activePane.selectGroup(pattern: pattern, selecting: selecting)
        }
    }
    func createFolder() {
        let pane = activePane
        guard pane.currentCapabilities.contains(.create) else {
            pane.setStatus(String(localized: "This location does not support creating directories."))
            return
        }
        let tab = pane.tabs.activeID
        let location = pane.navigation.location
        promptForName(title: String(localized: "New Folder"),
                      message: String(localized: "Enter a name for the new folder."),
                      initialValue: "") { [weak self, weak pane] name in
            guard let self, let pane else { return }
            guard let name, let valid = self.validName(name, in: pane) else {
                self.activePane.focusTable()
                return
            }
            self.run(PaneOperation.createDirectory(named: valid, in: location),
                     refreshingOrigin: (pane: pane, tab: tab, location: location, selecting: valid))
        }
    }
    private func validName(_ input: String?, in pane: PaneViewController) -> String? {
        guard let name = input?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains(":"), !name.contains("\0") else {
            pane.setStatus(String(localized: "Enter a valid single-item name."))
            return nil
        }
        return name
    }

    private func promptForName(title: String, message: String, initialValue: String, completion: @escaping (String?) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: String(localized: "Continue"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let field = NSTextField(string: initialValue)
        field.frame = NSRect(x: 0, y: 0, width: 330, height: 24)
        alert.accessoryView = field
        alert.beginSheetModal(for: window) { response in
            completion(response == .alertFirstButtonReturn ? field.stringValue : nil)
        }
        alert.window.makeFirstResponder(field)
        field.selectText(nil)
    }

    private func selectedUbiquitousURLs() -> [URL] {
        guard case .local(let directory) = activePane.navigation.location,
              UbiquitousContainerPath.isInside(path: directory.path, homeDirectory: NSHomeDirectory()) else { return [] }
        return activePane.localURLs(for: activePane.selectedEntries).filter {
            (try? $0.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem) == true
        }
    }

    func downloadSelectedUbiquitousItems() {
        let urls = selectedUbiquitousURLs()
        guard !urls.isEmpty else { activePane.setStatus(String(localized: "Select an iCloud Drive item to download.")); return }
        for url in urls {
            do { try FileManager.default.startDownloadingUbiquitousItem(at: url) }
            catch {
                activePane.setStatus(String.localizedStringWithFormat(
                    String(localized: "Could not download %1$@: %2$@"), url.lastPathComponent, error.localizedDescription
                ))
                return
            }
        }
        activePane.setStatus(String.localizedStringWithFormat(
            String(localized: "Download requested for %1$lld item(s)."), Int64(urls.count)
        ))
        activePane.refresh()
    }

    func removeSelectedUbiquitousDownloads() {
        let urls = selectedUbiquitousURLs()
        guard !urls.isEmpty else { activePane.setStatus(String(localized: "Select an iCloud Drive item to remove its download.")); return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Remove local downloads?")
        alert.informativeText = String(localized: "The selected items remain in iCloud Drive and may need to download again before opening.")
        alert.addButton(withTitle: String(localized: "Remove Download"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        for url in urls {
            do { try FileManager.default.evictUbiquitousItem(at: url) }
            catch {
                activePane.setStatus(String.localizedStringWithFormat(
                    String(localized: "Could not remove download for %1$@: %2$@"), url.lastPathComponent, error.localizedDescription
                ))
                return
            }
        }
        activePane.setStatus(String.localizedStringWithFormat(
            String(localized: "Removed local downloads for %1$lld item(s)."), Int64(urls.count)
        ))
        activePane.refresh()
    }

    func trashSelection() {
        deleteSelection(permanently: false)
    }

    func deletePermanentlySelection() {
        deleteSelection(permanently: true)
    }

    private func deleteSelection(permanently: Bool) {
        let selected = activePane.selectedEntries
        guard !selected.isEmpty else {
            activePane.setStatus(String(localized: "Select one or more items to delete."))
            return
        }
        if case .archive = activePane.navigation.location,
           !activePane.currentCapabilities.contains(.delete) {
            activePane.setStatus(String(localized: "Archives are read-only."))
            return
        }
        let references = selected.map(\.reference)
        if let conflict = LocalSelectionConflict.check(.delete(references)) {
            activePane.setStatus(selectionConflictDescription(conflict))
            return
        }
        let settings = settingsCoordinator.settings
        let localPane: Bool
        if case .local = activePane.navigation.location { localPane = true } else { localPane = false }
        let useTrash = !permanently && settings.operations.deleteBehavior == .trash && localPane
        let groups = useTrash
            ? DeleteSelectionGrouping.group(references, using: trashCapabilityProvider)
            : DeleteSelectionGroups(trash: [], immediate: references, immediateVolumeNames: [])

        let pins = SearchSourcePins(selected)
        let deleteImmediately = { [weak self] in
            guard let self else { return }
            if !groups.trash.isEmpty {
                let urls = groups.trash.compactMap { reference -> URL? in
                    guard case .local(let url) = reference else { return nil }
                    return url
                }
                if urls.count == groups.trash.count { self.run(.trash(sources: urls, searchSources: pins)) }
            }
            if !groups.immediate.isEmpty { self.run(PaneOperation.delete(groups.immediate).pinning(pins)) }
        }

        if !groups.immediate.isEmpty {
            let shouldConfirm = permanently || !groups.immediateVolumeNames.isEmpty
                || settings.general.confirmDestructiveOperations || settings.operations.confirmPermanentDelete
            guard shouldConfirm else { deleteImmediately(); return }
            confirmImmediateDeletion(groups.immediate, volumeNames: groups.immediateVolumeNames,
                                     onDelete: deleteImmediately)
            return
        }

        let shouldConfirmTrash = settings.general.confirmDestructiveOperations
        guard shouldConfirmTrash else { deleteImmediately(); return }
        confirmTrash(references, onTrash: deleteImmediately)
    }

    private func deleteConfirmationDefaultIsConfirm(requester: String?) -> Bool {
        // Automation-initiated confirmations always default safely to Cancel.
        guard requester == nil else { return false }
        return settingsCoordinator.settings.operations.deleteConfirmationDefault == .delete
    }

    /// Asks before moving items to the Trash. `requester` names an automation client that asked for it.
    @discardableResult
    func confirmTrash(_ sources: [PaneEntryReference], requester: String? = nil,
                      onCancel: (() -> Void)? = nil, onTrash: @escaping () -> Void) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = sources.count == 1
            ? String.localizedStringWithFormat(String(localized: "Move “%1$@” to Trash?"), deleteName(sources[0]))
            : String.localizedStringWithFormat(String(localized: "Move %1$lld items to Trash?"), Int64(sources.count))
        alert.informativeText = String(localized: "Items can be restored from Trash.")
        if let requester { alert.informativeText += "\n\n" + automationRequesterNote(requester) }
        let trashButton = alert.addButton(withTitle: String(localized: "Move to Trash"))
        let cancelButton = alert.addButton(withTitle: String(localized: "Cancel"))
        cancelButton.keyEquivalent = "\u{1b}"
        var detachKeys: (() -> Void)?
        alert.beginSheetModal(for: window) { [weak self] response in
            detachKeys?()
            detachKeys = nil
            if response == .alertFirstButtonReturn {
                onTrash()
            } else {
                onCancel?()
                self?.activePane.focusTable()
            }
        }
        detachKeys = AlertConfirmationKeys.shared.attach(
            to: alert,
            confirmButton: trashButton,
            cancelButton: cancelButton,
            defaultIsConfirm: deleteConfirmationDefaultIsConfirm(requester: requester)
        )
        return alert
    }

    private func automationRequesterNote(_ requester: String) -> String {
        String.localizedStringWithFormat(String(localized: "Requested by the automation client “%1$@”."), requester)
    }

    /// Asks before deleting items permanently. `requester` names an automation client that asked for it.
    @discardableResult
    func confirmImmediateDeletion(
        _ sources: [PaneEntryReference],
        volumeNames: [String],
        requester: String? = nil,
        onCancel: (() -> Void)? = nil,
        onDelete: @escaping () -> Void
    ) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = sources.count == 1
            ? String.localizedStringWithFormat(
                String(localized: "Delete “%1$@” immediately?"),
                deleteName(sources[0])
            )
            : String.localizedStringWithFormat(
                String(localized: "Delete %1$lld items immediately?"),
                Int64(sources.count)
            )
        if volumeNames.count == 1 {
            alert.informativeText = String.localizedStringWithFormat(
                String(localized: "The volume “%1$@” doesn't have a Trash, so these items will be deleted immediately. You can't undo this action."),
                volumeNames[0]
            )
        } else {
            alert.informativeText = String(localized: "These items will be deleted immediately. You can't undo this action.")
        }
        if let requester { alert.informativeText += "\n\n" + automationRequesterNote(requester) }
        let deleteButton = alert.addButton(withTitle: String(localized: "Delete"))
        deleteButton.hasDestructiveAction = true
        let cancelButton = alert.addButton(withTitle: String(localized: "Cancel"))
        cancelButton.keyEquivalent = "\u{1b}"
        var detachKeys: (() -> Void)?
        alert.beginSheetModal(for: window) { [weak self] response in
            detachKeys?()
            detachKeys = nil
            if response == .alertFirstButtonReturn {
                onDelete()
            } else {
                onCancel?()
                self?.activePane.focusTable()
            }
        }
        detachKeys = AlertConfirmationKeys.shared.attach(
            to: alert,
            confirmButton: deleteButton,
            cancelButton: cancelButton,
            defaultIsConfirm: deleteConfirmationDefaultIsConfirm(requester: requester)
        )
        return alert
    }

    private func deleteName(_ reference: PaneEntryReference) -> String {
        switch reference {
        case .local(let url): activePane.isShowingSearchResults ? url.path : url.lastPathComponent
        case .archive(_, let path), .remote(_, let path): (path as NSString).lastPathComponent
        }
    }
    /// `presentsSummary: false` keeps the automation API operation's completion off the sheet queue.
    /// `mayStart` (automation API operations) is asked again before the queue starts the operation,
    /// and `authority` before each later change the running operation makes.
    func run(_ operation: PaneOperation, presentsSummary: Bool = true, mayStart: (@Sendable () -> Bool)? = nil,
             authority: OperationAuthority? = nil,
             refreshingOrigin: (pane: PaneViewController, tab: UUID, location: PaneLocation, selecting: String)? = nil,
             afterRefresh: ((PaneOperationReport) -> Void)? = nil) {
        let operation = operation.withSettings(settingsCoordinator.settings.operations)
        operationPresenter.run(operation, in: window, mayStart: mayStart, authority: authority) { [weak self] report in
            self?.finishPaneOperation(report, presentsSummary: presentsSummary, afterAutomationOperation: authority != nil,
                                      refreshingOrigin: refreshingOrigin, afterRefresh: afterRefresh)
        }
    }

    private func finishPaneOperation(_ report: PaneOperationReport, presentsSummary: Bool,
                                     afterAutomationOperation: Bool = false, statusPane: PaneViewController? = nil,
                                     directCopyDestination: PaneLocation? = nil,
                                     refreshingOrigin: (pane: PaneViewController, tab: UUID, location: PaneLocation, selecting: String)? = nil,
                                     afterRefresh: ((PaneOperationReport) -> Void)? = nil) {
        if !isTerminating {
            let completed = !report.wasCancelled && report.items.contains { $0.outcome == .completed }
            if completed, let origin = refreshingOrigin,
               origin.pane.showsRenameOrigin(tab: origin.tab, location: origin.location) {
                origin.pane.refresh(selecting: origin.selecting, origin: .user)
                let otherOrigin: PaneViewChangeOrigin = afterAutomationOperation ? .automation : .ambient
                for pane in [leftPane, rightPane].compactMap({ $0 }) where pane !== origin.pane {
                    pane.refresh(origin: otherOrigin)
                }
            } else {
                refreshPanes(afterAutomationOperation: afterAutomationOperation)
            }
        }
        afterRefresh?(report)
        guard !isTerminating else { return }
        if report.items.contains(where: {
            switch $0.outcome {
            case .failed, .unsupported: true
            default: false
            }
        }) { ApplicationLog.record("A pane operation failed or was unsupported.", level: .errors) }
        let cancelled = report.wasCancelled || report.items.contains { $0.outcome == .cancelled }
        let firstIssue = report.items.lazy.compactMap { item -> String? in
            switch item.outcome {
            case .failed(let message), .unsupported(let message), .copied(let message): message
            default: nil
            }
        }.first
        (statusPane ?? activePane).setStatus(cancelled
            ? String(localized: "Operation cancelled.", comment: "Pane status after a pane operation.")
            : firstIssue ?? String(localized: "Operation complete.", comment: "Pane status after a pane operation."))
        if presentsSummary {
            if let directCopyDestination {
                let summary = OperationPresentationCoordinator.summary(for: .pane(report), directCopyDestination: directCopyDestination)
                operationPresenter.presentSummary(.pane(report), in: window, summary: summary)
                return
            }
            let unsupported = report.items.lazy.compactMap { item -> String? in
                if case .unsupported(let message) = item.outcome { return message }
                return nil
            }.first
            let summary = unsupported.map {
                OperationSummary(alertStyle: .warning, messageText: String(localized: "Unsupported operation"), informativeText: $0)
            }
            operationPresenter.presentSummary(.pane(report), in: window, summary: summary)
        }
    }

    func run(_ operation: FileOperation, id: UUID = UUID(), presentsSummary: Bool = true,
             mayStart: (@Sendable () -> Bool)? = nil, authority: OperationAuthority? = nil,
             afterRefresh: (() -> Void)? = nil, onReport: ((FileOperationReport) -> Void)? = nil) {
        operationPresenter.run(operation, id: id, in: window, mayStart: mayStart, authority: authority) { [weak self] report in
            guard let self else { return }
            if !isTerminating { refreshPanes(afterAutomationOperation: authority != nil) }
            afterRefresh?()
            onReport?(report)
            if presentsSummary, !isTerminating {
                operationPresenter.presentSummary(.file(report), in: window)
            }
        }
    }


    /// Lists both panes again when an operation has finished. After one an automation client
    /// queued, the listing is that client's doing: what it wrote or removed may lie under the
    /// cursor now, and a preview the user opened does not follow it (`ViewChangeTurn`).
    private func refreshPanes(afterAutomationOperation: Bool) {
        let origin: PaneViewChangeOrigin = afterAutomationOperation ? .automation : .ambient
        leftPane.refresh(origin: origin)
        rightPane.refresh(origin: origin)
    }

    func persistWorkspace() {
        guard let coordinator = workspacePersistenceCoordinator,
              let snapshot = workspaceSnapshot() else { return }
        do {
            try coordinator.flush(snapshot: snapshot)
        } catch {
            recordWorkspaceSaveError(error)
        }
    }

    private func recordWorkspaceSaveError(_ error: Error) {
        let nsError = error as NSError
        ApplicationLog.record("Workspace state could not be saved (\(nsError.domain) \(nsError.code)).", level: .errors)
        guard !isTerminating, leftPane != nil, rightPane != nil else { return }
        activePane.setStatus(String.localizedStringWithFormat(
            String(localized: "Workspace could not be saved: %1$@"), error.localizedDescription
        ))
    }

    private func workspaceSnapshot() -> WorkspaceSnapshot? {
        guard let window, let leftPane, let rightPane else { return nil }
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
        return WorkspaceSnapshot(state: state)
    }

    private func schedulePersistence() {
        guard let coordinator = workspacePersistenceCoordinator,
              let snapshot = workspaceSnapshot() else { return }
        coordinator.schedule(snapshot: snapshot)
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
            let ids = BuiltInCommands.toolbarViewModeCommandIDs
            let definitions = ids.compactMap { commandRegistry.command(id: $0) }
            let labels = definitions.map { String(localized: String.LocalizationValue($0.titleKey)) }
            let symbols = ["list.bullet", "rectangle.split.2x1", "square.grid.3x2"]
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            let control = NSSegmentedControl(labels: labels, trackingMode: .selectOne,
                                             target: self, action: #selector(paneViewModeToolbarAction(_:)))
            control.controlSize = toolbarControlSize(for: settingsCoordinator.effectivePanels.toolbarSize)
            control.setAccessibilityIdentifier("pane-view-mode-control")
            for index in ids.indices {
                control.setImage(NSImage(systemSymbolName: symbols[index], accessibilityDescription: labels[index]),
                                 forSegment: index)
                control.setLabel("", forSegment: index)
                control.setWidth(38, forSegment: index)
                control.setToolTip(commandMenuBuilder.menuTooltip(for: ids[index], title: labels[index]),
                                   forSegment: index)
                // The symbol's accessibility description names this segment.
            }
            control.selectedSegment = ids.firstIndex(of: commandID(for: activePane.viewMode)) ?? 0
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
        if let symbol = definition.symbolName,
           let baseImage = NSImage(systemSymbolName: symbol, accessibilityDescription: title) {
            let symbolConfig = toolbarSymbolConfiguration(for: settingsCoordinator.effectivePanels.toolbarSize)
            item.image = baseImage.withSymbolConfiguration(symbolConfig) ?? baseImage
        }
        item.toolTip = commandMenuBuilder.menuTooltip(for: id, title: title)
        item.target = commandDispatcher
        item.action = #selector(CommandDispatcher.dispatchCommand(_:))
        item.isEnabled = commandDispatcher.isAvailable(id)
        if id == CommandID("window.showOperations") {
            let button = NSButton(title: "", target: commandDispatcher,
                                  action: #selector(CommandDispatcher.dispatchCommand(_:)))
            button.bezelStyle = .toolbar
            button.controlSize = toolbarControlSize(for: settingsCoordinator.effectivePanels.toolbarSize)
            button.image = item.image
            button.imagePosition = .imageOnly
            button.alignment = .center
            button.lineBreakMode = .byTruncatingTail
            button.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            button.identifier = NSUserInterfaceItemIdentifier(id.rawValue)
            button.setAccessibilityIdentifier("toolbar-operations-button")
            button.setAccessibilityLabel(title)
            button.toolTip = item.toolTip
            button.isEnabled = item.isEnabled
            button.translatesAutoresizingMaskIntoConstraints = false
            let buttonWidth = button.widthAnchor.constraint(equalToConstant: Self.operationsToolbarIdleWidth)
            let indicator = OperationProgressIndicator(frame: NSRect(x: 0, y: 0, width: 12, height: 12))
            indicator.style = .spinning
            indicator.controlSize = .small
            indicator.isIndeterminate = true
            indicator.minValue = 0
            indicator.maxValue = 1
            indicator.isDisplayedWhenStopped = true
            indicator.isHidden = true
            indicator.translatesAutoresizingMaskIntoConstraints = false
            indicator.setAccessibilityIdentifier("toolbar-operations-indicator")
            indicator.setAccessibilityLabel(String(localized: "Copy or move in progress"))
            NSLayoutConstraint.activate([
                buttonWidth,
                indicator.widthAnchor.constraint(equalToConstant: 12),
                indicator.heightAnchor.constraint(equalToConstant: 12)
            ])
            let content = NSStackView(views: [indicator, button])
            content.orientation = .horizontal
            content.alignment = .centerY
            content.spacing = 4
            content.detachesHiddenViews = true
            content.setFrameSize(NSSize(width: Self.operationsToolbarIdleWidth, height: 28))
            item.view = content
            operationsToolbarButton = button
            operationsToolbarIndicator = indicator
            operationsToolbarContainer = content
            operationsToolbarButtonWidthConstraint = buttonWidth
            operationsToolbarDefaultToolTip = item.toolTip ?? title
            updateToolbarTransferIndicators()
            return item
        }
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
    private func updateToolbarTransferIndicators() {
        let summary = operationPresenter.activeTransferToolbarSummary
        operationsToolbarIndicator?.isHidden = summary == nil
        operationsToolbarIndicator?.show(summary?.display)
        if let button = operationsToolbarButton {
            let targetButtonWidth: CGFloat
            let targetContainerWidth: CGFloat
            if let summary {
                button.title = summary.text
                button.imagePosition = .imageLeading
                button.alignment = .left
                button.toolTip = String.localizedStringWithFormat(
                    String(localized: "%1$@ — %2$@"),
                    operationsToolbarDefaultToolTip,
                    summary.display.valueDescription
                )
                let measured = button.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 1000, height: 28)).width
                    ?? button.intrinsicContentSize.width
                operationsToolbarActiveReservedWidth = max(
                    Self.operationsToolbarActiveMinButtonWidth,
                    operationsToolbarActiveReservedWidth,
                    ceil(measured) + 8
                )
                targetButtonWidth = operationsToolbarActiveReservedWidth
                targetContainerWidth = targetButtonWidth + Self.operationsToolbarIndicatorSlotWidth
            } else {
                operationsToolbarActiveReservedWidth = 0
                button.title = ""
                button.imagePosition = .imageOnly
                button.alignment = .center
                button.toolTip = operationsToolbarDefaultToolTip
                targetButtonWidth = Self.operationsToolbarIdleWidth
                targetContainerWidth = Self.operationsToolbarIdleWidth
            }
            operationsToolbarButtonWidthConstraint?.constant = targetButtonWidth
            if let container = operationsToolbarContainer {
                if abs(container.frame.width - targetContainerWidth) > 0.5 {
                    container.setFrameSize(NSSize(width: targetContainerWidth, height: 28))
                }
            }
        }
    }
    private func commandID(for mode: PaneViewMode) -> CommandID {
        switch mode {
        case .full: "view.modeFull"
        case .brief: "view.modeBrief"
        case .thumbnails: "view.modeThumbnails"
        }
    }

    func setPaneViewMode(_ mode: PaneViewMode) { activePane.setViewMode(mode) }

    private func syncPaneViewModeToolbar() {
        guard let control = window?.toolbar?.items.first(where: {
            $0.itemIdentifier.rawValue == BuiltInCommands.toolbarViewModesIdentifier
        })?.view as? NSSegmentedControl else { return }
        control.selectedSegment = BuiltInCommands.toolbarViewModeCommandIDs.firstIndex(of: commandID(for: activePane.viewMode)) ?? 0
    }
    func refreshCommandSurfaces() {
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
            if id == CommandID("window.showOperations") {
                operationsToolbarDefaultToolTip = item.toolTip ?? title
            }
            item.isEnabled = commandDispatcher.isAvailable(id)
            if let content = item.view as? NSStackView,
               let button = content.views.first(where: { $0 is NSButton }) as? NSButton {
                button.isEnabled = item.isEnabled
            }
        }
        syncPaneViewModeToolbar()
        updateToolbarTransferIndicators()
    }

    private func installMenus() {
        let main = commandMenuBuilder.buildMainMenu()
        commandMenuBuilder.menuItem(for: "navigation.hotlistMenu")?.submenu =
            hotlistMenuController.makeMenu(dispatcher: commandDispatcher)
        refreshWorkspaceThemeMenu()
        NSApplication.shared.mainMenu = main
        NSApplication.shared.helpMenu = commandMenuBuilder.helpMenu
    }

    @objc private func chooseWorkspaceTheme(_ item: NSMenuItem) {
        guard let selection = item.representedObject as? WorkspaceThemeSelection else { return }
        do { try settingsCoordinator.updateWorkspaceThemes { $0.selectTheme(selection) } }
        catch { activePane.setStatus(error.localizedDescription) }
    }

    private func applyWorkspaceTheme() {
        let appearance = settingsCoordinator.effectivePanels.workspaceAppearance
        let theme = appearance.theme
        let app = NSApplication.shared
        if app.appearance?.name != theme.appearanceName {
            app.appearance = theme.appearanceName.flatMap { NSAppearance(named: $0) }
        }
        applyToolbarStyle(settingsCoordinator.effectivePanels)
        window.titlebarSeparatorStyle = theme.usesGlass ? .none : .automatic
        workspaceController.applyTheme(appearance)
        applyApplicationIcon()
        refreshWorkspaceThemeMenu()
    }

    private func applyApplicationIcon() {
        let style = settingsCoordinator.effectivePanels.appIcon
        if style == .metal {
            NSApplication.shared.applicationIconImage = nil
            NSApplication.shared.dockTile.display()
            return
        }
        let app = NSApplication.shared
        let effective = app.appearance ?? app.effectiveAppearance
        let isDark = effective.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if let image = NSImage(named: style.assetName(isDarkAppearance: isDark)) {
            app.applicationIconImage = image
            app.dockTile.display()
        }
    }

    private func refreshWorkspaceThemeMenu() {
        commandMenuBuilder.menuItem(for: "view.themeMenu")?.submenu?.items =
            settingsCoordinator.settings.panels.workspaceThemeMenuItems(target: self, action: #selector(chooseWorkspaceTheme(_:)))
    }
}

@MainActor
private final class CommanderWorkspaceWindow: NSWindow {
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown,
             .leftMouseUp, .rightMouseUp, .otherMouseUp:
            ViewChangeTurn.user { super.sendEvent(event) }
        default:
            super.sendEvent(event)
        }
    }
}

@MainActor
private final class QuickViewPaneViewController: NSViewController {
    private let previewView = QLPreviewView(frame: .zero, style: .normal)
    private let message = NSTextField(wrappingLabelWithString: String(localized: "Select a local file to preview."))

    override func loadView() {
        let root = AppearanceAwareBackgroundView()
        message.setAccessibilityIdentifier("quick-view-message")
        message.setAccessibilityLabel(String(localized: "Quick View status"))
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
            previewView.setAccessibilityLabel(String(localized: "Quick Look preview"))
            previewView.isHidden = true
            root.addSubview(previewView)
            constraints.append(contentsOf: [
                previewView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                previewView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                previewView.topAnchor.constraint(equalTo: root.topAnchor),
                previewView.bottomAnchor.constraint(equalTo: root.bottomAnchor)
            ])
        } else {
            message.stringValue = String(localized: "Quick Look preview is unavailable.")
        }
        NSLayoutConstraint.activate(constraints)
        view = root
    }

    func show(_ entry: PaneEntry?) {
        if !isViewLoaded { _ = view }
        guard let previewView else {
            message.stringValue = String(localized: "Quick Look preview is unavailable.")
            message.isHidden = false
            return
        }
        guard let entry else {
            previewView.previewItem = nil
            previewView.isHidden = true
            message.stringValue = String(localized: "Select a local file to preview.")
            message.isHidden = false
            return
        }
        guard case .local(let url) = entry.reference, !entry.isDirectory else {
            previewView.previewItem = nil
            previewView.isHidden = true
            message.stringValue = String(localized: "Preview requires a local file.")
            message.isHidden = false
            return
        }
        message.isHidden = true
        previewView.isHidden = false
        previewView.previewItem = url as NSURL
        previewView.refreshPreviewItem()
    }

    /// Shows that the preview is paused, and hands nothing to Quick Look.
    func showPausedByAutomation() {
        if !isViewLoaded { _ = view }
        previewView?.previewItem = nil
        previewView?.isHidden = true
        message.stringValue = String(localized: "Preview paused: an automation client changed the cursor or the selection. Move the cursor to preview again.")
        message.isHidden = false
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

