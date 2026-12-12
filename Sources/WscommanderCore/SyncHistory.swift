import Darwin
import Foundation

/// A custom directory is chosen explicitly. Only the per-root default may be created
/// on demand. A missing directory that appears between preview and apply is a change.
struct SyncHistory: Sendable {
    let base: URL
    private var identity: SyncIdentity?
    let customFolder: SyncIdentity?

    static func customIdentity(_ url: URL) throws -> SyncIdentity {
        guard ProtectedLocations().refusal(for: url.path) == nil,
              let stamp = try SyncStamp.read(url), stamp.identity.directory else { throw SyncFailure.unsafeHistory }
        return stamp.identity
    }

    static func capture(_ profile: SyncProfile) throws -> [Self] {
        if let base = profile.versionFolder {
            let pin = try customIdentity(base)
            return Array(repeating: Self(base: base, identity: pin, customFolder: pin), count: 2)
        }
        return try [profile.left, profile.right].map { root in
            let base = root.appendingPathComponent(DirectorySync.historyName, isDirectory: true)
            let id = profile.recoveryPolicy == .versioning ? try SyncStamp.read(base)?.identity : nil
            guard id?.directory != false else { throw SyncFailure.unsafeHistory }
            return Self(base: base, identity: id, customFolder: nil)
        }
    }

    func validate(on device: dev_t) throws {
        guard try SyncStamp.read(base)?.identity == identity, identity?.device ?? device == device else {
            throw SyncFailure.unsafeHistory
        }
    }

    /// Only ENOENT below an unchanged base means an old record has already gone.
    /// A substituted base, symlink, non-directory, other device or read error still aborts.
    mutating func versionPath(folder: String, path: String, on device: dev_t, create: Bool) throws -> URL? {
        guard DirectorySync.validPath(path), DirectorySync.validPath(folder), !folder.contains("/"),
              UUID(uuidString: String(folder.suffix(36))) != nil else { throw SyncFailure.invalidProfile }
        try validate(on: device)
        if create && identity == nil {
            guard mkdir(base.path, 0o700) == 0 else { throw CorePOSIXError(code: errno, path: base.path) }
            identity = try SyncStamp.read(base)?.identity
        }
        if !create && identity == nil { return nil }
        guard var parent = identity, parent.directory, parent.device == device else { throw SyncFailure.unsafeHistory }
        var result = base
        for component in [folder] + path.split(separator: "/").dropLast().map(String.init) {
            result.appendPathComponent(component, isDirectory: true)
            if create && mkdir(result.path, 0o700) != 0 { throw CorePOSIXError(code: errno, path: result.path) }
            guard let stamp = try SyncStamp.read(result) else {
                guard !create, try SyncStamp.read(result.deletingLastPathComponent())?.identity == parent else {
                    throw SyncFailure.changed(result.path)
                }
                try validate(on: device)
                return nil
            }
            guard stamp.identity.directory, stamp.identity.device == device else { throw SyncFailure.changed(result.path) }
            parent = stamp.identity
        }
        return result.appendingPathComponent((path as NSString).lastPathComponent)
    }
}
