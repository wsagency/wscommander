import AppKit
import WscommanderCore

@MainActor
extension AppDelegate {
    func registerViewCommandFamily() {
        let dispatcher = commandDispatcher!
        dispatcher.register("view.cancelBranchListing", handler: { [weak self] _ in _ = self?.activePane.cancelBranchListing() },
                            validator: { [weak self] in self?.activePane.canCancelBranchListing == true })
        dispatcher.register("view.toggleHiddenFiles") { [weak self] sender in
            guard let self else { return }
            self.setHiddenFiles(!self.showHiddenFiles, sender: sender)
        }
        dispatcher.register("view.gitReview", handler: { [weak self] _ in self?.toggleGitReview() },
                            validator: { [weak self] in
                                guard let self else { return false }
                                return self.gitReview != nil || (!self.activePane.hasPendingLocationChange && self.activePane.gitSnapshot != nil)
                            })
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
        dispatcher.register("view.toggleFunctionBar") { [weak self] _ in
            guard let self else { return }
            let next = !self.settingsCoordinator.settings.panels.showFunctionBar
            _ = try? self.settingsCoordinator.update(.setShowFunctionBar(next))
            self.refreshCommandSurfaces()
        }
        dispatcher.register("view.toggleCommandLine") { [weak self] _ in
            guard let self else { return }
            let next = !self.settingsCoordinator.settings.panels.showCommandLine
            _ = try? self.settingsCoordinator.update(.setShowCommandLine(next))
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
        dispatcher.register("navigation.hotlistConfigure") { [weak self] _ in
            guard let self else { return }
            self.hotlistMenuController.configure(centeredOn: self.window)
        }
    }
}
