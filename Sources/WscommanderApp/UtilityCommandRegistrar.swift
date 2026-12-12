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
            enqueueClones: { [unowned self] plan, completion in
                self.run(.deduplicate(plan, trash: self.trashCapabilityProvider), presentsSummary: false,
                         notifyOnRemoval: true, onReport: { [weak self] report in
                    completion(report)
                    guard let self, self.window != nil, report.items.contains(where: { $0.outcome != .completed }) else { return }
                    self.operationPresenter.presentSummary(.file(report), in: self.window)
                })
            },
            applicationLauncher: applicationLauncher
        )
    }
}
