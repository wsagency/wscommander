import Darwin
import Foundation

/// The temporary entries an operation creates next to what it works on, and the one rule for
/// taking them away again.
///
/// A staged name is only a name. Another program can rename the entry away and put something
/// else there while the operation still runs, and removing "the staged file" by its path would
/// then remove that. So every staged entry is recorded when it is created (`Identity`: device
/// and file number), and cleanup removes what has the name only while it is still that entry.
/// Anything else is kept, and the failure names it (`kept(at:)`).
///
/// How the identity is known:
/// - a file this process creates is read from the descriptor that created it;
/// - a folder is read from a descriptor opened directly after `mkdir`, without following a link;
/// - an entry made by a call that hands back no descriptor (a clone, a symbolic link) is read
///   directly after that call.
/// What is inside a folder the operation created is the operation's: files that other code or
/// another process writes for it (an extraction, an archive tool) go into such a folder, and
/// the folder is emptied through descriptors, never by path.
///
/// Not covered: a swap in the instant between the call that creates an entry and the read of
/// its identity, or between the last comparison and the removal; and a volume that gives a new
/// file the number of one that was just deleted.
enum StagedEntry {
    struct Identity: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
        }
    }

    /// The entry an open descriptor holds.
    static func identity(of descriptor: Int32) -> Identity? {
        var info = stat()
        return fstat(descriptor, &info) == 0 ? Identity(info) : nil
    }

    /// The entry that has the name `name` in the folder `parent` now, without following a link.
    static func identity(named name: String, in parent: Int32) -> Identity? {
        var info = stat()
        return name.withCString({ fstatat(parent, $0, &info, AT_SYMLINK_NOFOLLOW) }) == 0 ? Identity(info) : nil
    }

    /// The entry that has the path now, without following a link.
    static func identity(at url: URL) -> Identity? {
        var info = stat()
        return url.withUnsafeFileSystemRepresentation({ $0.map { lstat($0, &info) } ?? -1 }) == 0 ? Identity(info) : nil
    }

    /// Creates the staged file at `url`, which must be unused. The caller writes through the
    /// descriptor and closes it.
    static func createFile(at url: URL, mode: mode_t = 0o600) throws -> (descriptor: Int32, identity: Identity) {
        let descriptor = url.withUnsafeFileSystemRepresentation { path in
            path.map { open($0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode) } ?? -1
        }
        guard descriptor >= 0 else { throw CorePOSIXError(code: errno, path: url.path) }
        guard let identity = identity(of: descriptor) else {
            let code = errno
            _ = close(descriptor)
            throw CorePOSIXError(code: code, path: url.path)
        }
        return (descriptor, identity)
    }

    /// Creates the staging folder at `url`, which must be unused, for this user only.
    static func createFolder(at url: URL) throws -> Identity {
        guard url.withUnsafeFileSystemRepresentation({ $0.map { mkdir($0, 0o700) } ?? -1 }) == 0 else {
            throw CorePOSIXError(code: errno, path: url.path)
        }
        let descriptor = openFolder(url)
        guard descriptor >= 0 else { throw CorePOSIXError(code: errno, path: url.path) }
        defer { _ = close(descriptor) }
        guard let identity = identity(of: descriptor) else { throw CorePOSIXError(code: errno, path: url.path) }
        return identity
    }

    /// Moves the finished entry `name` out of the staging folder `folder` to `sibling`, a name
    /// next to that folder, without replacing anything. Returns what was moved.
    static func take(_ name: String, outOf folder: URL, created: Identity, to sibling: URL) throws -> Identity {
        let descriptor = openFolder(folder)
        guard descriptor >= 0 else { throw CorePOSIXError(code: errno, path: folder.path) }
        defer { _ = close(descriptor) }
        guard identity(of: descriptor) == created else { throw CorePOSIXError(code: ESTALE, path: folder.path) }
        let parent = openFolder(sibling.deletingLastPathComponent(), followingLinks: true)
        guard parent >= 0 else { throw CorePOSIXError(code: errno, path: sibling.path) }
        defer { _ = close(parent) }
        guard let moved = identity(named: name, in: descriptor) else {
            throw CorePOSIXError(code: errno, path: folder.appendingPathComponent(name).path)
        }
        let renamed = name.withCString { from in
            sibling.lastPathComponent.withCString { renameatx_np(descriptor, from, parent, $0, UInt32(RENAME_EXCL)) }
        }
        guard renamed == 0 else { throw CorePOSIXError(code: errno, path: sibling.path) }
        return moved
    }

    /// A folder the operation creates next to `staged`, for something that makes its output by
    /// a path: another process (an archive tool), or code that cannot say what it created (a
    /// remote provider). The output is written to `output`, inside the folder. `deliver` moves
    /// the finished output to `staged`, which must be unused, and removes the folder; the
    /// caller publishes or removes that file and no other.
    struct Workshop {
        let staged: URL
        let folder: URL
        let created: Identity
        var output: URL { folder.appendingPathComponent(staged.lastPathComponent) }

        init(for staged: URL) throws {
            self.staged = staged
            folder = staged.deletingLastPathComponent().appendingPathComponent(".wscommander-work-\(UUID().uuidString)", isDirectory: true)
            created = try StagedEntry.createFolder(at: folder)
        }

        /// The staged file as it is now under its staged name. When this throws, nothing is
        /// left under either name, or the error says what stayed.
        func deliver() throws -> Identity {
            let file: Identity
            do { file = try StagedEntry.take(output.lastPathComponent, outOf: folder, created: created, to: staged) }
            catch { throw abandon(after: error) }
            if let kept = LocalFileOperations.discardingFolder(folder, created: created, after: nil) {
                throw LocalFileOperations.discarding(staged, created: file, after: kept)
            }
            return file
        }

        /// Removes the folder with what is in it. Returns what to report: `error`, with what
        /// stayed under the folder's name.
        func abandon(after error: Error) -> Error {
            LocalFileOperations.discardingFolder(folder, created: created, after: error) ?? error
        }
    }

    /// Takes away the staged entry at `url`, a file or a folder with everything in it, while
    /// the name still holds the entry that was created (`created`). Nil when nothing has the
    /// name any more. Otherwise the sentence to report: the entry is not the operation's (or
    /// nothing was recorded about it) and was kept, or it could not be removed.
    static func remove(_ url: URL, created: Identity?) -> String? {
        let name = url.lastPathComponent
        let parent = openFolder(url.deletingLastPathComponent(), followingLinks: true)
        guard parent >= 0 else {
            // The folder is gone, and the entry with it; a folder that cannot be opened keeps it.
            return errno == ENOENT ? nil : remains(at: url.path, isFolder: false)
        }
        defer { _ = close(parent) }
        var info = stat()
        guard name.withCString({ fstatat(parent, $0, &info, AT_SYMLINK_NOFOLLOW) }) == 0 else {
            return errno == ENOENT ? nil : remains(at: url.path, isFolder: false)
        }
        guard let created, Identity(info) == created else { return kept(at: url.path) }
        let isFolder = info.st_mode & S_IFMT == S_IFDIR
        if isFolder {
            let folder = name.withCString { openat(parent, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
            guard folder >= 0 else { return remains(at: url.path, isFolder: true) }
            defer { _ = close(folder) }
            guard identity(of: folder) == created else { return kept(at: url.path) }
            guard empty(folder) else { return remains(at: url.path, isFolder: true) }
            // The name must still be the folder that was emptied.
            guard identity(named: name, in: parent) == created else { return kept(at: url.path) }
        }
        guard name.withCString({ unlinkat(parent, $0, isFolder ? AT_REMOVEDIR : 0) }) == 0 || errno == ENOENT else {
            return remains(at: url.path, isFolder: isFolder)
        }
        return nil
    }

    /// What to report about the staged entry at `url` after something else tried to remove it:
    /// nil when nothing has the name any more; otherwise the sentence that names what stayed.
    static func leftover(at url: URL, created: Identity?) -> String? {
        var info = stat()
        guard url.withUnsafeFileSystemRepresentation({ $0.map { lstat($0, &info) } ?? -1 }) == 0 else { return nil }
        guard let created, Identity(info) == created else { return kept(at: url.path) }
        return remains(at: url.path, isFolder: info.st_mode & S_IFMT == S_IFDIR)
    }

    /// Removes the file a descriptor of this process created at `name` in `parent`, while the
    /// name still holds that file.
    static func unlink(_ name: String, in parent: Int32, createdBy descriptor: Int32) {
        guard let created = identity(of: descriptor), identity(named: name, in: parent) == created else { return }
        _ = name.withCString { unlinkat(parent, $0, 0) }
    }

    /// The same for a file named by its path.
    static func unlink(_ url: URL, createdBy descriptor: Int32) {
        guard let created = identity(of: descriptor) else { return }
        _ = remove(url, created: created)
    }

    /// The sentence for an entry that has a staged name and is not, or cannot be shown to be,
    /// what the operation put there. `path` is local, or a path on a server.
    static func kept(at path: String) -> String {
        String(localized: "A temporary item was kept at \(path), because it could not be confirmed to be the one this operation created.", bundle: .main, comment: "Added to an operation's failure when a hidden temporary file or folder was not deleted, because something else may have taken its name. The placeholder is the full path, local or on a server.")
    }

    private static func remains(at path: String, isFolder: Bool) -> String {
        isFolder ? String(localized: "A temporary folder could not be removed and remains at \(path).", bundle: .main, comment: "Added to an operation's failure when the hidden folder it worked in next to an archive or a destination could not be deleted. The placeholder is the folder's full path.")
            : LocalFileOperations.stagedFileRemains(at: path)
    }

    private static func openFolder(_ url: URL, followingLinks: Bool = false) -> Int32 {
        url.withUnsafeFileSystemRepresentation { path in
            path.map { open($0, O_RDONLY | O_DIRECTORY | O_CLOEXEC | (followingLinks ? 0 : O_NOFOLLOW)) } ?? -1
        }
    }

    /// Removes everything in the folder `folder` holds, through descriptors and without
    /// following links. False when something stayed.
    private static func empty(_ folder: Int32) -> Bool {
        // A descriptor of its own for the listing, so that `folder` keeps its position.
        let listing = openat(folder, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard listing >= 0, let stream = fdopendir(listing) else {
            if listing >= 0 { _ = close(listing) }
            return false
        }
        var names: [String] = []
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name != ".", name != ".." { names.append(name) }
        }
        closedir(stream)
        var emptied = true
        for name in names {
            var info = stat()
            guard name.withCString({ fstatat(folder, $0, &info, AT_SYMLINK_NOFOLLOW) }) == 0 else {
                if errno != ENOENT { emptied = false }
                continue
            }
            var flags: Int32 = 0
            if info.st_mode & S_IFMT == S_IFDIR {
                let child = name.withCString { openat(folder, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
                guard child >= 0 else {
                    emptied = false
                    continue
                }
                let childEmptied = Identity(info) == identity(of: child) && empty(child)
                _ = close(child)
                guard childEmptied else {
                    emptied = false
                    continue
                }
                flags = AT_REMOVEDIR
            }
            if name.withCString({ unlinkat(folder, $0, flags) }) != 0, errno != ENOENT { emptied = false }
        }
        return emptied
    }
}
