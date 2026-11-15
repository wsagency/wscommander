import Foundation

/// Chooses the next location to try when a restored pane location cannot be listed at launch.
///
/// Local locations resolve synchronously to the nearest existing ancestor directory on the same
/// volume; the filesystem root and `/Volumes` are not used as fallbacks because they mean the
/// saved volume itself is gone, so Home is used instead. Archive and remote locations step to their
/// provider parent and are retried by the caller. `nil` means there is nothing further to try.
public enum PaneRestoreFallback {
    public static func next(after failed: PaneLocation, home: URL,
                            directoryExists: (URL) -> Bool = Self.directoryExists,
                            fileExists: (URL) -> Bool = Self.fileExists) -> PaneLocation? {
        let homeLocation = PaneLocation.local(home.standardizedFileURL)
        switch failed {
        case .local(let url):
            if url.standardizedFileURL == home.standardizedFileURL { return nil }
            return nearestLocalAncestor(of: url, directoryExists: directoryExists) ?? homeLocation
        case .archive(let archiveURL, let innerPath):
            let components = innerPath.split(separator: "/")
            if !components.isEmpty, fileExists(archiveURL) {
                return .archive(archiveURL: archiveURL, innerPath: components.dropLast().joined(separator: "/"))
            }
            if let container = NestedArchiveCache.containingLocation(for: archiveURL) {
                return container
            }
            return nearestLocalAncestor(of: archiveURL, directoryExists: directoryExists) ?? homeLocation
        case .remote(let profileID, let path):
            let normalized = RemotePaneLocationProvider.normalize(path)
            guard normalized != "/" else { return homeLocation }
            let parent = (normalized as NSString).deletingLastPathComponent
            return .remote(profileID: profileID, path: parent.isEmpty ? "/" : parent)
        }
    }

    static func nearestLocalAncestor(of url: URL, directoryExists: (URL) -> Bool) -> PaneLocation? {
        let excluded: Set<String> = ["/", "/Volumes"]
        var candidate = url.standardizedFileURL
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
}
