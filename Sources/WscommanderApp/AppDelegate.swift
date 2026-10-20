import AppKit
import UniformTypeIdentifiers
import WscommanderCore
import Darwin

@MainActor
final class CommanderWorkspaceViewController: NSViewController {
    let splitController: NSSplitViewController
    private let functionBar: NSStackView

    init(splitController: NSSplitViewController, functionBar: NSStackView) {
        self.splitController = splitController
        self.functionBar = functionBar
        super.init(nibName: nil, bundle: nil)
        addChild(splitController)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func loadView() {
        let root = NSView()
        let split = splitController.view
        split.translatesAutoresizingMaskIntoConstraints = false
        functionBar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(split)
        root.addSubview(functionBar)
        NSLayoutConstraint.activate([
            split.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            split.topAnchor.constraint(equalTo: root.topAnchor),
            split.bottomAnchor.constraint(equalTo: functionBar.topAnchor),
            functionBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            functionBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            functionBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            functionBar.heightAnchor.constraint(equalToConstant: 27)
        ])
        view = root
    }
}
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation {
    private var window: NSWindow!
    private var splitController: NSSplitViewController!
    private var leftPane: PaneViewController!
    private var rightPane: PaneViewController!
    private var store: WorkspaceStore!
    private var remoteProfileStore: RemoteProfileStore!
    private let remoteSessions = RemotePaneSessionRegistry()
    private let remoteCredentials: any RemoteCredentialStore = KeychainRemoteCredentialStore()
    var remoteFileSystemFactory: RemotePaneLocationProvider.FileSystemFactory?
    private var operationPresenter = FileOperationPresenter()
    private var showHiddenFiles = false
    private var persistenceWorkItem: DispatchWorkItem?
    private var activePaneIndex = 0
    private var searchWindowController: SearchWindowController?
    private var batchRenameWindowController: BatchRenameWindowController?
    private var remoteConnectionWindowController: RemoteConnectionWindowController?
    private var fileInspectorWindowController: FileInspectorWindowController?
    private var inspectorStagingURL: URL?
    private var inspectorStagingRoots: Set<URL> = []
    private var operationSummaries: [FileOperationReport] = []
    private var paneOperationSummaries: [PaneOperationReport] = []
    private var folderSelectionAfterSummary: (url: URL, pane: PaneViewController, name: String)?
    private var isShowingOperationSummary = false
    private var isTerminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Wscommander", isDirectory: true)
        store = WorkspaceStore(fileURL: support.appendingPathComponent("workspace.json"))
        remoteProfileStore = RemoteProfileStore(fileURL: support.appendingPathComponent("remote-profiles.json"))
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let saved = (try? store.load()) ?? WorkspaceState(leftLocation: .local(home), rightLocation: .local(home))
        showHiddenFiles = saved.showHiddenFiles
        leftPane = PaneViewController(paneID: "left", tabLocations: saved.leftTabLocations, activeTabIndex: saved.leftActiveTabIndex,
                                      sort: saved.leftSort, showHidden: showHiddenFiles, recents: saved.recentLocations, router: locationRouter())
        rightPane = PaneViewController(paneID: "right", tabLocations: saved.rightTabLocations, activeTabIndex: saved.rightActiveTabIndex,
                                       sort: saved.rightSort, showHidden: showHiddenFiles, recents: saved.recentLocations, router: locationRouter())
        wire(leftPane, index: 0)
        wire(rightPane, index: 1)

        splitController = NSSplitViewController()
        splitController.splitView.isVertical = true
        splitController.splitView.dividerStyle = .thin
        let leftItem = NSSplitViewItem(viewController: leftPane)
        let rightItem = NSSplitViewItem(viewController: rightPane)
        leftItem.minimumThickness = 360
        rightItem.minimumThickness = 360
        splitController.addSplitViewItem(leftItem)
        splitController.addSplitViewItem(rightItem)

        let styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        let savedFrame = NSRect(x: saved.windowX, y: saved.windowY, width: max(saved.windowWidth, 920), height: max(saved.windowHeight, 520))
        let contentRect = NSWindow.contentRect(forFrameRect: savedFrame, styleMask: styleMask)
        window = NSWindow(contentRect: contentRect, styleMask: styleMask, backing: .buffered, defer: false)
        window.title = "Wscommander"
        window.minSize = NSSize(width: 920, height: 520)
        window.delegate = self
        window.contentViewController = CommanderWorkspaceViewController(splitController: splitController, functionBar: makeFunctionBar())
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
        let splitView = splitController.splitView
        splitView.setPosition((splitView.bounds.width - splitView.dividerThickness) / 2, ofDividerAt: 0)
        setActivePane(0)
        leftPane.focusTable()
        installMenus()
    }
    func windowDidResize(_ notification: Notification) {
        if let splitView = splitController?.splitView, splitView.bounds.width > 0 {
            splitView.setPosition((splitView.bounds.width - splitView.dividerThickness) / 2, ofDividerAt: 0)
        }
        schedulePersistence()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard operationPresenter.hasPendingOperations else { return .terminateNow }
        isTerminating = true
        operationPresenter.cancelOperationsForTermination {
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

    private var activePane: PaneViewController { activePaneIndex == 0 ? leftPane : rightPane }
    private var otherPane: PaneViewController { activePaneIndex == 0 ? rightPane : leftPane }
    private func locationRouter() -> PaneLocationRouter {
        let remote = RemotePaneLocationProvider(profiles: remoteProfileStore?.load() ?? [],
                                                sessions: remoteSessions,
                                                credentials: remoteCredentials,
                                                factory: remoteFileSystemFactory)
        return PaneLocationRouter(remote: remote)
    }

    private func showRemoteConnectionWindow(profileID: String? = nil) {
        let profiles = remoteProfileStore?.load() ?? []
        let controller = RemoteConnectionWindowController(profiles: profiles, credentialStore: remoteCredentials, selectedProfileID: profileID)
        controller.onConnect = { [weak self] profile, password in self?.connectRemote(profile, password: password) }
        controller.onDisconnect = { [weak self] in self?.disconnectRemote() }
        remoteConnectionWindowController = controller
        controller.showWindow(self)
        controller.window?.makeKeyAndOrderFront(self)
    }
    private func reconnectRemote(_ profileID: String) {
        guard remoteProfileStore?.load().contains(where: { $0.id == profileID }) == true else {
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
    private func wire(_ pane: PaneViewController, index: Int) {
        pane.onActivate = { [weak self] in self?.setActivePane(index) }
        pane.onSwitchPane = { [weak self] in self?.switchPane() }
        pane.onNavigationChanged = { [weak self] in self?.persistWorkspace() }
        pane.onReconnectRemote = { [weak self] profileID in self?.reconnectRemote(profileID) }
        pane.onCopy = { [weak self] in self?.copySelection() }
        pane.onMove = { [weak self] in self?.moveSelection() }
        pane.onRename = { [weak self] in self?.renameSelection() }
        pane.onCreateFolder = { [weak self] in self?.createFolder() }
        pane.onTrash = { [weak self] in self?.trashSelection() }
        pane.onInspect = { [weak self] in self?.inspectSelectedFile(nil) }
        pane.onPack = { [weak self] in self?.packSelection() }
        pane.onUnpack = { [weak self] in self?.unpackSelection() }
        pane.onEdit = { [weak self] in self?.editSelectedFile(nil) }
        pane.onCreateTextFile = { [weak self] in self?.createTextFile(nil) }
        pane.onSortChanged = { [weak self] in self?.persistWorkspace() }
        pane.onSelectGroup = { [weak self] in self?.promptForGroupSelection(selecting: true) }
        pane.onUnselectGroup = { [weak self] in self?.promptForGroupSelection(selecting: false) }
        pane.onInvertSelection = { [weak self] in self?.activePane.invertSelection() }
    }
    @objc private func openRemoteConnection(_ sender: Any?) { showRemoteConnectionWindow() }
    @objc private func disconnectRemoteCommand(_ sender: Any?) { disconnectRemote() }

    private func setActivePane(_ index: Int) {
        activePaneIndex = index
        leftPane?.setActive(index == 0)
        rightPane?.setActive(index == 1)
    }

    private func switchPane() {
        setActivePane(activePaneIndex == 0 ? 1 : 0)
        activePane.focusTable()
    }
    private func makeFunctionBar() -> NSStackView {
        let bar = NSStackView()
        bar.orientation = .horizontal
        bar.distribution = .fillEqually
        bar.spacing = 4
        for (identifier, title, action) in [
            ("f3", "F3 View", #selector(inspectSelectedFile(_:))),
            ("f4", "F4 Edit", #selector(editSelectedFile(_:))),
            ("f5", "F5 Copy", #selector(copySelection(_:))),
            ("f6", "F6 Move", #selector(moveSelection(_:))),
            ("f7", "F7 New Folder", #selector(createFolder(_:))),
            ("f8", "F8 Delete", #selector(trashSelection(_:))),
            ("exit", "⌥F4 Exit", #selector(functionExit(_:)))
        ] {
            let button = NSButton(title: title, target: self, action: action)
            button.bezelStyle = .rounded
            button.setAccessibilityIdentifier("commander-\(identifier)-button")
            bar.addArrangedSubview(button)
        }
        return bar
    }

    @objc private func functionExit(_ sender: Any?) { NSApplication.shared.terminate(nil) }
    @objc private func swapPanes(_ sender: Any?) {
        leftPane.exchangeContents(with: rightPane)
        persistWorkspace()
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
            let controller = SearchWindowController(root: root)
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
    @objc private func inspectSelectedFile(_ sender: Any?) {
        let selected = activePane.selectedEntries
        guard selected.count == 1, let entry = selected.first, !entry.isDirectory else {
            activePane.setStatus("Select one file to inspect.")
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
            controller = FileInspectorWindowController(url: url, orderedFileURLs: orderedFileURLs)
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
        NSWorkspace.shared.open(url)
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
            if UTType(filenameExtension: url.pathExtension)?.conforms(to: .text) == true { NSWorkspace.shared.open(url) }
            else { self.activePane.setStatus("Created \(name); choose a text-file extension to edit it.") }
        }
    }

    @objc private func quickLook(_ sender: Any?) { activePane.toggleQuickLook() }

    @objc private func revealInFinder(_ sender: Any?) {
        let selected = activePane.localURLs(for: activePane.selectedEntries)
        let urls: [URL]
        if selected.count == activePane.selectedEntries.count && !selected.isEmpty { urls = selected }
        else if case .local(let url) = activePane.navigation.location { urls = [url] }
        else { activePane.setStatus("Finder reveal is available only for local locations."); return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    @objc private func openInTerminal(_ sender: Any?) {
        guard case .local(let location) = activePane.terminalLocation else {
            activePane.setStatus("Terminal is available only for local locations.")
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app", isDirectory: true)
        NSWorkspace.shared.open([location], withApplicationAt: terminal, configuration: configuration) { [weak self] _, error in
            guard let error else { return }
            Task { @MainActor [weak self] in self?.activePane.setStatus("Could not open Terminal: \(error.localizedDescription)") }
        }
    }

    @objc private func shareSelection(_ sender: Any?) { activePane.presentSharePicker() }

    @objc private func toggleHidden(_ sender: NSMenuItem) {
        showHiddenFiles.toggle()
        sender.state = showHiddenFiles ? .on : .off
        [leftPane, rightPane].forEach { $0.showHiddenFiles = showHiddenFiles; $0.refresh() }
        persistWorkspace()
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
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let location = activePane.navigation.location
        let isLocal: Bool
        if case .local = location { isLocal = true } else { isLocal = false }
        if menuItem.action == #selector(renameSelection(_:)) { return activePane.currentCapabilities.contains(.rename) }
        if menuItem.action == #selector(createFolder(_:)) { return activePane.currentCapabilities.contains(.create) }
        if menuItem.action == #selector(trashSelection(_:)) { return activePane.currentCapabilities.contains(.delete) }
        if menuItem.action == #selector(moveSelection(_:)) { return activePane.currentCapabilities.contains(.write) }
        if menuItem.action == #selector(editSelectedFile(_:)) ||
           menuItem.action == #selector(revealInFinder(_:)) ||
           menuItem.action == #selector(openInTerminal(_:)) ||
           menuItem.action == #selector(shareSelection(_:)) ||
           menuItem.action == #selector(batchRenameSelection(_:)) { return isLocal }
        if menuItem.action == #selector(packSelectionMenu(_:)) || menuItem.action == #selector(unpackSelectionMenu(_:)) { return isLocal }
        return true
    }

    private func packSelection() {
        let entries = activePane.selectedEntries
        let sources = activePane.localURLs(for: entries)
        guard !sources.isEmpty, sources.count == entries.count else {
            activePane.setStatus("Pack is currently available for local selections.")
            return
        }
        promptForArchiveName { [weak self] name, method in
            guard let self, let name, let valid = self.validName(name, in: self.activePane) else { return }
            let staging = FileManager.default.temporaryDirectory.appendingPathComponent("wscommander-pack-\(UUID().uuidString)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
                let zip = staging.appendingPathComponent(valid.hasSuffix(".zip") ? valid : valid + ".zip")
                _ = try ZipArchiveWriter.create(from: sources, at: zip, method: method)
                self.run(PaneOperation.copy([.local(zip)], to: self.otherPane.navigation.location)) { _ in
                    try? FileManager.default.removeItem(at: staging)
                }
            } catch {
                try? FileManager.default.removeItem(at: staging)
                self.activePane.setStatus("Could not create archive: \(error.localizedDescription)")
            }
        }
    }

    private func unpackSelection() {
        let selected = activePane.selectedEntries
        let archives: [PaneEntryReference] = selected.compactMap { entry -> PaneEntryReference? in
            guard case .local(let url) = entry.reference, url.pathExtension.lowercased() == "zip" else { return nil }
            return .archive(archiveURL: url, path: "")
        }
        guard !archives.isEmpty else {
            activePane.setStatus("Select one or more local ZIP archives to unpack.")
            return
        }
        run(PaneOperation.extract(archives, to: otherPane.navigation.location))
    }

    @objc private func packSelectionMenu(_ sender: Any?) { packSelection() }
    @objc private func unpackSelectionMenu(_ sender: Any?) { unpackSelection() }
    private func promptForArchiveName(completion: @escaping (String?, ZipCompressionMethod) -> Void) {
        let alert = NSAlert()
        alert.messageText = "Pack Selection"
        alert.informativeText = "Enter an archive name and compression method."
        alert.addButton(withTitle: "Pack")
        alert.addButton(withTitle: "Cancel")
        let name = NSTextField(string: "Archive.zip")
        let method = NSPopUpButton()
        method.addItems(withTitles: ["Deflate", "Store"])
        name.setAccessibilityIdentifier("pack-archive-name")
        method.setAccessibilityIdentifier("pack-compression")
        let accessory = NSStackView(views: [name, method])
        accessory.orientation = .vertical
        accessory.spacing = 8
        alert.accessoryView = accessory
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { completion(nil, .deflate); return }
            completion(name.stringValue, method.indexOfSelectedItem == 0 ? .deflate : .store)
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

    private func trashSelection() {
        let selected = activePane.selectedEntries
        guard !selected.isEmpty else { activePane.setStatus("Select one or more items to delete."); return }
        if case .archive = activePane.navigation.location {
            activePane.setStatus("Archives are read-only.")
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete \(selected.count) item(s)?"
        alert.informativeText = "Deleted items cannot be restored."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            if case .local = self.activePane.navigation.location {
                let urls = self.activePane.localURLs(for: selected)
                guard urls.count == selected.count else { return }
                self.run(.trash(sources: urls))
            } else {
                self.run(PaneOperation.delete(selected.map(\.reference)))
            }
        }
    }
    private func run(_ operation: PaneOperation, afterRefresh: ((PaneOperationReport) -> Void)? = nil) {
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
        let actions = ["back", "forward", "refresh", "newTab", "find", "batchRename", "operations", "hidden", "swap"].map { NSToolbarItem.Identifier(rawValue: $0) }
        return Array(actions.prefix(3)) + [.flexibleSpace] + Array(actions.dropFirst(3))
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.space, .flexibleSpace]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let definitions: [String: (String, String, Selector)] = [
            "back": ("Back", "chevron.left", #selector(goBack(_:))),
            "forward": ("Forward", "chevron.right", #selector(goForward(_:))),
            "refresh": ("Refresh", "arrow.clockwise", #selector(refresh(_:))),
            "newTab": ("New Tab", "plus.square", #selector(createPaneTab(_:))),
            "find": ("Find", "magnifyingglass", #selector(find(_:))),
            "batchRename": ("Batch Rename", "pencil", #selector(batchRenameSelection(_:))),
            "operations": ("Operations", "list.bullet.rectangle", #selector(toggleOperations(_:))),
            "hidden": ("Hidden Files", "eye", #selector(toggleHiddenToolbar(_:))),
            "swap": ("Swap Panes", "arrow.left.arrow.right", #selector(swapPanes(_:)))
        ]
        guard let (label, imageName, action) = definitions[itemIdentifier.rawValue] else { return nil }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = label
        item.paletteLabel = label
        item.image = NSImage(systemSymbolName: imageName, accessibilityDescription: label)
        item.toolTip = label
        item.target = self
        item.action = action
        return item
    }

    @objc private func toggleHiddenToolbar(_ sender: Any?) {
        showHiddenFiles.toggle()
        [leftPane, rightPane].forEach { $0.showHiddenFiles = showHiddenFiles; $0.refresh() }
        persistWorkspace()
    }
    private func installMenus() {
        let main = NSMenu()
        let appMenuItem = NSMenuItem()
        main.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Wscommander", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Wscommander", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        let fileMenuItem = NSMenuItem()
        main.addItem(fileMenuItem)
        let file = NSMenu(title: "File")
        let openLocation = file.addItem(withTitle: "Open Location…", action: #selector(openLocation(_:)), keyEquivalent: "l")
        openLocation.keyEquivalentModifierMask = [.command, .shift]
        openLocation.target = self
        let search = file.addItem(withTitle: "Find…", action: #selector(find(_:)), keyEquivalent: "f")
        search.keyEquivalentModifierMask = .command
        search.target = self
        let connectF = file.addItem(withTitle: "Connect to Remote…", action: #selector(openRemoteConnection(_:)), keyEquivalent: "f")
        connectF.keyEquivalentModifierMask = .control
        connectF.target = self
        let connectN = file.addItem(withTitle: "Connect to Saved Remote…", action: #selector(openRemoteConnection(_:)), keyEquivalent: "n")
        connectN.keyEquivalentModifierMask = .control
        connectN.target = self
        let disconnect = file.addItem(withTitle: "Disconnect Remote", action: #selector(disconnectRemoteCommand(_:)), keyEquivalent: "")
        disconnect.target = self
        file.addItem(.separator())
        let copy = file.addItem(withTitle: "Copy to Other Pane", action: #selector(copySelection(_:)), keyEquivalent: "")
        copy.target = self
        let move = file.addItem(withTitle: "Move to Other Pane", action: #selector(moveSelection(_:)), keyEquivalent: "")
        move.target = self
        let pack = file.addItem(withTitle: "Pack…", action: #selector(packSelectionMenu(_:)), keyEquivalent: "\u{F704}")
        pack.keyEquivalentModifierMask = .option
        pack.target = self
        let unpack = file.addItem(withTitle: "Unpack…", action: #selector(unpackSelectionMenu(_:)), keyEquivalent: "\u{F708}")
        unpack.keyEquivalentModifierMask = .option
        unpack.target = self
        let rename = file.addItem(withTitle: "Rename…", action: #selector(renameSelection(_:)), keyEquivalent: "")
        rename.target = self
        let batchRename = file.addItem(withTitle: "Batch Rename…", action: #selector(batchRenameSelection(_:)), keyEquivalent: "m")
        batchRename.keyEquivalentModifierMask = [.command, .shift]
        batchRename.target = self
        let inspect = file.addItem(withTitle: "Inspect Selected File…", action: #selector(inspectSelectedFile(_:)), keyEquivalent: "")
        inspect.target = self
        let folder = file.addItem(withTitle: "New Folder…", action: #selector(createFolder(_:)), keyEquivalent: "")
        folder.target = self
        let trash = file.addItem(withTitle: "Move to Trash", action: #selector(trashSelection(_:)), keyEquivalent: "")
        trash.target = self
        let editFile = file.addItem(withTitle: "Edit Selected Text File", action: #selector(editSelectedFile(_:)), keyEquivalent: "\u{F70D}")
        editFile.target = self
        let newText = file.addItem(withTitle: "New Text File…", action: #selector(createTextFile(_:)), keyEquivalent: "\u{F70D}")
        newText.keyEquivalentModifierMask = .shift
        newText.target = self
        file.addItem(.separator())
        let reveal = file.addItem(withTitle: "Reveal in Finder", action: #selector(revealInFinder(_:)), keyEquivalent: "")
        reveal.target = self
        let terminal = file.addItem(withTitle: "Open in Terminal", action: #selector(openInTerminal(_:)), keyEquivalent: "")
        terminal.target = self
        let share = file.addItem(withTitle: "Share…", action: #selector(shareSelection(_:)), keyEquivalent: "")
        share.target = self
        file.addItem(.separator())
        let newTab = file.addItem(withTitle: "New Tab", action: #selector(createPaneTab(_:)), keyEquivalent: "t")
        newTab.keyEquivalentModifierMask = .command
        newTab.target = self
        let closeTab = file.addItem(withTitle: "Close Tab", action: #selector(closeActiveTab(_:)), keyEquivalent: "w")
        closeTab.keyEquivalentModifierMask = [.command, .option]
        closeTab.target = self
        file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileMenuItem.submenu = file

        let editMenuItem = NSMenuItem()
        main.addItem(editMenuItem)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: NSSelectorFromString("undo:"), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: NSSelectorFromString("redo:"), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let selectGroup = edit.addItem(withTitle: "Select Group…", action: #selector(selectGroupMenu(_:)), keyEquivalent: "=")
        selectGroup.keyEquivalentModifierMask = .command
        selectGroup.target = self
        let unselectGroup = edit.addItem(withTitle: "Unselect Group…", action: #selector(unselectGroupMenu(_:)), keyEquivalent: "-")
        unselectGroup.keyEquivalentModifierMask = .command
        unselectGroup.target = self
        editMenuItem.submenu = edit

        let navigateMenuItem = NSMenuItem()
        main.addItem(navigateMenuItem)
        let navigate = NSMenu(title: "Navigate")
        let back = navigate.addItem(withTitle: "Back", action: #selector(goBack(_:)), keyEquivalent: "[")
        back.keyEquivalentModifierMask = .command
        back.target = self
        let forward = navigate.addItem(withTitle: "Forward", action: #selector(goForward(_:)), keyEquivalent: "]")
        forward.keyEquivalentModifierMask = .command
        forward.target = self
        let parent = navigate.addItem(withTitle: "Go to Parent", action: #selector(goUp(_:)), keyEquivalent: "")
        parent.target = self
        let home = navigate.addItem(withTitle: "Go Home", action: #selector(goHome(_:)), keyEquivalent: "h")
        home.keyEquivalentModifierMask = [.command, .shift]
        home.target = self
        let refresh = navigate.addItem(withTitle: "Refresh", action: #selector(refresh(_:)), keyEquivalent: "r")
        refresh.keyEquivalentModifierMask = .command
        refresh.target = self
        let swap = navigate.addItem(withTitle: "Swap Panes", action: #selector(swapPanes(_:)), keyEquivalent: "u")
        swap.keyEquivalentModifierMask = .command
        swap.target = self
        let target = navigate.addItem(withTitle: "Target = Source", action: #selector(targetSource(_:)), keyEquivalent: "s")
        target.keyEquivalentModifierMask = [.command, .option]
        target.target = self
        navigate.addItem(.separator())
        let nextTab = navigate.addItem(withTitle: "Next Tab", action: #selector(goToNextTab(_:)), keyEquivalent: "\u{F703}")
        nextTab.keyEquivalentModifierMask = [.command, .option]
        nextTab.target = self
        let previousTab = navigate.addItem(withTitle: "Previous Tab", action: #selector(goToPreviousTab(_:)), keyEquivalent: "\u{F702}")
        previousTab.keyEquivalentModifierMask = [.command, .option]
        previousTab.target = self
        navigateMenuItem.submenu = navigate

        let viewMenuItem = NSMenuItem()
        main.addItem(viewMenuItem)
        let view = NSMenu(title: "View")
        let hiddenItem = view.addItem(withTitle: "Show Hidden Files", action: #selector(toggleHidden(_:)), keyEquivalent: ".")
        hiddenItem.keyEquivalentModifierMask = [.command, .shift]
        hiddenItem.state = showHiddenFiles ? .on : .off
        hiddenItem.target = self
        view.addItem(.separator())
        let preview = view.addItem(withTitle: "Quick Look", action: #selector(quickLook(_:)), keyEquivalent: " ")
        preview.target = self
        let ascending = view.addItem(withTitle: "Sort by Name (A–Z)", action: #selector(sortAscending(_:)), keyEquivalent: "")
        ascending.target = self
        let descending = view.addItem(withTitle: "Sort by Name (Z–A)", action: #selector(sortDescending(_:)), keyEquivalent: "")
        descending.target = self
        viewMenuItem.submenu = view
        CommanderUtilityMenus.install(on: main, activePane: { self.activePane }, otherPane: { self.otherPane }, leftPane: { self.leftPane }, rightPane: { self.rightPane }, trashURLs: { urls, afterRefresh in self.run(.trash(sources: urls), afterRefresh: afterRefresh) })
        let windowMenuItem = NSMenuItem()
        main.addItem(windowMenuItem)
        let windowMenu = NSMenu(title: "Window")
        let operationsItem = windowMenu.addItem(withTitle: "Show/Hide Operations", action: #selector(toggleOperations(_:)), keyEquivalent: "")
        operationsItem.target = self
        windowMenuItem.submenu = windowMenu
        NSApplication.shared.mainMenu = main
    }
}
