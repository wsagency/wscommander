import AppKit
import WscommanderCore

@MainActor
extension AppDelegate {
    func registerUtilityCommandFamily() {
        let dispatcher = commandDispatcher!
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
        utilityMenuController?.runRemoteSync = { [weak self] operation, completion in
            self?.run(operation, presentsSummary: false, notifyOnRemoval: true, afterRefresh: completion)
        }
    }
}
