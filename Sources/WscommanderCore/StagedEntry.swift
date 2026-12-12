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
///
/// A folder the operation works in is not everything that is in it: another program can move
/// its own folder in, or replace an output, at any time while the operation runs. So a work
/// folder (`Folder`) has a record of what was created in it (`Manifest`), entry by entry. Only
/// recorded entries are handed over, and only recorded entries are removed; anything else
/// stays, and the failure names it. The folder is emptied through descriptors, never by path,
/// never beyond the device it is on (a volume mounted inside it is not entered), and only
/// while it is still where it was.
///
/// Code that creates an entry in a work folder records it: with the folder in hand
/// (`Folder.createFile` and its neighbours), or, where the folder is not passed along (an
/// archive reader that extracts to a path, a remote client that downloads to one), through
/// `recording`, the folder the running task works for.
///
/// What a tool writes by path (bsdtar, an external archiver) cannot be recorded as it is
/// created. It is recorded when the tool has exited (`Folder.adopt`), and only what the tool
/// was asked to make: an entry is taken for the tool's when it has a relative path and a kind
/// that the archive lists, and for a file the size it lists. Everything else in the folder
/// is unknown.
///
/// Not covered: a swap in the instant between the call that creates an entry and the read of
/// its identity, or between the last comparison and the removal; a volume that gives a new
/// file the number of one that was just deleted; and, while such a tool runs, the replacement
/// of an entry it has already written by another entry of the same path, kind, and size.
enum StagedEntry {
    struct Identity: Hashable, Sendable {
        let device: dev_t
        let inode: ino_t

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
        }
    }

    /// The work folder the running task creates entries for: what an archive reader or a
    /// remote client creates while it is set is recorded in that folder (`created`).
    @TaskLocal static var recording: Folder?

    /// Records an entry the running code created, in the folder it works for.
    static func created(_ identity: Identity?) { recording?.contents.record(identity) }

    /// The work folder the running task hands entries out of (an upload of what was
    /// extracted): a file that is opened for that must be one the folder records.
    @TaskLocal static var delivering: Folder?

    /// Throws when the running task hands entries out of a work folder and the file
    /// `descriptor` holds, which was opened at `path`, is not one of them.
    static func requireDelivered(_ descriptor: Int32, at path: String) throws {
        guard let folder = delivering, !folder.contents.contains(identity(of: descriptor)) else { return }
        throw LocalFileOperations.stagedEntryKept(at: path)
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

    /// Opens the file at `url` for reading when it is `created`, a file this operation
    /// created; what took its name is not read as the operation's.
    static func openCreated(_ url: URL, _ created: Identity?) throws -> FileHandle {
        let descriptor = url.withUnsafeFileSystemRepresentation { $0.map { open($0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC) } ?? -1 }
        guard descriptor >= 0 else { throw CorePOSIXError(code: errno, path: url.path) }
        guard let created, identity(of: descriptor) == created else {
            _ = close(descriptor)
            throw LocalFileOperations.stagedEntryKept(at: url.path)
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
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
        created(identity)
        return (descriptor, identity)
    }

    /// What an operation created in a folder it works in, by device and file number.
    final class Manifest: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: Set<Identity> = []

        func record(_ identity: Identity?) {
            guard let identity else { return }
            lock.lock()
            entries.insert(identity)
            lock.unlock()
        }

        func contains(_ identity: Identity?) -> Bool {
            guard let identity else { return false }
            lock.lock()
            defer { lock.unlock() }
            return entries.contains(identity)
        }

        var isEmpty: Bool {
            lock.lock()
            defer { lock.unlock() }
            return entries.isEmpty
        }

        /// Takes over what `other` records: entries that are moved from its folder into this one.
        func record(contentsOf other: Manifest) {
            let moved = other.lock.withLock { other.entries }
            lock.lock()
            entries.formUnion(moved)
            lock.unlock()
        }
    }

    /// An entry a tool that writes by path was asked to make, as the archive lists it.
    struct Expected {
        enum Kind { case file, folder, link }
        /// Relative to the folder the tool wrote into.
        let path: String
        let kind: Kind
        /// Nil when the archive does not tell.
        let size: UInt64?

        init(path: String, kind: Kind, size: UInt64? = nil) {
            self.path = path.split(separator: "/", omittingEmptySubsequences: true).joined(separator: "/")
            self.kind = kind
            self.size = size
        }
    }

    /// A folder an operation created to work in, with the record of what it put there.
    struct Folder: Sendable {
        let url: URL
        let created: Identity
        let contents = Manifest()

        /// Runs `body`, which creates entries in the folder, with their record going to it.
        func recording<T>(_ body: () throws -> T) rethrows -> T {
            try StagedEntry.$recording.withValue(self, operation: body)
        }

        func recording<T>(_ body: () async throws -> T) async rethrows -> T {
            try await StagedEntry.$recording.withValue(self, operation: body)
        }

        /// Creates a file in the folder, at `url`, which must be unused. The caller writes
        /// through the descriptor and closes it.
        func createFile(at url: URL, mode: mode_t = 0o600) throws -> (descriptor: Int32, identity: Identity) {
            try recording { try StagedEntry.createFile(at: url, mode: mode) }
        }

        /// Creates the folders of `url` below this folder that do not exist yet.
        func createFolders(to url: URL) throws {
            try recording { try StagedEntry.createFolders(to: url, below: self.url) }
        }

        /// Copies the file, folder, or symbolic link at `source` to `url` in the folder, which
        /// must be unused, and records every entry of the copy as it is created.
        func copy(_ source: URL, to url: URL) throws {
            try StagedEntry.copy(source, to: url, recording: contents)
        }

        /// The entry at `url` in the folder, when it is one that was recorded.
        func owns(_ url: URL) -> Bool { contents.contains(StagedEntry.identity(at: url)) }

        /// Throws unless the entry at `url` is one that was recorded: something else that has
        /// the name is not read, moved, or handed over as the operation's.
        func require(_ url: URL) throws {
            guard owns(url) else { throw unknownEntry(at: url.path) }
        }

        /// Records what a tool that writes by path left in the folder, or below `root` in it:
        /// every entry that `expected` lists, by its relative path and its kind, and for a
        /// file by its size (a file with more than one name is a hard link the tool made; its
        /// size is the linked file's). The folders above a listed entry count as listed.
        /// Nothing else is recorded, nothing on another device, and nothing below an entry
        /// that is not recorded. Called when the tool has exited.
        func adopt(_ expected: [Expected], below root: URL? = nil) {
            var listed: [String: Expected] = [:]
            for entry in expected where !entry.path.isEmpty {
                listed[entry.path] = entry
                var parent = (entry.path as NSString).deletingLastPathComponent
                while !parent.isEmpty, listed[parent] == nil {
                    listed[parent] = Expected(path: parent, kind: .folder)
                    parent = (parent as NSString).deletingLastPathComponent
                }
            }
            let root = root ?? url
            let descriptor = StagedEntry.openFolder(root)
            guard descriptor >= 0 else { return }
            defer { _ = close(descriptor) }
            var info = stat()
            guard fstat(descriptor, &info) == 0, isOwnFolder(Identity(info)) else { return }
            adopt(listed, in: descriptor, prefix: "", device: info.st_dev)
        }

        /// Records everything a tool left below `root` in the folder, on the folder's device:
        /// for an archive whose names cannot be compared with what was extracted (names that
        /// are not UTF-8). Whatever else was put there while the tool ran is recorded with it.
        func adoptAll(below root: URL) {
            let descriptor = StagedEntry.openFolder(root)
            guard descriptor >= 0 else { return }
            defer { _ = close(descriptor) }
            guard isOwnFolder(StagedEntry.identity(of: descriptor)) else { return }
            for name in StagedEntry.names(in: descriptor) ?? [] { StagedEntry.recordTree(named: name, in: descriptor, into: contents) }
        }

        /// The work folder itself, or an entry that was recorded in it.
        private func isOwnFolder(_ identity: Identity?) -> Bool { identity == created || contents.contains(identity) }

        private func adopt(_ listed: [String: Expected], in folder: Int32, prefix: String, device: dev_t) {
            for name in StagedEntry.names(in: folder) ?? [] {
                let path = prefix + name
                var info = stat()
                guard let entry = listed[path], name.withCString({ fstatat(folder, $0, &info, AT_SYMLINK_NOFOLLOW) }) == 0,
                      info.st_dev == device else { continue }
                switch (entry.kind, info.st_mode & S_IFMT) {
                case (.file, S_IFREG):
                    if let size = entry.size, info.st_nlink == 1, UInt64(max(0, info.st_size)) != size { continue }
                    contents.record(Identity(info))
                case (.link, S_IFLNK):
                    contents.record(Identity(info))
                case (.folder, S_IFDIR):
                    let child = name.withCString { openat(folder, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
                    guard child >= 0 else { continue }
                    if StagedEntry.identity(of: child) == Identity(info) {
                        contents.record(Identity(info))
                        adopt(listed, in: child, prefix: path + "/", device: device)
                    }
                    _ = close(child)
                default:
                    continue
                }
            }
        }

        /// The path of the first entry at or below `url` that was not recorded, or is on
        /// another device; nil when the whole tree is the operation's. `url` is the folder
        /// itself, or an entry in it.
        func unknownEntry(in url: URL) -> String? {
            var info = stat()
            guard url.withUnsafeFileSystemRepresentation({ $0.map { lstat($0, &info) } ?? -1 }) == 0 else { return url.path }
            guard isOwnFolder(Identity(info)) else { return url.path }
            guard info.st_mode & S_IFMT == S_IFDIR else { return nil }
            let descriptor = StagedEntry.openFolder(url)
            guard descriptor >= 0 else { return url.path }
            defer { _ = close(descriptor) }
            guard StagedEntry.identity(of: descriptor) == Identity(info) else { return url.path }
            return unknownEntry(in: descriptor, path: url.path, device: info.st_dev)
        }

        private func unknownEntry(in folder: Int32, path: String, device: dev_t) -> String? {
            guard let names = StagedEntry.names(in: folder) else { return path }
            for name in names {
                var info = stat()
                guard name.withCString({ fstatat(folder, $0, &info, AT_SYMLINK_NOFOLLOW) }) == 0, info.st_dev == device,
                      contents.contains(Identity(info)) else { return path + "/" + name }
                guard info.st_mode & S_IFMT == S_IFDIR else { continue }
                let child = name.withCString { openat(folder, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
                guard child >= 0 else { return path + "/" + name }
                defer { _ = close(child) }
                guard StagedEntry.identity(of: child) == Identity(info) else { return path + "/" + name }
                if let unknown = unknownEntry(in: child, path: path + "/" + name, device: device) { return unknown }
            }
            return nil
        }

        /// Throws when something at or below `url` is not the operation's; see `unknownEntry(in:)`.
        func requireTree(at url: URL) throws {
            if let path = unknownEntry(in: url) { throw unknownEntry(at: path) }
        }

        private func unknownEntry(at path: String) -> Error {
            LocalFileOperations.stagedEntryKept(at: path)
        }

        /// Takes away the entry at `url` in the folder, a file or a folder with what was
        /// recorded in it, when it is a recorded entry. Returns what to report otherwise.
        func removeEntry(at url: URL) -> String? {
            guard let identity = StagedEntry.identity(at: url) else { return nil }
            guard contents.contains(identity) else { return StagedEntry.kept(at: url.path) }
            return StagedEntry.remove(url, created: identity, contents: contents)
        }

        /// Removes the folder with what was recorded in it. Nil when nothing has its name any
        /// more; otherwise the sentences to report: what was kept, and where.
        func remove(validating validate: RemovalCheck? = nil,
                    before check: ((_ folder: Int32, _ path: String) throws -> Void)? = nil) -> String? {
            StagedEntry.remove(url, created: created, contents: contents, validating: validate, before: check)
        }
    }

    /// Creates the staging folder at `url`, which must be unused, for this user only.
    static func createFolder(at url: URL) throws -> Folder {
        guard url.withUnsafeFileSystemRepresentation({ $0.map { mkdir($0, 0o700) } ?? -1 }) == 0 else {
            throw CorePOSIXError(code: errno, path: url.path)
        }
        let descriptor = openFolder(url)
        guard descriptor >= 0 else { throw CorePOSIXError(code: errno, path: url.path) }
        defer { _ = close(descriptor) }
        guard let identity = identity(of: descriptor) else { throw CorePOSIXError(code: errno, path: url.path) }
        created(identity)
        return Folder(url: url, created: identity)
    }

    /// Creates the folders of `url` below `root` that do not exist yet, and records each one
    /// it creates in the folder the running task works for. `url` must be `root` or below it.
    static func createFolders(to url: URL, below root: URL) throws {
        let base = root.standardizedFileURL.pathComponents, target = url.standardizedFileURL.pathComponents
        guard target.count >= base.count, Array(target.prefix(base.count)) == base else { throw CorePOSIXError(code: EINVAL, path: url.path) }
        var current = root.standardizedFileURL
        for component in target.dropFirst(base.count) {
            current.appendPathComponent(component, isDirectory: true)
            if current.withUnsafeFileSystemRepresentation({ $0.map { mkdir($0, 0o755) } ?? -1 }) == 0 {
                created(identity(at: current))
            } else if errno != EEXIST {
                throw CorePOSIXError(code: errno, path: current.path)
            }
        }
    }

    /// Records the entry `name` in the folder `parent` holds, and everything below it, as it
    /// is now, without following a link or leaving its device: for a tree that one call of
    /// this process made as a whole (a cloned folder), read directly after that call.
    static func recordTree(named name: String, in parent: Int32, into contents: Manifest) {
        var info = stat()
        guard name.withCString({ fstatat(parent, $0, &info, AT_SYMLINK_NOFOLLOW) }) == 0 else { return }
        recordTree(named: name, in: parent, device: info.st_dev, into: contents)
    }

    /// The same for the entry at `url`.
    static func recordTree(at url: URL, into contents: Manifest) {
        let parent = openFolder(url.deletingLastPathComponent(), followingLinks: true)
        guard parent >= 0 else { return }
        defer { _ = close(parent) }
        recordTree(named: url.lastPathComponent, in: parent, into: contents)
    }

    private static func recordTree(named name: String, in parent: Int32, device: dev_t, into contents: Manifest) {
        var info = stat()
        guard name.withCString({ fstatat(parent, $0, &info, AT_SYMLINK_NOFOLLOW) }) == 0, info.st_dev == device else { return }
        guard info.st_mode & S_IFMT == S_IFDIR else { return contents.record(Identity(info)) }
        let folder = name.withCString { openat(parent, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
        guard folder >= 0 else { return }
        defer { _ = close(folder) }
        guard identity(of: folder) == Identity(info) else { return }
        contents.record(Identity(info))
        for child in names(in: folder) ?? [] { recordTree(named: child, in: folder, device: device, into: contents) }
    }

    /// Copies `source` to `destination`, which must be unused, through descriptors, and
    /// records every entry it creates. A symbolic link is copied as a link.
    private static func copy(_ source: URL, to destination: URL, recording contents: Manifest) throws {
        var info = stat()
        guard source.withUnsafeFileSystemRepresentation({ $0.map { lstat($0, &info) } ?? -1 }) == 0 else {
            throw CorePOSIXError(code: errno, path: source.path)
        }
        switch info.st_mode & S_IFMT {
        case S_IFDIR:
            guard destination.withUnsafeFileSystemRepresentation({ $0.map { mkdir($0, 0o700) } ?? -1 }) == 0 else {
                throw CorePOSIXError(code: errno, path: destination.path)
            }
            let made = openFolder(destination)
            guard made >= 0 else { throw CorePOSIXError(code: errno, path: destination.path) }
            defer { _ = close(made) }
            contents.record(identity(of: made))
            let folder = openFolder(source)
            guard folder >= 0 else { throw CorePOSIXError(code: errno, path: source.path) }
            defer { _ = close(folder) }
            guard let names = names(in: folder) else { throw CorePOSIXError(code: errno, path: source.path) }
            for name in names {
                try copy(source.appendingPathComponent(name), to: destination.appendingPathComponent(name), recording: contents)
            }
            _ = fcopyfile(folder, made, nil, copyfile_flags_t(COPYFILE_METADATA))
        case S_IFLNK:
            var target = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
            let length = source.withUnsafeFileSystemRepresentation { $0.map { readlink($0, &target, Int(PATH_MAX)) } ?? -1 }
            guard length >= 0 else { throw CorePOSIXError(code: errno, path: source.path) }
            target[length] = 0
            guard destination.withUnsafeFileSystemRepresentation({ $0.map { symlink(target, $0) } ?? -1 }) == 0 else {
                throw CorePOSIXError(code: errno, path: destination.path)
            }
            contents.record(identity(at: destination))
        case S_IFREG:
            let input = source.withUnsafeFileSystemRepresentation { $0.map { open($0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC) } ?? -1 }
            guard input >= 0 else { throw CorePOSIXError(code: errno, path: source.path) }
            defer { _ = close(input) }
            let (output, identity) = try createFile(at: destination)
            defer { _ = close(output) }
            contents.record(identity)
            guard fcopyfile(input, output, nil, copyfile_flags_t(COPYFILE_ALL)) == 0 else {
                throw CorePOSIXError(code: errno, path: destination.path)
            }
        default:
            throw CorePOSIXError(code: EFTYPE, path: source.path)
        }
    }

    /// Moves the finished entry `name` out of the work folder `folder` to `sibling`, a name
    /// next to that folder, without replacing anything, and only when it is an entry that was
    /// recorded in the folder. Returns what was moved.
    static func take(_ name: String, outOf folder: Folder, to sibling: URL) throws -> Identity {
        let descriptor = openFolder(folder.url)
        guard descriptor >= 0 else { throw CorePOSIXError(code: errno, path: folder.url.path) }
        defer { _ = close(descriptor) }
        guard identity(of: descriptor) == folder.created else { throw CorePOSIXError(code: ESTALE, path: folder.url.path) }
        let parent = openFolder(sibling.deletingLastPathComponent(), followingLinks: true)
        guard parent >= 0 else { throw CorePOSIXError(code: errno, path: sibling.path) }
        defer { _ = close(parent) }
        guard let moved = identity(named: name, in: descriptor) else {
            throw CorePOSIXError(code: errno, path: folder.url.appendingPathComponent(name).path)
        }
        // Directly before the rename: what has the name must be what was recorded under it.
        guard folder.contents.contains(moved) else { throw LocalFileOperations.stagedEntryChanged }
        let renamed = name.withCString { from in
            sibling.lastPathComponent.withCString { renameatx_np(descriptor, from, parent, $0, UInt32(RENAME_EXCL)) }
        }
        guard renamed == 0 else { throw CorePOSIXError(code: errno, path: sibling.path) }
        return moved
    }

    /// A folder the operation creates next to `staged`, for something that makes its output by
    /// a path: an external archiver, or a remote provider's download. The output is written to
    /// `output`, inside the folder, and recorded: by the code that creates it (`producing`,
    /// `Folder.copy`), or by `adoptOutput` when a tool has exited that may have replaced it.
    /// `deliver` moves the recorded output to `staged`, which must be unused, and removes the
    /// folder; the caller publishes or removes that file and no other. An output that was not
    /// recorded, which includes whatever took its name, is not delivered.
    struct Workshop {
        static let namePrefix = ".wscommander-work-"
        let staged: URL
        let work: Folder
        var folder: URL { work.url }
        var output: URL { folder.appendingPathComponent(staged.lastPathComponent) }

        init(for staged: URL) throws {
            self.staged = staged
            work = try StagedEntry.createFolder(at: staged.deletingLastPathComponent()
                .appendingPathComponent("\(Self.namePrefix)\(UUID().uuidString)", isDirectory: true))
        }

        /// Records the file a tool left under the output's name, after it has exited.
        func adoptOutput() { work.adopt([Expected(path: output.lastPathComponent, kind: .file)]) }

        /// Runs `produce`, code of this process that makes the output and records what it
        /// creates (a remote client's download). A producer that records nothing cannot say
        /// what it created; its output is recorded when it returns, like a tool's.
        func producing<T>(_ produce: () async throws -> T) async rethrows -> T {
            let result = try await work.recording(produce)
            if work.contents.isEmpty { adoptOutput() }
            return result
        }

        /// The staged file as it is now under its staged name. When this throws, nothing is
        /// under the staged name, and the error says what stayed in the folder.
        func deliver() throws -> Identity {
            let file: Identity
            do { file = try StagedEntry.take(output.lastPathComponent, outOf: work, to: staged) }
            catch { throw abandon(after: error) }
            // The file is now where the caller works, and is one of the caller's entries there.
            StagedEntry.created(file)
            if let kept = LocalFileOperations.discardingFolder(work, after: nil) {
                throw LocalFileOperations.discarding(staged, created: file, after: kept)
            }
            return file
        }

        /// Removes the folder with what was recorded in it. Returns what to report: `error`,
        /// with what stayed.
        func abandon(after error: Error) -> Error {
            LocalFileOperations.discardingFolder(work, after: error) ?? error
        }
    }

    /// An additional version check for a recorded child. Called before entering
    /// a directory, then again with `emptied` set just before removing it.
    typealias RemovalCheck = (_ parent: Int32, _ name: String, _ entry: stat, _ emptied: Bool) -> Bool

    /// Takes away the staged entry at `url`, a file or a folder, while the name still holds
    /// the entry that was created (`created`). Of a folder, only what `contents` records is
    /// removed, through descriptors: an entry that is not recorded, or is on another device (a
    /// volume mounted in the folder), stays with everything below it, and so does the folder.
    /// Each folder is asked where it is before every entry taken out of it: one that was moved
    /// is left as it is. `check` is asked then too, and ends the removal when it throws.
    ///
    /// Nil when nothing has the name any more. Otherwise the sentences to report: the entry is
    /// not the operation's (or nothing was recorded about it) and was kept; or what in the
    /// folder was kept, and that the folder remains; or that it could not be removed.
    static func remove(_ url: URL, created: Identity?, contents: Manifest? = nil,
                       validating validate: RemovalCheck? = nil,
                       before check: ((_ folder: Int32, _ path: String) throws -> Void)? = nil) -> String? {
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
            var unknown: [String] = []
            let place = location(of: folder)
            guard empty(folder, at: url.path, device: info.st_dev, contents: contents,
                        validating: validate, before: check, unknown: &unknown) else {
                // A verified clone has a bounded snapshot. Name all of its changed
                // entries, and the folder itself if it moved or more entries arrived.
                let now = location(of: folder)
                let reported = unknown.prefix(validate == nil ? 3 : 4097)
                return (reported.map(kept(at:)) + [remains(at: now == place ? url.path : now ?? url.path, isFolder: true)]).joined(separator: " ")
            }
            // The name must still be the folder that was emptied.
            guard identity(named: name, in: parent) == created else { return kept(at: url.path) }
        }
        guard name.withCString({ unlinkat(parent, $0, isFolder ? AT_REMOVEDIR : 0) }) == 0 || errno == ENOENT else {
            return remains(at: url.path, isFolder: isFolder)
        }
        return nil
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

    fileprivate static func openFolder(_ url: URL, followingLinks: Bool = false) -> Int32 {
        url.withUnsafeFileSystemRepresentation { path in
            path.map { open($0, O_RDONLY | O_DIRECTORY | O_CLOEXEC | (followingLinks ? 0 : O_NOFOLLOW)) } ?? -1
        }
    }

    /// The names in the folder `folder` holds, read through a descriptor of its own, so that
    /// `folder` keeps its position. Nil when it cannot be listed.
    static func names(in folder: Int32, limit: Int = .max) -> [String]? {
        let listing = openat(folder, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard listing >= 0, let stream = fdopendir(listing) else {
            if listing >= 0 { _ = close(listing) }
            return nil
        }
        var names: [String] = []
        defer { closedir(stream) }
        while true {
            errno = 0
            guard let entry = readdir(stream) else { return errno == 0 ? names : nil }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name != ".", name != ".." {
                guard names.count < limit else { return nil }
                names.append(name)
            }
        }
    }

    /// Where the folder a descriptor holds is now.
    private static func location(of folder: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        return fcntl(folder, F_GETPATH, &buffer) == 0 ? String(cString: buffer) : nil
    }

    /// Removes from the folder `folder` holds what `contents` records, through descriptors and
    /// without following links. An entry that is not recorded, or is on another device than
    /// the folder (`device`), stays with what is below it, and its path is added to
    /// `unknown`. Before every entry, the folder must still be where it was when this began
    /// (it is the operation's by its place, too: a folder that was moved away is somebody's),
    /// and `check` must not throw. False when something stayed.
    private static func empty(_ folder: Int32, at path: String, device: dev_t, contents: Manifest?,
                              validating validate: RemovalCheck?,
                              before check: ((_ folder: Int32, _ path: String) throws -> Void)?, unknown: inout [String]) -> Bool {
        guard let names = names(in: folder), let place = location(of: folder) else { return false }
        var emptied = true
        for name in names {
            if let check {
                do { try check(folder, path) } catch { return false }
            }
            guard location(of: folder) == place else { return false }
            var info = stat()
            guard name.withCString({ fstatat(folder, $0, &info, AT_SYMLINK_NOFOLLOW) }) == 0 else {
                if errno != ENOENT {
                    if validate != nil { unknown.append(path + "/" + name) }
                    emptied = false
                }
                continue
            }
            guard info.st_dev == device, contents?.contains(Identity(info)) == true,
                  validate?(folder, name, info, false) != false else {
                unknown.append(path + "/" + name)
                emptied = false
                continue
            }
            var flags: Int32 = 0
            if info.st_mode & S_IFMT == S_IFDIR {
                let child = name.withCString { openat(folder, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
                guard child >= 0 else {
                    if validate != nil { unknown.append(path + "/" + name) }
                    emptied = false
                    continue
                }
                let previous = unknown.count
                let childEmptied = Identity(info) == identity(of: child)
                    && empty(child, at: path + "/" + name, device: device, contents: contents,
                             validating: validate, before: check, unknown: &unknown)
                _ = close(child)
                // The name must still be the folder that was emptied.
                guard childEmptied, identity(named: name, in: folder) == Identity(info) else {
                    if validate != nil, unknown.count == previous { unknown.append(path + "/" + name) }
                    emptied = false
                    continue
                }
                guard validate?(folder, name, info, true) != false else {
                    unknown.append(path + "/" + name)
                    emptied = false
                    continue
                }
                flags = AT_REMOVEDIR
            }
            if name.withCString({ unlinkat(folder, $0, flags) }) != 0, errno != ENOENT {
                if validate != nil { unknown.append(path + "/" + name) }
                emptied = false
            }
        }
        return emptied
    }
}
