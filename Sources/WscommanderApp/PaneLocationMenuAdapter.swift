import AppKit
import Foundation
import WscommanderCore

@MainActor
final class PaneLocationMenuAdapter: NSObject, NSMenuDelegate {
    let control = NSPopUpButton()
    var onSelectLocation: ((PaneLocation) -> Void)?
    var onOpenNetworkVolumes: (() -> Void)?
    private(set) var isMenuOpen = false

    private var location: PaneLocation?
    private var recentLocations: [PaneLocation] = []
    private var sizeFormat: FileSizeFormat = .dynamic
    private var displayString: ((PaneLocation) -> String)?

    init(paneID: String) {
        super.init()
        control.setAccessibilityLabel(String(localized: "Current volume and recent locations"))
        control.setAccessibilityHelp(String(localized: "Choose a volume or recent location"))
        control.cell?.wraps = false
        control.cell?.lineBreakMode = .byTruncatingTail
        control.setAccessibilityIdentifier("pane-\(paneID)-volume-menu")
        control.target = self
        control.action = #selector(selectCurrentLocation(_:))
        control.menu?.delegate = self
    }

    func render(location: PaneLocation, recentLocations: [PaneLocation],
                sizeFormat: FileSizeFormat, displayString: @escaping (PaneLocation) -> String) {
        self.location = location
        self.recentLocations = recentLocations
        self.sizeFormat = sizeFormat
        self.displayString = displayString
        rebuildMenu()
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === control.menu else { return }
        isMenuOpen = true
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === control.menu, !isMenuOpen else { return }
        rebuildMenu()
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === control.menu else { return }
        isMenuOpen = false
    }

    @objc private func selectCurrentLocation(_ sender: NSPopUpButton) {
        if let location = sender.selectedItem?.representedObject as? PaneLocation {
            onSelectLocation?(location)
        }
    }

    @objc private func chooseLocation(_ sender: NSMenuItem) {
        if let location = sender.representedObject as? PaneLocation {
            onSelectLocation?(location)
        }
    }

    @objc private func openNetworkVolumes(_ sender: NSMenuItem) {
        control.selectItem(at: 0)
        onOpenNetworkVolumes?()
    }

    private func rebuildMenu() {
        guard let location, let displayString else { return }
        control.removeAllItems()
        let display = displayString(location)
        let volumes: [MountedVolume]
        let currentTitle: String
        let currentImage: NSImage?
        let currentNetworkVolume: NetworkVolumeInfo?
        if case .local(let url) = location {
            volumes = NetworkVolumeMounter.mountedVolumes().filter(\.isBrowsable)
            let volume = MountedVolume.containing(url, among: volumes)
            currentTitle = volume.map(volumeName) ?? url.lastPathComponent
            currentImage = volume.flatMap(volumeIcon)
                ?? NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            currentNetworkVolume = volume?.networkVolume
        } else {
            volumes = []
            currentTitle = display
            currentNetworkVolume = nil
            let imageName: String
            if case .archive = location { imageName = "archivebox" } else { imageName = "network" }
            currentImage = NSImage(systemSymbolName: imageName, accessibilityDescription: nil)
        }
        let current = NSMenuItem(title: currentTitle.isEmpty ? display : currentTitle,
                                 action: #selector(chooseLocation(_:)), keyEquivalent: "")
        current.target = self
        current.representedObject = location
        current.image = currentImage
        current.toolTip = currentNetworkVolume?.serverURL?.absoluteString
        control.menu?.addItem(current)
        control.menu?.addItem(.separator())
        let recentHeader = NSMenuItem(title: String(localized: "Recent"), action: nil, keyEquivalent: "")
        recentHeader.isEnabled = false
        control.menu?.addItem(recentHeader)
        for recent in recentLocations.reversed() {
            let item = NSMenuItem(title: displayString(recent), action: #selector(chooseLocation(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = recent
            control.menu?.addItem(item)
        }
        if case .local = location {
            control.menu?.addItem(.separator())
            let homeURL = FileManager.default.homeDirectoryForCurrentUser
            let home = addMenuItem(title: String(localized: "Home"), location: .local(homeURL))
            home.image = MountedVolume.containing(homeURL, among: volumes)?.isLocal == true
                ? NSWorkspace.shared.icon(forFile: homeURL.path)
                : NSImage(systemSymbolName: "house", accessibilityDescription: nil)
            for volume in volumes where volume.networkVolume == nil {
                let available = volume.availableCapacity.map { PaneStatusModel.formatSize($0, format: sizeFormat) } ?? "?"
                let name = volumeName(volume)
                let title = String.localizedStringWithFormat(String(localized: "%@ · %@ free"), name, available)
                let item = addMenuItem(title: title, location: .local(volume.url))
                item.image = volumeIcon(volume)
            }
        }
        control.menu?.addItem(.separator())
        let networkVolumes = NSMenuItem(title: String(localized: "Network Volumes…"),
                                        action: #selector(openNetworkVolumes(_:)), keyEquivalent: "")
        networkVolumes.target = self
        networkVolumes.image = networkIcon
        control.menu?.addItem(networkVolumes)
        for volume in volumes.compactMap(\.networkVolume) {
            let item = addMenuItem(title: volume.name, location: .local(volume.url))
            item.image = networkIcon
            item.toolTip = volume.serverURL?.absoluteString ?? volume.url.path
        }
    }

    private var networkIcon: NSImage? {
        NSImage(systemSymbolName: "network", accessibilityDescription: String(localized: "Network volume"))
    }

    private func volumeName(_ volume: MountedVolume) -> String {
        guard volume.isLocal else { return volume.networkVolume?.name ?? volume.url.lastPathComponent }
        let values = try? volume.url.resourceValues(forKeys: [.volumeNameKey])
        return values?.volumeName ?? volume.url.lastPathComponent
    }

    private func volumeIcon(_ volume: MountedVolume) -> NSImage? {
        volume.isLocal ? NSWorkspace.shared.icon(forFile: volume.url.path) : networkIcon
    }

    @discardableResult
    private func addMenuItem(title: String, location: PaneLocation) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(chooseLocation(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = location
        control.menu?.addItem(item)
        return item
    }
}
