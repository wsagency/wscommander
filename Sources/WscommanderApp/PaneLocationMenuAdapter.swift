import AppKit
import Foundation
import WscommanderCore

@MainActor
final class PaneLocationMenuAdapter: NSObject, NSMenuDelegate {
    let control = NSPopUpButton()
    var onSelectLocation: ((PaneLocation) -> Void)?
    private(set) var isMenuOpen = false

    private var location: PaneLocation?
    private var recentLocations: [PaneLocation] = []
    private var sizeFormat: FileSizeFormat = .dynamic
    private var displayString: ((PaneLocation) -> String)?
    private var mountedNetworkVolumes: [NetworkVolumeInfo] = []
    private var mountedNetworkVolumesTask: Task<Void, Never>?
    private var needsMountedNetworkVolumesRefresh = false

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
        refreshMountedNetworkVolumes()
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

    private func refreshMountedNetworkVolumes() {
        guard mountedNetworkVolumesTask == nil else {
            needsMountedNetworkVolumesRefresh = true
            return
        }
        mountedNetworkVolumesTask = Task { [weak self] in
            let volumes = await Task.detached(priority: .utility) {
                NetworkVolumeMounter.mountedNetworkVolumes()
            }.value
            guard let self else { return }
            mountedNetworkVolumes = volumes
            let shouldRefreshAgain = needsMountedNetworkVolumesRefresh
            needsMountedNetworkVolumesRefresh = false
            mountedNetworkVolumesTask = nil
            rebuildMenu()
            if shouldRefreshAgain { refreshMountedNetworkVolumes() }
        }
    }

    private func rebuildMenu() {
        guard let location, let displayString else { return }
        control.removeAllItems()
        let display = displayString(location)
        let currentTitle: String
        let currentImage: NSImage?
        let currentNetworkVolume: NetworkVolumeInfo?
        if case .local(let url) = location {
            let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeNameKey, .volumeAvailableCapacityKey], options: [.skipHiddenVolumes]) ?? []
            let volume = mounted
                .filter { isPath(url, inside: $0) }
                .max { $0.standardizedFileURL.path.count < $1.standardizedFileURL.path.count } ?? url
            let values = try? volume.resourceValues(forKeys: [.volumeNameKey])
            currentTitle = values?.volumeName ?? volume.lastPathComponent
            currentNetworkVolume = networkVolume(containing: url)
            currentImage = currentNetworkVolume == nil
                ? NSWorkspace.shared.icon(forFile: volume.path)
                : NSImage(systemSymbolName: "network", accessibilityDescription: String(localized: "Network volume"))
        } else {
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
            let home = addMenuItem(title: String(localized: "Home"), location: .local(FileManager.default.homeDirectoryForCurrentUser))
            home.image = NSWorkspace.shared.icon(forFile: FileManager.default.homeDirectoryForCurrentUser.path)
            let networkPaths = Set(mountedNetworkVolumes.map { $0.url.standardizedFileURL.path })
            let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeNameKey, .volumeAvailableCapacityKey], options: [.skipHiddenVolumes]) ?? []
            for volume in volumes where !networkPaths.contains(volume.standardizedFileURL.path) {
                let capacity = try? volume.resourceValues(forKeys: [.volumeNameKey, .volumeAvailableCapacityKey])
                let available = capacity?.volumeAvailableCapacity.map { PaneStatusModel.formatSize(Int64($0), format: sizeFormat) } ?? "?"
                let name = capacity?.volumeName ?? volume.lastPathComponent
                let title = String.localizedStringWithFormat(String(localized: "%@ · %@ free"), name, available)
                let item = addMenuItem(title: title, location: .local(volume))
                item.image = NSWorkspace.shared.icon(forFile: volume.path)
            }
            if !mountedNetworkVolumes.isEmpty {
                control.menu?.addItem(.separator())
                let networkHeader = NSMenuItem(title: String(localized: "Network Volumes"), action: nil, keyEquivalent: "")
                networkHeader.isEnabled = false
                control.menu?.addItem(networkHeader)
                for volume in mountedNetworkVolumes {
                    let item = addMenuItem(title: volume.name, location: .local(volume.url))
                    item.image = NSWorkspace.shared.icon(forFile: volume.url.path)
                    item.toolTip = volume.serverURL?.absoluteString ?? volume.url.path
                }
            }
        }
    }

    private func networkVolume(containing url: URL) -> NetworkVolumeInfo? {
        mountedNetworkVolumes
            .filter { isPath(url, inside: $0.url) }
            .max { $0.url.standardizedFileURL.path.count < $1.url.standardizedFileURL.path.count }
    }
    private func isPath(_ location: URL, inside root: URL) -> Bool {
        let path = location.standardizedFileURL.path
        let rootPath = root.standardizedFileURL.path
        return path == rootPath || path.hasPrefix(rootPath == "/" ? "/" : rootPath + "/")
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
