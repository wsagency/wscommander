import AppKit
import UniformTypeIdentifiers
import WscommanderCore

/// Builds a pane's right-click menu from `PaneContextMenuLayout`. Command items target the shared
/// `CommandDispatcher`, so they invoke registry commands and validate through the same path as
/// the main menu; Open With and Share are populated here for local selections.
@MainActor
final class PaneContextMenuController: NSObject {
    weak var dispatcher: CommandDispatcher?
    private let applicationLauncher: @MainActor () -> any ExternalApplicationLaunching
    var onStatus: ((String) -> Void)?
    private var openWithURLs: [URL] = []

    init(applicationLauncher: @escaping @MainActor () -> any ExternalApplicationLaunching) {
        self.applicationLauncher = applicationLauncher
    }

    func menu(for target: PaneContextMenuTarget, location: PaneLocation, capabilities: PaneCapabilities,
              selectedLocalURLs: [URL], showsHiddenFiles: Bool) -> NSMenu? {
        guard let dispatcher else { return nil }
        let kind: PaneLocationKind
        switch location {
        case .local: kind = .local
        case .archive: kind = .archive
        case .remote: kind = .remote
        }
        let registry = dispatcher.commandRegistry
        let layout = PaneContextMenuLayout.items(for: target, locationKind: kind, capabilities: capabilities) {
            registry.command(id: $0)?.availability
        }
        openWithURLs = selectedLocalURLs
        let menu = NSMenu()
        menu.autoenablesItems = true
        for item in layout {
            switch item {
            case .separator:
                menu.addItem(.separator())
            case .command(let id):
                let title = Self.contextTitle(for: id, PaneContextMenuLayout.title(for: id, target: target))
                    ?? dispatcher.localizedTitle(for: id) ?? id.rawValue
                let menuItem = NSMenuItem(title: title, action: #selector(CommandDispatcher.dispatchMenuItem(_:)),
                                          keyEquivalent: "")
                menuItem.target = dispatcher
                menuItem.representedObject = id.rawValue
                if let binding = dispatcher.effectiveBindings(for: id).first(where: { $0.scope == .pane || $0.scope == .application }),
                   let equivalent = AppKitKeyBindingAdapter.menuEquivalent(for: binding) {
                    menuItem.keyEquivalent = equivalent.key
                    menuItem.keyEquivalentModifierMask = equivalent.modifiers
                }
                if id == "view.toggleHiddenFiles" { menuItem.state = showsHiddenFiles ? .on : .off }
                menu.addItem(menuItem)
                if id == "file.trash",
                   target != .emptyArea,
                   kind == .local,
                   selectedLocalURLs.count == 1,
                   selectedLocalURLs[0].pathExtension.lowercased() == "app" {
                    let uninstallID: CommandID = "utility.uninstallApplication"
                    let uninstallTitle = dispatcher.localizedTitle(for: uninstallID)
                        ?? String(localized: "Uninstall Application…", comment: "Pane context menu: open Smart App Uninstaller for the selected app bundle.")
                    let uninstallItem = NSMenuItem(title: uninstallTitle, action: #selector(CommandDispatcher.dispatchMenuItem(_:)), keyEquivalent: "")
                    uninstallItem.target = dispatcher
                    uninstallItem.representedObject = uninstallID.rawValue
                    menu.addItem(uninstallItem)
                }
            case .openWith:
                menu.addItem(openWithItem())
            case .share:
                guard !selectedLocalURLs.isEmpty else { continue }
                let share = NSSharingServicePicker(items: selectedLocalURLs).standardShareMenuItem
                share.identifier = NSUserInterfaceItemIdentifier("pane.context.share")
                menu.addItem(share)
            }
        }
        while menu.items.last?.isSeparatorItem == true { menu.removeItem(at: menu.items.count - 1) }
        return menu
    }

    /// Shorter context-menu labels for commands whose main-menu titles describe the pane relationship,
    /// worded for the selection as `PaneContextMenuLayout.title` decides.
    private static func contextTitle(for id: CommandID, _ variant: PaneContextMenuTitle) -> String? {
        switch (id.rawValue, variant) {
        case ("file.trash", .itemCount(let count)):
            String(localized: "Delete \(count) Items", comment: "Pane context menu: delete several selected items (F8).")
        case ("archive.pack", .itemCount(let count)):
            String(localized: "Compress \(count) Items…", comment: "Pane context menu: pack several selected items.")
        case ("mark.copyPaths", .itemCount):
            String(localized: "Copy Paths", comment: "Pane context menu: copy the full paths of several selected items.")
        case ("view.quickLook", .folderSize):
            String(localized: "Calculate Folder Size", comment: "Pane context menu: the Quick Look command calculates sizes of selected folders.")
        case ("pane.open", _): String(localized: "Open", comment: "Pane context menu: open the selected entry.")
        case ("file.inspect", _): String(localized: "View File", comment: "Pane context menu: inspect the selected file (F3).")
        case ("file.edit", _): String(localized: "Edit", comment: "Pane context menu: edit the selected file (F4).")
        case ("file.trash", _): String(localized: "Delete", comment: "Pane context menu: delete the selection (F8).")
        case ("mark.copyPaths", _): String(localized: "Copy Path", comment: "Pane context menu: copy full paths.")
        case ("archive.pack", _): String(localized: "Compress…", comment: "Pane context menu: pack the selection.")
        default: nil
        }
    }

    private func openWithItem() -> NSMenuItem {
        let item = NSMenuItem(title: String(localized: "Open With", comment: "Pane context submenu listing applications."),
                              action: nil, keyEquivalent: "")
        item.identifier = NSUserInterfaceItemIdentifier("pane.context.openWith")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        if let first = openWithURLs.first {
            let defaultApp = NSWorkspace.shared.urlForApplication(toOpen: first)?.standardizedFileURL
            var seen = Set<URL>()
            var apps: [URL] = []
            if let defaultApp { apps.append(defaultApp); seen.insert(defaultApp) }
            let others = NSWorkspace.shared.urlsForApplications(toOpen: first)
                .map(\.standardizedFileURL)
                .filter { seen.insert($0).inserted }
                .sorted { Self.displayName(of: $0).localizedStandardCompare(Self.displayName(of: $1)) == .orderedAscending }
            apps.append(contentsOf: others)
            for app in apps {
                let name = Self.displayName(of: app)
                let title = app == defaultApp
                    ? String.localizedStringWithFormat(String(localized: "%1$@ (default)", comment: "Default application in the Open With menu."), name)
                    : name
                let appItem = NSMenuItem(title: title, action: #selector(openWithApplication(_:)), keyEquivalent: "")
                appItem.target = self
                appItem.representedObject = app
                let icon = NSWorkspace.shared.icon(forFile: app.path)
                icon.size = NSSize(width: 16, height: 16)
                appItem.image = icon
                submenu.addItem(appItem)
            }
            if !apps.isEmpty { submenu.addItem(.separator()) }
        }
        let other = NSMenuItem(title: String(localized: "Other…", comment: "Open With: choose another application."),
                               action: #selector(chooseOtherApplication(_:)), keyEquivalent: "")
        other.target = self
        other.isEnabled = !openWithURLs.isEmpty
        submenu.addItem(other)
        item.submenu = submenu
        item.isEnabled = !openWithURLs.isEmpty
        return item
    }

    private static func displayName(of app: URL) -> String {
        let name = FileManager.default.displayName(atPath: app.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    @objc func openWithApplication(_ sender: NSMenuItem) {
        guard let app = sender.representedObject as? URL else { return }
        open(openWithURLs, with: app)
    }

    @objc private func chooseOtherApplication(_ sender: NSMenuItem) {
        let urls = openWithURLs
        guard !urls.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Open", comment: "Pane context menu: open the selected entry.")
        panel.message = String(localized: "Choose an application to open the selection.",
                               comment: "Open With Other panel message.")
        guard panel.runModal() == .OK, let app = panel.url else { return }
        open(urls, with: app)
    }

    private func open(_ urls: [URL], with app: URL) {
        applicationLauncher().open(urls, withApplicationAt: app) { [weak self] error in
            guard let error else { return }
            Task { @MainActor [weak self] in
                self?.onStatus?(String.localizedStringWithFormat(
                    String(localized: "Could not open with %1$@: %2$@", comment: "Open With failure status."),
                    Self.displayName(of: app), error.localizedDescription
                ))
            }
        }
    }
}
