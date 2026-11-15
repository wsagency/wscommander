import Foundation

/// Chooses the next location to try when a restored pane location cannot be listed at launch.
///
/// Local locations resolve synchronously to the nearest existing ancestor directory on the same
/// volume; the filesystem root and `/Volumes` are not used as fallbacks because they mean the
/// saved volume itself is gone, so Home is used instead. A directory directly inside `/Volumes`
/// that is not a mount point is a leftover of an unmounted volume and also counts as gone. Archive and remote locations step to their
/// provider parent and are retried by the caller. `nil` means there is nothing further to try.
public enum PaneRestoreFallback {
    public static func next(after failed: PaneLocation, home: URL,
                            directoryExists: (URL) -> Bool = Self.directoryExists,
                            fileExists: (URL) -> Bool = Self.fileExists,
                            isMountPoint: (URL) -> Bool = Self.isMountPoint) -> PaneLocation? {
        let homeLocation = PaneLocation.local(home.standardizedFileURL)
        switch failed {
        case .local(let url):
            if url.standardizedFileURL == home.standardizedFileURL { return nil }
            return nearestLocalAncestor(of: url, directoryExists: directoryExists, isMountPoint: isMountPoint) ?? homeLocation
        case .archive(let archiveURL, let innerPath):
            let components = innerPath.split(separator: "/")
            if !components.isEmpty, fileExists(archiveURL) {
                return .archive(archiveURL: archiveURL, innerPath: components.dropLast().joined(separator: "/"))
            }
            if let container = NestedArchiveCache.containingLocation(for: archiveURL) {
                return container
            }
            return nearestLocalAncestor(of: archiveURL, directoryExists: directoryExists,
                                         isMountPoint: isMountPoint) ?? homeLocation
        case .remote(let profileID, let path):
            let normalized = RemotePaneLocationProvider.normalize(path)
            guard normalized != "/" else { return homeLocation }
            let parent = (normalized as NSString).deletingLastPathComponent
            return .remote(profileID: profileID, path: parent.isEmpty ? "/" : parent)
        }
    }

    static func nearestLocalAncestor(of url: URL, directoryExists: (URL) -> Bool,
                                     isMountPoint: (URL) -> Bool) -> PaneLocation? {
        let excluded: Set<String> = ["/", "/Volumes"]
        var candidate = url.standardizedFileURL
        let components = candidate.pathComponents
        if components.count > 2, components[1] == "Volumes",
           !isMountPoint(URL(fileURLWithPath: "/Volumes/\(components[2])", isDirectory: true)) {
            return nil
        }
        while true {
            let parent = candidate.deletingLastPathComponent().standardizedFileURL
            guard parent != candidate, !excluded.contains(parent.path) else { return nil }
            if directoryExists(parent) { return .local(parent) }
            candidate = parent
        }
    }

    public static func directoryExists(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    public static func fileExists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    /// True when a volume is mounted exactly at `url` after resolving symlinks, so the boot volume's
    /// `/Volumes` alias counts while an empty directory left behind by an unmounted volume does not.
    public static func isMountPoint(_ url: URL) -> Bool {
        let resolved = url.resolvingSymlinksInPath().path
        var info = statfs()
        guard statfs(resolved, &info) == 0 else { return false }
        let mountPath = withUnsafeBytes(of: &info.f_mntonname) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        return mountPath == resolved
    }

    /// What a `stat` of a path reports, reduced to what restore fallback needs.
    public enum PathProbe: Equatable, Sendable {
        case directory
        case file
        /// `ENOENT` or `ENOTDIR`: nothing exists at the path, including an unmounted volume.
        case missing
        /// Any other failure (permissions, I/O); the path may still exist.
        case inaccessible
    }

    public static func probe(_ url: URL) -> PathProbe {
        var info = stat()
        guard stat(url.path, &info) == 0 else {
            return errno == ENOENT || errno == ENOTDIR ? .missing : .inaccessible
        }
        return info.st_mode & S_IFMT == S_IFDIR ? .directory : .file
    }

    /// True only when a failed listing means the location itself is gone, so restore may move the
    /// pane. Permission, I/O, network, and authentication failures keep the saved location.
    public static func isLocationMissing(_ location: PaneLocation, error: Error,
                                         probe: (URL) -> PathProbe = Self.probe) -> Bool {
        switch location {
        case .local(let url):
            return [.missing, .file].contains(probe(url))
        case .archive(let archiveURL, _):
            return [.missing, .directory].contains(probe(archiveURL))
        case .remote:
            if case RemoteFileSystemError.notFound = error { return true }
            return false
        }
    }
}

/// Tracks which restored tabs may still fall back to an available location. Each tab restored at
/// launch is eligible until its first listing commits or fails; navigating a tab before then, and
/// any later refresh or navigation, never triggers fallback.
public struct PaneRestoreTracker: Sendable {
    private var pendingTabs: Set<UUID>
    private var fallbackTargets: [UUID: PaneLocation] = [:]

    public init(tabIDs: [UUID]) { pendingTabs = Set(tabIDs) }

    /// Call when a listing starts. `isReload` is true when the tab reloads its current location
    /// (the first display of a restored tab) rather than navigating. Returns whether this listing is
    /// a restore attempt whose failure may fall back.
    public mutating func beginLoad(tab: UUID, destination: PaneLocation, isReload: Bool) -> Bool {
        if let target = fallbackTargets.removeValue(forKey: tab), target == destination { return true }
        guard pendingTabs.contains(tab) else { return false }
        if isReload { return true }
        pendingTabs.remove(tab)
        return false
    }

    public mutating func loadCommitted(tab: UUID) { pendingTabs.remove(tab) }

    /// Consumes the tab's eligibility and returns the location to try next, or nil to keep the
    /// pane in place and report the error.
    public mutating func loadFailed(tab: UUID, location: PaneLocation, isMissing: Bool, home: URL,
                                    directoryExists: (URL) -> Bool = PaneRestoreFallback.directoryExists,
                                    fileExists: (URL) -> Bool = PaneRestoreFallback.fileExists,
                                    isMountPoint: (URL) -> Bool = PaneRestoreFallback.isMountPoint) -> PaneLocation? {
        pendingTabs.remove(tab)
        guard isMissing,
              let next = PaneRestoreFallback.next(after: location, home: home, directoryExists: directoryExists,
                                                  fileExists: fileExists, isMountPoint: isMountPoint),
              next != location else { return nil }
        fallbackTargets[tab] = next
        return next
    }
}
