import AppKit
import WscommanderCore
import WscommanderEditor

@MainActor
extension AppDelegate {
    func registerConnectionCommandFamily() {
        let dispatcher = commandDispatcher!
        dispatcher.register("navigation.openLocation") { [weak self] _ in self?.activePane.focusPathField() }
        dispatcher.register("navigation.openHotlist") { [weak self] _ in self?.openHotlist(nil) }
        dispatcher.register("search.find") { [weak self] _ in
            if let self, !self.textEditors.showFind(in: self.commandDispatcher.menuKeyWindow()) { self.find(nil) }
        }
        dispatcher.register("net.connectServer") { [weak self] _ in self?.showNetworkConnectionWindow() }
        dispatcher.register("net.disconnect", handler: { [weak self] _ in self?.disconnectNetworkVolume() },
                            validator: { [weak self] in
            guard let self else { return false }
            return !networkUnmountInProgress && mountedNetworkVolume(containing: activePane.navigation.location) != nil
        })
        dispatcher.register("remote.connect") { [weak self] _ in self?.showRemoteConnectionWindow() }
        dispatcher.register("remote.connectSaved") { [weak self] _ in self?.showRemoteConnectionWindow() }
        dispatcher.register("remote.disconnect") { [weak self] _ in self?.disconnectRemote() }
    }
}
