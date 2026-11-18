import Darwin
import Foundation

/// Local entries the automation API never moves, renames, trashes, or deletes: `/`, the
/// entries directly in `/`, volume roots, the home folder, and the folders that contain it.
///
/// An entry is identified the way the operation will address it: its parent folder is resolved
/// through every symbolic link, and the final component is taken as it is (a symbolic link is the
/// link, not its target). Both the resolved path and the entry's device and inode are compared,
/// so another name for a protected folder (a symbolic link in the path, `/private/tmp` for
/// `/tmp`, `/System/Volumes/Data/Users` for `/Users`) is recognized.
public struct ProtectedLocations: Sendable, Equatable {
    public struct Refusal: Error, LocalizedError, Equatable, Sendable {
        public let path: String
        public var errorDescription: String? {
            String(localized: "“\(path)” is a top-level folder, a volume, or the home folder (or a folder that contains it), so the automation request did not move, rename, or delete it.", bundle: .main, comment: "Operation failure when an automation API operation would affect a protected location. The placeholder is a path.")
        }
    }

    private struct Identity: Hashable {
        let device: dev_t
        let inode: ino_t
        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
        }
    }

    public let homeDirectory: String

    public init(homeDirectory: String = NSHomeDirectory()) {
        self.homeDirectory = homeDirectory
    }

    /// The home folder's path with every symbolic link in it resolved, as it is now.
    var resolvedHomeDirectory: String { Self.resolved(homeDirectory) ?? homeDirectory }

    private static func resolved(_ path: String) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        return realpath(path, &buffer) == nil ? nil : String(cString: buffer)
    }

    /// The path with its parent folder resolved and its last component unchanged.
    private static func entryPath(_ path: String) -> String? {
        let name = (path as NSString).lastPathComponent
        guard path.hasPrefix("/"), !name.isEmpty, name != "/", name != ".", name != ".." else { return resolved(path) }
        guard let parent = resolved((path as NSString).deletingLastPathComponent) else { return nil }
        return parent == "/" ? "/" + name : parent + "/" + name
    }

    private static func ancestors(of path: String) -> [String] {
        var result: [String] = [], current = path
        while current != "/", !current.isEmpty {
            result.append(current)
            current = (current as NSString).deletingLastPathComponent
        }
        return result
    }

    private func protectedIdentities() -> Set<Identity> {
        var identities = Set<Identity>()
        func add(_ path: String, following: Bool) {
            var info = stat()
            if (following ? stat(path, &info) : lstat(path, &info)) == 0 { identities.insert(Identity(info)) }
        }
        add("/", following: false)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: "/")) ?? [] {
            // The entry itself and, for a link such as /tmp, the folder it stands for.
            add("/" + name, following: false)
            add("/" + name, following: true)
        }
        for path in Self.ancestors(of: Self.resolved(homeDirectory) ?? homeDirectory) { add(path, following: false) }
        return identities
    }

    /// Why the entry at `path` must not be moved, renamed, or deleted; nil when it may be.
    /// A path that cannot be resolved is not refused here: the operation reports it as missing.
    public func refusal(for path: String) -> Refusal? {
        refusals(for: [path]).first ?? nil
    }

    /// `refusal(for:)` for several paths, reading the protected locations once.
    public func refusals(for paths: [String]) -> [Refusal?] {
        let home = resolvedHomeDirectory
        let homeAncestors = Set(Self.ancestors(of: home))
        var identities: Set<Identity>?
        return paths.map { path in
            guard let entry = Self.entryPath(path) else { return nil }
            let components = entry.split(separator: "/")
            if components.count <= 1 || (components.count == 2 && components[0] == "Volumes") || homeAncestors.contains(entry) {
                return Refusal(path: path)
            }
            var info = stat()
            guard lstat(entry, &info) == 0 else { return nil }
            // A folder that is where its file system is mounted is the root of a volume. Device
            // numbers do not show this: the data volume reports the same device as `/`.
            var mount = statfs()
            if info.st_mode & S_IFMT == S_IFDIR, statfs(entry, &mount) == 0 {
                let mountPoint = withUnsafeBytes(of: &mount.f_mntonname) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
                if mountPoint == entry { return Refusal(path: path) }
            }
            if identities == nil { identities = protectedIdentities() }
            return identities!.contains(Identity(info)) ? Refusal(path: path) : nil
        }
    }

    /// Throws the refusal for a local entry that is about to be renamed, moved, or deleted.
    public func validate(_ url: URL) throws {
        if let refusal = refusal(for: url.path) { throw refusal }
    }
}

/// The protected locations of one automation API operation, together with the locations its
/// checks of held folders already found unprotected (see `LocalFileOperations.validateHeldSource`).
/// Used by one removal or merge at a time.
final class HeldFolderProtection {
    let locations: ProtectedLocations
    private var unprotected: Set<String> = []
    /// How often the protected locations were read in full.
    private(set) var fullLookups = 0

    init(_ locations: ProtectedLocations) { self.locations = locations }

    private static func key(_ location: String, _ home: String) -> String { home + "\0" + location }

    /// Whether `location` was found unprotected before while the home folder resolved to `home`.
    func foundUnprotected(_ location: String, home: String) -> Bool {
        unprotected.contains(Self.key(location, home))
    }

    func noteUnprotected(_ location: String, home: String) {
        // One entry per folder that is being emptied; a deep tree does not need them all at once.
        fullLookups += 1
        if unprotected.count >= 256 { unprotected.removeAll(keepingCapacity: true) }
        unprotected.insert(Self.key(location, home))
    }
}
