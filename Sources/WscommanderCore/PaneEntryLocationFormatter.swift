import Foundation

public struct PaneEntryLocationDisplay: Equatable, Sendable {
    public let text: String
    public let toolTip: String?

    public init(text: String, toolTip: String?) {
        self.text = text
        self.toolTip = toolTip
    }
}

public enum PaneEntryLocationFormatter {
    public static func format(entry: PaneEntry,
                              paneLocation: PaneLocation,
                              mountedVolumes: [MountedVolume],
                              localVolumeNames: [URL: String],
                              remoteProfile: RemoteConnectionProfile?,
                              homeDirectory: String) -> PaneEntryLocationDisplay {
        guard entry.name != ".." else { return PaneEntryLocationDisplay(text: "", toolTip: nil) }
        switch entry.reference {
        case .local(let url):
            return formatLocalURL(url, paneLocation: paneLocation, mountedVolumes: mountedVolumes,
                                  localVolumeNames: localVolumeNames, homeDirectory: homeDirectory)
        case .remote(let profileID, let path):
            if let profile = remoteProfile {
                let proto = profile.protocolKind.title
                if profile.protocolKind.usesHTTPS {
                    return PaneEntryLocationDisplay(text: "\(profile.protocolKind == .s3 ? profile.remoteLabel : profile.host) · \(proto)",
                                                    toolTip: profile.httpDisplayPath(path))
                }
                let defaultPort = profile.protocolKind == .ftp ? 21 : 22
                let host = profile.port == defaultPort ? profile.host : "\(profile.host):\(profile.port)"
                let user = profile.username.isEmpty ? "" : "\(profile.username)@"
                let normalizedPath = RemotePaneLocationProvider.normalize(path)
                return PaneEntryLocationDisplay(
                    text: "\(host) · \(proto)",
                    toolTip: "\(profile.protocolKind.rawValue)://\(user)\(host)\(normalizedPath)"
                )
            }
            return PaneEntryLocationDisplay(text: profileID, toolTip: path)
        case .archive(let archiveURL, let innerPath):
            let hostDisplay = formatLocalURL(archiveURL, paneLocation: paneLocation, mountedVolumes: mountedVolumes,
                                             localVolumeNames: localVolumeNames, homeDirectory: homeDirectory)
            let archiveName = archiveURL.lastPathComponent
            let cleanInner = innerPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let text = hostDisplay.text.isEmpty ? archiveName : "\(archiveName) · \(hostDisplay.text)"
            let toolTip = cleanInner.isEmpty ? archiveURL.path : "\(archiveURL.path)!/\(cleanInner)"
            return PaneEntryLocationDisplay(text: text, toolTip: toolTip)
        }
    }

    private static func formatLocalURL(_ url: URL,
                                       paneLocation: PaneLocation,
                                       mountedVolumes: [MountedVolume],
                                       localVolumeNames: [URL: String],
                                       homeDirectory: String) -> PaneEntryLocationDisplay {
        let standardizedURL = url.standardizedFileURL
        let standardizedPath = standardizedURL.path
        if let volume = MountedVolume.containing(standardizedURL, among: mountedVolumes) {
            if !volume.isLocal {
                let volumeName = volume.networkVolume?.name ?? volume.url.lastPathComponent
                let serverLabel = volume.networkLabel ?? volume.networkVolume?.protocolName
                let toolTip = volume.networkVolume?.serverURL?.absoluteString ?? standardizedPath
                if case .local(let dir) = paneLocation,
                   dir.standardizedFileURL.path == "/Volumes",
                   standardizedPath == volume.url.standardizedFileURL.path {
                    return PaneEntryLocationDisplay(text: serverLabel ?? volumeName, toolTip: toolTip)
                }
                let text = serverLabel.map { "\(volumeName) · \($0)" } ?? volumeName
                return PaneEntryLocationDisplay(text: text, toolTip: toolTip)
            }
            let home = URL(fileURLWithPath: homeDirectory, isDirectory: true).standardizedFileURL.path
            let ubiquitousRoot = home + "/Library/Mobile Documents/com~apple~CloudDocs"
            if standardizedPath == ubiquitousRoot || standardizedPath.hasPrefix(ubiquitousRoot + "/") {
                return PaneEntryLocationDisplay(text: "iCloud Drive", toolTip: standardizedPath)
            }
            let cloudStoragePrefix = home + "/Library/CloudStorage/"
            if standardizedPath.hasPrefix(cloudStoragePrefix) {
                let remainder = String(standardizedPath.dropFirst(cloudStoragePrefix.count))
                if let provider = remainder.split(separator: "/").first, !provider.isEmpty {
                    return PaneEntryLocationDisplay(text: String(provider), toolTip: standardizedPath)
                }
            }
            let volumeRoot = volume.url.standardizedFileURL
            let fallbackName = volumeRoot.path == "/" ? "/" : volumeRoot.lastPathComponent
            let volumeName = localVolumeNames[volumeRoot] ?? fallbackName
            return PaneEntryLocationDisplay(text: volumeName, toolTip: volumeRoot.path)
        }
        return PaneEntryLocationDisplay(text: standardizedURL.deletingLastPathComponent().path, toolTip: standardizedPath)
    }
}
