import Darwin
import Foundation

/// A scan-time version. RENAME_SWAP updates ctime on *both* inodes.
struct DuplicateVersion: Equatable, Sendable {
    let identity: StagedEntry.Identity
    let size: off_t
    let links: nlink_t
    let mode: mode_t
    let owner: uid_t
    let group: gid_t
    let flags: UInt32
    let created, modified, changed: Stamp

    struct Stamp: Equatable, Sendable {
        let seconds, nanoseconds: Int
        init(_ value: timespec) { seconds = value.tv_sec; nanoseconds = value.tv_nsec }
    }

    init(_ info: stat) {
        identity = .init(info)
        size = info.st_size
        links = info.st_nlink
        mode = info.st_mode
        owner = info.st_uid
        group = info.st_gid
        flags = info.st_flags
        created = Stamp(info.st_birthtimespec)
        modified = Stamp(info.st_mtimespec)
        changed = Stamp(info.st_ctimespec)
    }

    func sameMetadata(as other: Self) -> Bool {
        size == other.size && links == other.links && mode == other.mode && flags == other.flags
            && owner == other.owner && group == other.group && created == other.created && modified == other.modified
    }
}

/// A read-only preview. Only selected files participate, with one keeper per
/// group and device. An APFS private-size estimate excludes shared blocks.
public struct APFSClonePlan: Sendable {
    public struct Pair: Sendable {
        public let keeper, target: DuplicateFile
        public let estimatedBytes: UInt64
    }

    public let pairs: [Pair]
    public var estimatedBytes: UInt64 { pairs.reduce(0) { $0 + $1.estimatedBytes } }

    private let recoveryMessage: String

    public init(groups: [DuplicateGroup], selected: Set<URL>,
                recoveryMessage: String = "Check the item at the recovery path for changes before removing it.") throws {
        self.recoveryMessage = recoveryMessage
        var planned: [Pair] = []
        var seen = Set<StagedEntry.Identity>()
        for group in groups {
            var volumes: [dev_t: [(file: DuplicateFile, storage: Storage)]] = [:]
            for file in group.files where selected.contains(file.url) {
                try Task.checkCancellation()
                guard let held = try? Held(file), seen.insert(held.version.identity).inserted,
                      let storage = try? Storage(held.fd) else { continue }
                volumes[held.version.identity.device, default: []].append((file, storage))
            }
            for device in volumes.keys.sorted() {
                // Prefer an existing clone as keeper, even if the only private
                // copy happened to sort first. Ties keep the scan's path order.
                guard let files = volumes[device],
                      let keeper = files.min(by: { $0.storage.privateBytes < $1.storage.privateBytes }) else { continue }
                for (file, storage) in files {
                    guard keeper.file.sha256 == file.sha256, keeper.file.size == file.size,
                          keeper.storage.cloneID != storage.cloneID, storage.privateBytes > 0 else { continue }
                    planned.append(Pair(keeper: keeper.file, target: file, estimatedBytes: min(storage.privateBytes, file.size)))
                }
            }
        }
        pairs = planned
    }

    /// The kernel packs the length and two 64-bit values on four-byte boundaries.
    struct Storage {
        let privateBytes, cloneID: UInt64

        init(_ fd: Int32) throws {
            var attributes = attrlist()
            attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
            attributes.forkattr = UInt32(ATTR_CMNEXT_PRIVATESIZE | ATTR_CMNEXT_CLONEID)
            var words = [UInt32](repeating: 0, count: 5)
            guard fgetattrlist(fd, &attributes, &words, 20, UInt32(FSOPT_ATTR_CMN_EXTENDED)) == 0,
                  words[0] == 20 else { throw CorePOSIXError(ENOTSUP) }
            privateBytes = UInt64(words[1]) | UInt64(words[2]) << 32
            cloneID = UInt64(words[3]) | UInt64(words[4]) << 32
            guard cloneID != 0, privateBytes <= Int64.max else { throw CorePOSIXError(ENOTSUP) }
        }
    }

    static func requireSameVolume(_ first: dev_t, _ second: dev_t) throws {
        guard first == second else { throw CorePOSIXError(EXDEV) }
    }

    // Permit macOS's standard aliases, but no user-controlled symlink in the path.
    private static func directoryPath(_ directory: String) -> String {
        ["/tmp", "/var"].contains { CleanupFileSystem.isPath(directory, inside: $0) }
            ? "/private" + directory : directory
    }

    private final class Held {
        let file: DuplicateFile
        let version: DuplicateVersion
        let parent, fd: Int32
        let parentPath: String
        let info: stat

        init(_ file: DuplicateFile) throws {
            guard let version = file.version, file.url.isFileURL, version.links == 1, version.size > 0,
                  version.mode & S_IFMT == S_IFREG, version.owner == geteuid(),
                  version.mode & (S_ISUID | S_ISGID) == 0,
                  version.flags & ~UInt32(UF_HIDDEN | UF_NODUMP) == 0 else { throw CorePOSIXError(EPERM) }
            let path = directoryPath(file.url.deletingLastPathComponent().path)
            let parent = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard parent >= 0 else { throw CorePOSIXError(errno) }
            let fd = openat(parent, file.url.lastPathComponent, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else {
                let code = errno
                close(parent)
                throw CorePOSIXError(code)
            }
            self.parent = parent
            self.fd = fd
            self.file = file
            self.version = version
            self.parentPath = path
            var info = stat()
            let status = fstat(fd, &info)
            self.info = info
            guard status == 0, DuplicateVersion(info) == version else { throw CorePOSIXError(ESTALE) }
            var mount = statfs()
            guard fstatfs(fd, &mount) == 0, mount.f_flags & UInt32(MNT_LOCAL | MNT_RDONLY) == UInt32(MNT_LOCAL),
                  withUnsafeBytes(of: &mount.f_fstypename, { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }) == "apfs"
            else { throw CorePOSIXError(ENOTSUP) }
            try validateLocation()
        }

        deinit { close(fd); close(parent) }

        func validateLocation() throws {
            var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
            guard fcntl(parent, F_GETPATH, &buffer) == 0,
                  let actual = CleanupFileSystem.realPath(file.url.deletingLastPathComponent().path),
                  actual == String(cString: buffer), actual == parentPath,
                  let parentID = StagedEntry.identity(of: parent),
                  StagedEntry.identity(at: URL(fileURLWithPath: actual)) == parentID else { throw CorePOSIXError(ESTALE) }
            try ProtectedLocations().validate(file.url)
            let restricted = AppUninstaller.systemPathPrefixes + ["/Library", "/Applications", "/private/etc", "/private/var/db"]
            guard !restricted.contains(where: { CleanupFileSystem.isPath(actual, inside: $0) }) else {
                throw CorePOSIXError(EPERM)
            }
            var folder = URL(fileURLWithPath: actual, isDirectory: true)
            while folder.path != "/" {
                guard ![".trash", ".trashes"].contains(folder.lastPathComponent.lowercased()),
                      !["app", "appex", "bundle", "framework", "plugin", "kext", "xpc", "pkg"].contains(folder.pathExtension.lowercased()),
                      try folder.resourceValues(forKeys: [.isPackageKey]).isPackage == false else { throw CorePOSIXError(EPERM) }
                folder.deleteLastPathComponent()
            }
        }

        func validateName() throws {
            guard try APFSClonePlan.version(file.url.lastPathComponent, in: parent) == version else {
                throw CorePOSIXError(ESTALE)
            }
        }
    }

    private static func version(_ name: String, in directory: Int32) throws -> DuplicateVersion {
        var info = stat()
        guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw CorePOSIXError(errno) }
        return DuplicateVersion(info)
    }

    /// Compare ACLs and *all* extended attributes after copying. In particular,
    /// never carry a keeper's tags, quarantine or resource fork to another file.
    private static func acl(_ fd: Int32) throws -> Data {
        guard let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) else {
            if errno == ENOENT { return Data() }
            throw CorePOSIXError(errno)
        }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        let count = acl_size(acl)
        guard count > 0 else { throw CorePOSIXError(EIO) }
        var bytes = Data(count: count)
        guard bytes.withUnsafeMutableBytes({ acl_copy_ext($0.baseAddress!, acl, count) }) == count else {
            throw CorePOSIXError(EIO)
        }
        return bytes
    }

    private static func attributes(_ fd: Int32) throws -> [Data: Data] {
        let length = flistxattr(fd, nil, 0, 0)
        guard (0...1_048_576).contains(length) else { throw CorePOSIXError(ENOTSUP) }
        if length == 0 { return [:] }
        var names = [CChar](repeating: 0, count: length)
        guard flistxattr(fd, &names, length, 0) == length else { throw CorePOSIXError(EIO) }
        var result: [Data: Data] = [:]
        var budget = 16 * 1024 * 1024
        for name in names.split(separator: 0) {
            let key = Array(name) + [0]
            let count = fgetxattr(fd, key, nil, 0, 0, 0)
            guard count >= 0, count <= budget else { throw CorePOSIXError(ENOTSUP) }
            budget -= count
            var value = Data(count: count)
            guard value.withUnsafeMutableBytes({ fgetxattr(fd, key, $0.baseAddress, count, 0, 0) }) == count else {
                throw CorePOSIXError(EIO)
            }
            result[Data(name.map { UInt8(bitPattern: $0) })] = value
        }
        return result
    }

    private static func preserve(_ original: Held, on clone: Int32) throws -> DuplicateVersion {
        let xattrs = try attributes(original.fd)
        let security = try acl(original.fd)
        guard fcopyfile(original.fd, clone, nil, UInt32(COPYFILE_METADATA)) == 0 else { throw CorePOSIXError(errno) }
        var attrs = attrlist()
        attrs.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attrs.commonattr = UInt32(ATTR_CMN_CRTIME | ATTR_CMN_MODTIME | ATTR_CMN_ACCTIME)
        var times = (original.info.st_birthtimespec, original.info.st_mtimespec, original.info.st_atimespec)
        guard fsetattrlist(clone, &attrs, &times, MemoryLayout.size(ofValue: times), 0) == 0 else { throw CorePOSIXError(errno) }
        var info = stat()
        guard fstat(clone, &info) == 0, original.version.sameMetadata(as: DuplicateVersion(info)),
              try acl(clone) == security, try attributes(clone) == xattrs else { throw CorePOSIXError(ENOTSUP) }
        return DuplicateVersion(info)
    }

    enum Step { case beforeSwap, afterSwap }

    /// A dirty MAP_SHARED page may be visible to read(2) without changing stat
    /// or the APFS clone ID. Always read the held inode from offset zero.
    private static func digest(_ fd: Int32, cancellable: Bool = true,
                               checkpoint: () -> Void = {}) throws -> ChecksumResult {
        guard lseek(fd, 0, SEEK_SET) == 0 else { throw CorePOSIXError(errno) }
        return try Checksums.sha256(descriptor: fd, cancellable: cancellable, checkpoint: checkpoint)
    }

    /// The original must stay on the same volume, even if a writer has only
    /// a shared mapping left. Never copy to another volume or fall back to delete.
    private final class Trash {
        let url: URL
        let fd: Int32
        let identity: StagedEntry.Identity

        init(for target: Held, provider: any TrashCapabilityProviding) throws {
            let url = try provider.trashDirectory(for: target.file.url)
            guard url.isFileURL else { throw CorePOSIXError(ENOTSUP) }
            let fd = open(directoryPath(url.path), O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard fd >= 0 else { throw CorePOSIXError(errno) }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
                  info.st_dev == target.info.st_dev else {
                close(fd)
                throw CorePOSIXError(EPERM)
            }
            self.fd = fd
            self.url = url
            identity = .init(info)
        }

        deinit { close(fd) }
        var isCurrent: Bool { StagedEntry.identity(at: url) == identity }
    }

    /// Each pair commits independently. The private sibling folder becomes
    /// a visible recovery folder in the volume's Trash, with the original name.
    static func replace(_ pair: Pair, trash provider: any TrashCapabilityProviding,
                        checkpoint: () -> Void = {}, finalReadCheckpoint: () -> Void = {},
                        inspect: (Step, URL) throws -> Void = { _, _ in }) throws {
        try Task.checkCancellation()
        let keeper = try Held(pair.keeper), target = try Held(pair.target)
        try requireSameVolume(keeper.info.st_dev, target.info.st_dev)
        let source = try Storage(keeper.fd), destination = try Storage(target.fd)
        guard keeper.version.identity != target.version.identity, source.cloneID != destination.cloneID,
              destination.privateBytes > 0, keeper.file.sha256 == target.file.sha256 else { throw CorePOSIXError(EINVAL) }
        let approved = ChecksumResult(sha256: target.file.sha256, bytesRead: target.file.size)
        for item in [keeper, target] {
            guard try digest(item.fd, checkpoint: checkpoint) == approved else { throw CorePOSIXError(ESTALE) }
            try item.validateLocation()
            try item.validateName()
        }
        let trash = try Trash(for: target, provider: provider)
        let name = target.file.url.lastPathComponent
        let token = UUID().uuidString
        let folder = ".wsc-clone-" + token
        let trashName = "WS Commander " + token
        let workURL = pair.target.url.deletingLastPathComponent().appendingPathComponent(folder, isDirectory: true)
        guard mkdirat(target.parent, folder, 0o700) == 0 else { throw CorePOSIXError(errno) }
        let work = openat(target.parent, folder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard work >= 0 else { throw Retained(url: workURL) }
        defer { close(work) }
        var recoveryFolder: URL {
            var path = [CChar](repeating: 0, count: Int(PATH_MAX))
            return fcntl(work, F_GETPATH, &path) == 0 ? URL(fileURLWithPath: String(cString: path), isDirectory: true) : workURL
        }
        var staged: URL { recoveryFolder.appendingPathComponent(name) }
        let workID = StagedEntry.identity(of: work)
        // Move the entire folder in one exclusive rename. An open writable
        // mapping can still dirty an already verified page at any later time.
        // Keeping the inode (including on rollback of a published clone) lets
        // those writes reach a recoverable file even after all descriptors close.
        func moveToTrash(_ expected: StagedEntry.Identity) throws {
            guard trash.isCurrent, let workID,
                  StagedEntry.identity(named: folder, in: target.parent) == workID,
                  StagedEntry.identity(named: name, in: work) == expected else { throw CorePOSIXError(ESTALE) }
            guard renameatx_np(target.parent, folder, trash.fd, trashName, UInt32(RENAME_EXCL)) == 0 else {
                throw CorePOSIXError(errno)
            }
        }
        func removeFolder() -> Bool {
            workID != nil && StagedEntry.identity(named: folder, in: target.parent) == workID
                && unlinkat(target.parent, folder, AT_REMOVEDIR) == 0
        }

        do {
            var info = stat()
            guard fstat(work, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
                  try acl(work).isEmpty else { throw CorePOSIXError(EPERM) }
            try Task.checkCancellation()
            guard fclonefileat(keeper.fd, work, name, 0) == 0 else { throw CorePOSIXError(errno) }
            let clone = openat(work, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard clone >= 0 else { throw Retained(url: staged) }
            defer { close(clone) }
            guard let created = StagedEntry.identity(of: clone), created != target.version.identity,
                  created != keeper.version.identity, try Storage(clone).cloneID == source.cloneID else {
                throw Retained(url: staged)
            }
            func swap() throws {
                guard renameatx_np(work, name, target.parent, name, UInt32(RENAME_SWAP)) == 0 else {
                    throw CorePOSIXError(errno)
                }
            }
            var swapped = false
            var installed: DuplicateVersion?
            do {
                guard try version(name, in: work).links == 1 else { throw Retained(url: staged) }
                // The keeper may have changed through a mapped page while the
                // target was being hashed. Verify the actual clone, then restore
                // the target's timestamps after that read.
                let cloned = try digest(clone, checkpoint: checkpoint)
                if cloned != approved {
                    guard try digest(keeper.fd, checkpoint: checkpoint) == cloned else { throw Retained(url: staged) }
                    throw CorePOSIXError(ESTALE)
                }
                let prepared = try preserve(target, on: clone)
                try inspect(.beforeSwap, staged)
                checkpoint()
                try keeper.validateLocation()
                try target.validateLocation()
                try Task.checkCancellation()
                try keeper.validateName()
                try target.validateName()
                guard trash.isCurrent, StagedEntry.identity(named: folder, in: target.parent) == workID,
                      try Storage(clone).cloneID == source.cloneID,
                      try Storage(target.fd).privateBytes > 0,
                      try version(name, in: work) == prepared else { throw CorePOSIXError(ESTALE) }
                try swap()
                swapped = true
                let published = try version(name, in: target.parent)
                guard published.identity == created, published.sameMetadata(as: prepared),
                      try Storage(clone).cloneID == source.cloneID else { throw Retained(url: staged) }
                installed = published
                let displaced = try version(name, in: work)
                try inspect(.afterSwap, staged)
                guard displaced.identity == target.version.identity, displaced.sameMetadata(as: target.version) else {
                    throw CorePOSIXError(ESTALE)
                }
                // Do not pause with the original hidden. Detect visible edits
                // for rollback, but never treat a hash as exclusion of writers.
                guard try digest(clone, cancellable: false) == approved else { throw Retained(url: staged) }
                try target.validateLocation()
                try keeper.validateName()
                guard try digest(target.fd, cancellable: false, checkpoint: finalReadCheckpoint) == approved,
                      try version(name, in: target.parent) == published, try version(name, in: work) == displaced
                else { throw CorePOSIXError(ESTALE) }
                try moveToTrash(displaced.identity)
            } catch {
                if swapped {
                    // Even an in-place edit to the published clone must survive.
                    // Keep the original with a recovery path if rollback would lose it.
                    guard let installed, (try? digest(clone, cancellable: false)) == approved,
                          (try? version(name, in: target.parent)) == installed,
                          StagedEntry.identity(named: name, in: work) == target.version.identity,
                          (try? swap()) != nil else { throw Retained(url: staged) }
                    // A second writer may have opened the clone during the swap.
                    // Preserve that inode too, even if Trash has gone away.
                    try? moveToTrash(created)
                    throw Retained(url: staged)
                }
                // Only an unpublished clone can be removed outright.
                guard !(error is Retained), StagedEntry.identity(named: name, in: work) == created,
                      unlinkat(work, name, 0) == 0 else { throw Retained(url: staged) }
                throw error
            }
        } catch {
            if error is Retained { throw error }
            guard removeFolder() else { throw Retained(url: recoveryFolder) }
            throw error
        }
        guard trash.isCurrent, let workID,
              StagedEntry.identity(named: trashName, in: trash.fd) == workID,
              StagedEntry.identity(named: name, in: work) == target.version.identity else {
            throw Retained(url: staged)
        }
    }

    struct Retained: Error { let url: URL }

    func perform(trash: any TrashCapabilityProviding, finalReadCheckpoint: () -> Void = {},
                 progress: (FileOperationProgress) -> Void) -> FileOperationReport {
        var items: [FileOperationItemResult] = []
        for (index, pair) in pairs.enumerated() {
            let path = pair.target.url.path
            func checkpoint() {
                progress(FileOperationProgress(completedItems: index, totalItems: pairs.count, currentPath: path, bytesCopied: 0))
            }
            let outcome: FileOperationOutcome
            do {
                checkpoint()
                guard OperationAuthority.current == nil else { throw CorePOSIXError(EPERM) }
                try Self.replace(pair, trash: trash, checkpoint: checkpoint, finalReadCheckpoint: finalReadCheckpoint)
                outcome = .completed
            } catch is CancellationError {
                outcome = .cancelled
            } catch let error as Retained {
                outcome = .partialOutput(error.url, recoveryMessage)
            } catch {
                outcome = .failed(error.localizedDescription)
            }
            // The queue summary identifies the affected file by its source.
            items.append(.init(source: pair.target.url, destination: pair.target.url, outcome: outcome))
            if outcome == .cancelled { break }
        }
        progress(FileOperationProgress(completedItems: items.count, totalItems: pairs.count, currentPath: nil, bytesCopied: 0))
        return FileOperationReport(items: items, wasCancelled: Task.isCancelled || items.last?.outcome == .cancelled)
    }
}
