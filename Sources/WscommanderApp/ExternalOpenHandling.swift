import AppKit
import WscommanderCore

@MainActor
extension AppDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        routeExternalURLs(urls)
    }

    func routeExternalURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        for (index, url) in urls.enumerated() {
            if url.scheme == "wscommander" {
                guard let request = ExternalOpenRequest(url: url) else {
                    activePane.setStatus(String(localized: "Rejected invalid WS Commander URL.", comment: "Status shown when an incoming Wscommander URL is invalid."))
                    continue
                }
                handle(request)
            } else if url.isFileURL {
                routeFileURL(url, to: index == 0 ? activePane : otherPane)
            } else {
                activePane.setStatus(String(localized: "Only local file locations are supported.", comment: "Status shown when an incoming location is not a local file URL."))
            }
        }
    }

    func routeFileURL(_ url: URL, to pane: PaneViewController) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            pane.setStatus(String(localized: "Location does not exist: \(url.path)", comment: "Status shown when an incoming file location does not exist."))
            return
        }
        if isDirectory.boolValue {
            pane.goToLocation(.local(url.standardizedFileURL))
        } else {
            pane.reveal(url)
        }
    }

    func revealExternalURL(_ url: URL, to pane: PaneViewController) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            pane.setStatus(String(localized: "Location does not exist: \(url.path)", comment: "Status shown when an incoming file location does not exist."))
            return
        }
        pane.reveal(url)
    }

    func handle(_ request: ExternalOpenRequest) {
        switch request.action {
        case let .open(path, destination, newTab):
            let pane: PaneViewController
            switch destination {
            case .active: pane = activePane
            case .left: pane = leftPane
            case .right: pane = rightPane
            }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            if newTab {
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
                    pane.setStatus(String(localized: "Location does not exist: \(url.path)", comment: "Status shown when an incoming file location does not exist."))
                    return
                }
                if isDirectory.boolValue {
                    pane.createTab(at: .local(url))
                } else {
                    pane.createTab(at: .local(url.deletingLastPathComponent()))
                    pane.reveal(url)
                }
            } else {
                routeFileURL(url, to: pane)
            }
        case let .reveal(path):
            revealExternalURL(URL(fileURLWithPath: path), to: activePane)
        }
    }
}

@MainActor
final class WscommanderServicesProvider: NSObject {
    weak var appDelegate: AppDelegate?

    init(appDelegate: AppDelegate) { self.appDelegate = appDelegate }

    @objc func openInWscommander(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        route(pasteboard, revealing: false)
    }

    @objc func revealInWscommander(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        route(pasteboard, revealing: true)
    }

    private func route(_ pasteboard: NSPasteboard, revealing: Bool) {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard let appDelegate else { return }
        if revealing {
            for (index, url) in urls.enumerated() {
                appDelegate.revealExternalURL(url, to: index == 0 ? appDelegate.activePane : appDelegate.otherPane)
            }
        } else {
            appDelegate.routeExternalURLs(urls)
        }
    }
}
