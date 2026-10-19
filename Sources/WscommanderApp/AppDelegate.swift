import AppKit
import WscommanderCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow!
    private var splitController: NSSplitViewController!
    private var leftPane: PaneViewController!
    private var rightPane: PaneViewController!
    private var store: WorkspaceStore!
    private var operationPresenter = FileOperationPresenter()
    private var sort: DirectorySort = .nameAscending
    private var showHiddenFiles = false
    private var persistenceWorkItem: DispatchWorkItem?
    private var activePaneIndex = 0
    private var searchWindowController: SearchWindowController?
    private var batchRenameWindowController: BatchRenameWindowController?
    private var fileInspectorWindowController: FileInspectorWindowController?
    private var operationSummaries: [FileOperationReport] = []
    private var isShowingOperationSummary = false
    private var isTerminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Wscommander", isDirectory: true)
        store = WorkspaceStore(fileURL: support.appendingPathComponent("workspace.json"))
        let saved = (try? store.load()) ?? WorkspaceState(leftPath: NSHomeDirectory(), rightPath: NSHomeDirectory())
        sort = saved.sort
        showHiddenFiles = saved.showHiddenFiles
        leftPane = PaneViewController(paneID: "left", tabPaths: saved.leftTabPaths, activeTabIndex: saved.leftActiveTabIndex, sort: sort, showHidden: showHiddenFiles, recents: saved.recentPaths)
        rightPane = PaneViewController(paneID: "right", tabPaths: saved.rightTabPaths, activeTabIndex: saved.rightActiveTabIndex, sort: sort, showHidden: showHiddenFiles, recents: saved.recentPaths)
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
        window.contentViewController = splitController
        window.setFrame(savedFrame, display: false)
        if saved.windowX == 0 && saved.windowY == 0 { window.center() }
        operationPresenter = FileOperationPresenter()
        window.makeKeyAndOrderFront(nil)
        setActivePane(0)
        leftPane.focusTable()
        installMenus()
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
        persistenceWorkItem?.cancel()
        persistWorkspace()
    }

    func windowDidResize(_ notification: Notification) { schedulePersistence() }
    func windowDidMove(_ notification: Notification) { schedulePersistence() }

    private var activePane: PaneViewController { activePaneIndex == 0 ? leftPane : rightPane }
    private var otherPane: PaneViewController { activePaneIndex == 0 ? rightPane : leftPane }

    private func wire(_ pane: PaneViewController, index: Int) {
        pane.onActivate = { [weak self] in self?.setActivePane(index) }
        pane.onSwitchPane = { [weak self] in self?.switchPane() }
        pane.onNavigationChanged = { [weak self] in self?.persistWorkspace() }
        pane.onCopy = { [weak self] in self?.copySelection() }
        pane.onMove = { [weak self] in self?.moveSelection() }
        pane.onRename = { [weak self] in self?.renameSelection() }
        pane.onCreateFolder = { [weak self] in self?.createFolder() }
        pane.onTrash = { [weak self] in self?.trashSelection() }
        pane.onInspect = { [weak self] in self?.inspectSelectedFile(nil) }
    }

    private func setActivePane(_ index: Int) {
        activePaneIndex = index
        leftPane?.setActive(index == 0)
        rightPane?.setActive(index == 1)
    }

    private func switchPane() {
        setActivePane(activePaneIndex == 0 ? 1 : 0)
        activePane.focusTable()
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
        let root = activePane.navigation.location
        if let searchWindowController {
            searchWindowController.setRoot(root)
            searchWindowController.showWindow(self)
        } else {
            let controller = SearchWindowController(root: root)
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
        let selection = activePane.selectedEntries.map(\.url)
        guard !selection.isEmpty else {
            activePane.setStatus("Select one or more items for batch rename.")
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
        let controller: FileInspectorWindowController
        if let existing = fileInspectorWindowController {
            controller = existing
            controller.inspect(entry.url)
        } else {
            controller = FileInspectorWindowController(url: entry.url)
            fileInspectorWindowController = controller
        }
        controller.showWindow(self)
        controller.window?.makeKeyAndOrderFront(self)
    }

    @objc private func quickLook(_ sender: Any?) { activePane.toggleQuickLook() }

    @objc private func revealInFinder(_ sender: Any?) {
        let selected = activePane.selectedEntries.map(\.url)
        NSWorkspace.shared.activateFileViewerSelecting(selected.isEmpty ? [activePane.navigation.location] : selected)
    }

    @objc private func openInTerminal(_ sender: Any?) {
        let location = activePane.terminalLocation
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
        sort = value
        [leftPane, rightPane].forEach { $0.sort = value; $0.updateVisibleRows() }
        persistWorkspace()
    }

    private func copySelection() {
        let selected = activePane.selectedEntries.map(\.url)
        guard !selected.isEmpty else { activePane.setStatus("Select one or more items to copy."); return }
        run(.copy(sources: selected, destinationDirectory: otherPane.navigation.location))
    }

    private func moveSelection() {
        let selected = activePane.selectedEntries.map(\.url)
        guard !selected.isEmpty else { activePane.setStatus("Select one or more items to move."); return }
        run(.move(sources: selected, destinationDirectory: otherPane.navigation.location))
    }

    private func renameSelection() {
        let selected = activePane.selectedEntries
        guard selected.count == 1, let entry = selected.first else {
            activePane.setStatus("Select exactly one item to rename.")
            return
        }
        promptForName(title: "Rename Item", message: "Enter the new name for \(entry.name).", initialValue: entry.name) { [weak self] name in
            guard let self, let name = self.validName(name, in: self.activePane) else { return }
            let destination = entry.url.deletingLastPathComponent().appendingPathComponent(name, isDirectory: entry.isDirectory)
            self.run(.rename(source: entry.url, destination: destination))
        }
    }

    private func createFolder() {
        promptForName(title: "New Folder", message: "Enter a name for the new folder.", initialValue: "") { [weak self] name in
            guard let self, let name = self.validName(name, in: self.activePane) else { return }
            let location = self.activePane.navigation.location.appendingPathComponent(name, isDirectory: true)
            self.run(.createDirectory(at: location))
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
        let selected = activePane.selectedEntries.map(\.url)
        guard !selected.isEmpty else { activePane.setStatus("Select one or more items to move to Trash."); return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Move \(selected.count) item(s) to the Trash?"
        alert.informativeText = "Items can be restored from the Trash until it is emptied."
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            self.run(.trash(sources: selected))
        }
    }

    private func run(_ operation: FileOperation) {
        operationPresenter.run(operation, in: window) { [weak self] report in
            guard let self else { return }
            leftPane.refresh()
            rightPane.refresh()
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
            DispatchQueue.main.async { [weak self] in self?.presentNextOperationSummary() }
        }
    }

    private func persistWorkspace() {
        guard let window, let leftPane, let rightPane, let store else { return }
        let recent = Array((leftPane.recentPaths + rightPane.recentPaths).reduce(into: [URL]()) { result, url in
            if !result.contains(url) { result.append(url) }
        }.suffix(20)).map(\.path)
        let state = WorkspaceState(
            leftPath: leftPane.navigation.location.path,
            rightPath: rightPane.navigation.location.path,
            sort: sort,
            windowX: window.frame.minX,
            windowY: window.frame.minY,
            windowWidth: window.frame.width,
            windowHeight: window.frame.height,
            showHiddenFiles: showHiddenFiles,
            recentPaths: recent,
            leftTabPaths: leftPane.tabs.navigations.map { $0.location.path },
            rightTabPaths: rightPane.tabs.navigations.map { $0.location.path },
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
        file.addItem(.separator())
        let copy = file.addItem(withTitle: "Copy to Other Pane", action: #selector(copySelection(_:)), keyEquivalent: "")
        copy.target = self
        let move = file.addItem(withTitle: "Move to Other Pane", action: #selector(moveSelection(_:)), keyEquivalent: "")
        move.target = self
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
        let windowMenuItem = NSMenuItem()
        main.addItem(windowMenuItem)
        let windowMenu = NSMenu(title: "Window")
        let operationsItem = windowMenu.addItem(withTitle: "Show/Hide Operations", action: #selector(toggleOperations(_:)), keyEquivalent: "")
        operationsItem.target = self
        windowMenuItem.submenu = windowMenu
        NSApplication.shared.mainMenu = main
    }
}
