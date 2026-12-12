import CryptoKit
import Darwin
import Foundation

/// One app-owned stack, independent of the Operations window's display history.
/// Only the engine can issue a receipt. A successful outcome alone is insufficient:
/// overwrites, merges, and cross-device moves also report success.
public struct OperationUndoJournal {
    public enum Kind: String, Codable, Sendable { case copy, move, rename, batchRename, trash }

    public struct Transaction: Sendable, Equatable {
        fileprivate let record: Record
        fileprivate let history: History
        public static func == (lhs: Self, rhs: Self) -> Bool { lhs.record == rhs.record }
        public var id: UUID { record.id }
        public var kind: Kind { record.items[0].kind }
        public var count: Int { record.items.count }
        public var name: String {
            let item = record.items[0]
            return (kind == .copy ? item.current : item.original).lastPathComponent
        }
        var paths: [URL] { record.items.flatMap { [$0.current, $0.original] } }
    }

    fileprivate struct Record: Codable, Sendable, Equatable {
        let id: UUID
        var items: [UndoReceipt]
    }
    private struct Document: Codable {
        let version: Int
        let records: [Record]
    }
    private let fileURL: URL
    private let capacity: Int
    // Previously issued transaction handles must see verified version changes
    // after a newer undo. Publish only after the atomic journal write succeeds.
    fileprivate final class History: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Record] = []
        var snapshot: [Record] { lock.withLock { values } }
        func publish(_ records: [Record]) { lock.withLock { values = records } }
    }
    private let history = History()
    private var records: [Record] { history.snapshot }
    public var latest: Transaction? { records.last.map { Transaction(record: $0, history: history) } }
    public var latestBatch: Transaction? {
        records.last(where: { $0.items.first?.kind == .batchRename }).map { Transaction(record: $0, history: history) }
    }

    public init(fileURL: URL, capacity: Int = 32) throws {
        self.fileURL = fileURL
        self.capacity = max(1, capacity)
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        let document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: fileURL))
        guard (1...2).contains(document.version), document.records.reduce(0, { $0 + $1.items.count }) <= 1024,
              document.records.allSatisfy({ Self.valid($0.items) }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        // Old copy records could have adopted descendants during staging or after publication.
        // Never replay even one side of such a transaction.
        let trusted = document.records.filter { record in
            !record.items.contains { $0.kind == .copy && $0.stamp.tree != nil && (document.version < 2 || $0.ownedTree != true) }
        }
        history.publish(Array(trusted.suffix(self.capacity)))
    }

    private static func valid(_ items: [UndoReceipt]) -> Bool {
        guard let first = items.first, items.count <= 1024 else { return false }
        return items.allSatisfy {
            ($0.pending?.count ?? 0) <= 64 && $0.kind == first.kind && $0.current.isFileURL && $0.original.isFileURL &&
            $0.current.path != $0.original.path && $0.current.path.hasPrefix("/") && $0.original.path.hasPrefix("/") &&
            ($0.kind == .copy ? $0.before == nil && $0.originalParent == nil :
                $0.before?.matchesAfterRename($0.stamp) == true && $0.originalParent != nil)
        }
    }

    public mutating func record(_ report: FileOperationReport) throws {
        try append(report.items.compactMap(\.undoReceipt))
    }

    public mutating func record(_ report: PaneOperationReport) throws {
        try append(report.items.compactMap(\.undoReceipt))
    }

    public mutating func record(_ report: BatchRenameReport) throws {
        let changed = report.items.filter { $0.source?.path != $0.destination?.path }
        let receipts = changed.compactMap(\.undoReceipt)
        // The staging executor validates one directory. A combined search
        // result must never borrow the first folder's identity or offer a
        // partial inverse. Preserve the previous transaction instead.
        guard receipts.count == changed.count, let first = receipts.first else { return }
        let folder = first.current.deletingLastPathComponent().standardizedFileURL
        guard receipts.allSatisfy({
            $0.parent == first.parent && $0.originalParent == first.parent &&
            $0.current.deletingLastPathComponent().standardizedFileURL == folder &&
            $0.original.deletingLastPathComponent().standardizedFileURL == folder
        }) else { return }
        try append(receipts)
    }

    private mutating func append(_ items: [UndoReceipt]) throws {
        guard Self.valid(items) else { return }
        // Each rename of a hard link changes the shared inode's ctime. Only
        // advance previous links when the next operation saw their exact version.
        var linked = items
        for index in linked.indices {
            guard let before = linked[index].before else { continue }
            for previous in 0..<index where linked[previous].stamp == before {
                linked[previous].stamp = linked[index].stamp
            }
        }
        var updated = Array((records + [Record(id: UUID(), items: linked)]).suffix(capacity))
        while updated.reduce(0, { $0 + $1.items.count }) > 1024 { updated.removeFirst() }
        try save(updated)
    }

    /// Consume only the items that actually completed. If another operation finished
    /// in the meantime, its record is not popped by this completion.
    public mutating func finish(_ transaction: Transaction, report: FileOperationReport) throws {
        guard let index = records.firstIndex(where: { $0.id == transaction.id }) else { return }
        var updated = records
        for result in report.items {
            guard let slot = updated[index].items.firstIndex(where: { $0.current == result.source }) else { continue }
            let item = updated[index].items[slot]
            guard result.outcome == .completed else {
                // A failed staged undo can still have moved an item twice.
                // Accept only a version traced through verified rollback steps.
                if let change = result.rollbackChange, change.before == item.stamp,
                   change.before.matchesAfterRename(change.after) {
                    updated[index].items[slot].stamp = change.after
                }
                continue
            }
            updated[index].items.removeAll { $0.current == item.current }
            // Our own inverse rename advances ctime. Rebase an earlier receipt only
            // when the next operation started with exactly that recorded version.
            if let before = item.before, let restored = result.restoredStamp,
               before.matchesAfterRename(restored) {
                for i in updated[index].items.indices where updated[index].items[i].stamp == item.stamp {
                    updated[index].items[i].stamp = restored
                }
                for previous in updated.indices where previous < index {
                    for i in updated[previous].items.indices {
                        let older = updated[previous].items[i]
                        if older.current == item.original && older.stamp == before {
                            updated[previous].items[i].stamp = restored
                        } else if older.kind == .copy, let change = result.ancestorChanges[older.current], older.stamp == change.before {
                            updated[previous].items[i].stamp = change.after
                            updated[previous].items[i].pending = change.pending
                        }
                    }
                }
            }
        }
        if updated[index].items.isEmpty { updated.remove(at: index) }
        if updated != records { try save(updated) }
    }

    public mutating func forget(_ transaction: Transaction) throws {
        try save(records.filter { $0.id != transaction.id })
    }

    private mutating func save(_ updated: [Record]) throws {
        let data = try JSONEncoder().encode(Document(version: 2, records: updated))
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
        history.publish(updated)
    }
}

struct UndoReceipt: Codable, Equatable, Sendable {
    let kind: OperationUndoJournal.Kind
    let original: URL
    let current: URL
    let parent: Identity
    let originalParent: Identity?
    let before: Stamp?
    var stamp: Stamp
    var ownedTree: Bool?
    var folderChange: Change?
    // While other child names are still outstanding, keep only the proven
    // transitions. They never authorize a removal by themselves.
    var pending: [String: Change]?

    struct AncestorUpdate: Equatable, Sendable {
        let before: Stamp
        let after: Stamp
        let pending: [String: Change]?
    }

    struct Change: Codable, Equatable, Sendable {
        let before: Stamp
        let after: Stamp
    }

    struct Identity: Codable, Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let birth: [Int]
        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            birth = [info.st_birthtimespec.tv_sec, info.st_birthtimespec.tv_nsec]
        }

        static func parent(of url: URL) -> Self? {
            var info = stat()
            let path = url.deletingLastPathComponent().path
            var volume = statfs()
            guard statfs(path, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0,
                  stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
            return Self(info)
        }
    }

    /// A file copied early in a tree can be edited before its siblings finish.
    /// Record the version at the writer, before releasing the file to progress observers.
    final class CopyVersions: @unchecked Sendable {
        private let lock = NSLock()
        private var versions: [StagedEntry.Identity: Stamp] = [:]

        // Only a new local streamed output needs a second read. Bound the total
        // comparison per root, including parallel children, and fail closed.
        private var remainingBytes: off_t = 64 * 1024 * 1024
        func verifyStream(from source: Int32, expected: stat, to output: Int32) {
            var start = stat(), end = stat(), input = stat()
            guard fstat(output, &start) == 0, start.st_size == expected.st_size,
                  fstat(source, &input) == 0, Stamp(input) == Stamp(expected),
                  lock.withLock({
                      guard start.st_size >= 0, start.st_size <= remainingBytes else { return false }
                      remainingBytes -= start.st_size
                      return true
                  }) else { return }
            let chunk = 128 * 1024
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: 2 * chunk, alignment: 16)
            defer { buffer.deallocate() }
            var offset: off_t = 0
            while offset < start.st_size {
                let count = min(chunk, Int(start.st_size - offset))
                guard !Task.isCancelled,
                      pread(source, buffer, count, offset) == count,
                      pread(output, buffer + chunk, count, offset) == count,
                      memcmp(buffer, buffer + chunk, count) == 0 else { return }
                offset += off_t(count)
            }
            guard fstat(source, &input) == 0, Stamp(input) == Stamp(expected),
                  fstat(output, &end) == 0, Stamp(end) == Stamp(start) else { return }
            record(end)
        }

        func record(_ info: stat) {
            lock.withLock {
                if versions.count < 4096 { versions[StagedEntry.Identity(info)] = Stamp(info) }
            }
        }

        func matches(_ info: stat) -> Bool {
            guard info.st_mode & S_IFMT == S_IFREG else { return true }
            return lock.withLock { versions[StagedEntry.Identity(info)] == Stamp(info) }
        }
    }

    /// Independent evidence from the held source before fclonefileat. A staged
    /// listing alone could adopt edits made before its first entry was read.
    final class CloneProof {
        private let manifest: StagedEntry.Manifest?
        private let interval: ClosedRange<UInt64>?
        private var hash = SHA256()
        private static let attributeLimit = 8 * 1024 * 1024
        private var remaining = attributeLimit
        private var cleanupRemaining = attributeLimit
        // Only the staged side holds these transient versions, bounded by the
        // same entry limit as the snapshot. They are never persisted.
        private var versions: [StagedEntry.Identity: Stamp] = [:]
        private var directoryAttributes: [StagedEntry.Identity: Data] = [:]
        private var hadChildren: Set<StagedEntry.Identity> = []

        init(manifest: StagedEntry.Manifest? = nil, interval: ClosedRange<UInt64>? = nil) {
            self.manifest = manifest
            self.interval = interval
        }

        func finish() -> Data { Data(hash.finalize()) }

        func recordChildren(of folder: stat) {
            if manifest != nil { hadChildren.insert(StagedEntry.Identity(folder)) }
        }

        private static func add(_ bytes: Data, to hash: inout SHA256) {
            withUnsafeBytes(of: bytes.count) { hash.update(bufferPointer: $0) }
            hash.update(data: bytes)
        }

        func include(_ entry: stat, name: String, depth: Int, in parent: Int32) -> Bool {
            let type = entry.st_mode & S_IFMT
            // Once cloned, finish the bounded ownership check even on cancellation.
            guard manifest != nil || !Task.isCancelled,
                  type == S_IFREG || type == S_IFDIR || type == S_IFLNK else { return false }
            if let interval {
                let time = entry.st_ctimespec
                guard time.tv_sec >= 0, time.tv_sec <= Int(UInt32.max),
                      interval.contains(UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)) else { return false }
            }
            let flags = type == S_IFLNK ? O_SYMLINK : O_NOFOLLOW
            let fd = openat(parent, name, O_RDONLY | O_NONBLOCK | O_CLOEXEC | flags)
            guard fd >= 0 else { return false }
            defer { close(fd) }
            var actual = stat()
            guard fstat(fd, &actual) == 0, Stamp(actual) == Stamp(entry),
                  (try? LocalFileOperations.hasNoExtendedACL(fd, path: name)) == true else { return false }
            let header = [Int64(depth), Int64(entry.st_mode), Int64(entry.st_flags), Int64(entry.st_uid),
                          Int64(entry.st_gid), Int64(entry.st_birthtimespec.tv_sec), Int64(entry.st_birthtimespec.tv_nsec),
                          type == S_IFDIR ? 0 : entry.st_size, type == S_IFDIR ? 0 : Int64(entry.st_mtimespec.tv_sec),
                          type == S_IFDIR ? 0 : Int64(entry.st_mtimespec.tv_nsec)]
            header.withUnsafeBytes { hash.update(bufferPointer: $0) }
            Self.add(depth == 0 ? Data() : Data(name.utf8), to: &hash)
            if type == S_IFREG, entry.st_size > 0 {
                // APFS reports the same data-stream ID for pure clones. No
                // second read of large files, and no content-only fallback.
                var list = attrlist()
                list.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
                list.forkattr = attrgroup_t(ATTR_CMNEXT_CLONEID)
                var result = [UInt32](repeating: 0, count: 3)
                guard fgetattrlist(fd, &list, &result, 12, UInt32(FSOPT_ATTR_CMN_EXTENDED)) == 0,
                      result[0] == 12, result[1] != 0 || result[2] != 0 else { return false }
                result.withUnsafeBytes { hash.update(bufferPointer: $0) }
            } else if type == S_IFLNK {
                guard entry.st_size > 0, entry.st_size <= MAXPATHLEN else { return false }
                var link = [CChar](repeating: 0, count: Int(MAXPATHLEN))
                guard readlinkat(parent, name, &link, link.count) == entry.st_size else { return false }
                link.withUnsafeBytes { hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0.prefix(Int(entry.st_size)))) }
            }
            guard let attributes = Self.attributes(fd, entry, remaining: &remaining),
                  fstat(fd, &actual) == 0, Stamp(actual) == Stamp(entry) else { return false }
            hash.update(data: attributes)
            if let manifest {
                let id = StagedEntry.Identity(entry)
                manifest.record(id)
                versions[id] = Stamp(entry)
                if type == S_IFDIR { directoryAttributes[id] = attributes }
            }
            return true
        }

        @TaskLocal static var beforeRemoval: (@Sendable (Int32, String) -> Void)?

        /// A prior whole-tree validation can already be stale while earlier
        /// siblings are being removed. Never advance a leaf's recorded ctime.
        func canRemove(_ parent: Int32, _ name: String, _ entry: stat, _ emptied: Bool) -> Bool {
            let id = StagedEntry.Identity(entry)
            guard let expected = versions[id], Stamp(entry) == expected else { return false }
            if !emptied && entry.st_mode & S_IFMT == S_IFDIR { return true }
            Self.beforeRemoval?(parent, name)
            var current = stat()
            if !emptied || !hadChildren.contains(id) {
                return fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0 && Stamp(current) == expected
            }
            // Removing children changes the directory's size, mtime and ctime.
            // Its identity, permissions, flags, ACL and attributes must survive.
            let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { return false }
            defer { close(fd) }
            var folder = stat()
            guard fstat(fd, &folder) == 0, Identity(folder) == expected.identity, folder.st_mode == expected.mode,
                  (try? LocalFileOperations.hasNoExtendedACL(fd, path: name)) == true,
                  let attributes = Self.attributes(fd, folder, remaining: &cleanupRemaining),
                  attributes == directoryAttributes[id] else { return false }
            return fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0 && Stamp(current) == Stamp(folder)
        }

        // Include every name and value, including com.apple.ResourceFork.
        // An unreadable, changing or oversized attribute invalidates the proof.
        private static func attributes(_ fd: Int32, _ entry: stat, remaining: inout Int) -> Data? {
            var hash = SHA256()
            [entry.st_uid, entry.st_gid, entry.st_flags].withUnsafeBytes { hash.update(bufferPointer: $0) }
            let count = flistxattr(fd, nil, 0, 0)
            guard count >= 0, count <= remaining, count <= 65536 else { return nil }
            remaining -= count
            var names = [UInt8](repeating: 0, count: count)
            guard flistxattr(fd, &names, count, 0) == count, count == 0 || names.last == 0 else { return nil }
            withUnsafeBytes(of: count) { hash.update(bufferPointer: $0) }
            for bytes in names.split(separator: 0).sorted(by: { $0.lexicographicallyPrecedes($1) }) {
                guard let name = String(bytes: bytes, encoding: .utf8) else { return nil }
                let size = fgetxattr(fd, name, nil, 0, 0, 0)
                guard size >= 0, size <= remaining else { return nil }
                remaining -= size
                var value = Data(count: size)
                guard value.withUnsafeMutableBytes({ fgetxattr(fd, name, $0.baseAddress, size, 0, 0) }) == size else { return nil }
                add(Data(bytes), to: &hash)
                add(value, to: &hash)
            }
            return Data(hash.finalize())
        }
    }

    struct Stamp: Codable, Equatable, Sendable {
        let identity: Identity
        let mode: mode_t
        let size: off_t
        let modified: [Int]
        let changed: [Int]
        private(set) var tree: Data?

        var shallow: Self {
            var value = self
            value.tree = nil
            return value
        }

        static func folder(_ url: URL) -> Self? {
            var info = stat()
            guard stat(url.deletingLastPathComponent().path, &info) == 0 else { return nil }
            return Self(info)
        }

        init(_ info: stat, tree: Data? = nil) {
            identity = Identity(info)
            mode = info.st_mode
            size = info.st_size
            modified = [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec]
            changed = [info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec]
            self.tree = tree
        }

        func matchesAfterRename(_ other: Self) -> Bool {
            identity == other.identity && mode == other.mode && size == other.size &&
            modified == other.modified && tree == other.tree
        }

        static func read(_ url: URL, in directory: Int32 = AT_FDCWD, component: String? = nil,
                         created: StagedEntry.Manifest? = nil, versions: CopyVersions? = nil,
                         proving proof: AncestorProof? = nil, collecting clone: CloneProof? = nil) -> Self? {
            var info = stat()
            let name = component ?? (directory == AT_FDCWD ? url.path : url.lastPathComponent)
            guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  clone?.include(info, name: name, depth: 0, in: directory) != false,
                  versions?.matches(info) != false else { return nil }
            if info.st_mode & S_IFMT != S_IFDIR { return proof == nil ? Self(info) : nil }
            // The persistent stamp hashes metadata. A directory mtime alone does not
            // detect a write to an existing descendant. Fail closed on large trees.
            var hash = SHA256()
            var prior = SHA256()
            var substitutions = 0
            var remaining = 4096
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            func visit(_ parent: Int32, _ name: String, _ expected: stat, depth: Int, path: String) -> Bool {
                // Rollback also validates staged directories after cancellation.
                guard depth < 64 else { return false }
                let folder = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard folder >= 0 else { return false }
                defer { close(folder) }
                guard StagedEntry.identity(of: folder) == StagedEntry.Identity(expected),
                      let names = StagedEntry.names(in: folder, limit: remaining) else { return false }
                if !names.isEmpty { clone?.recordChildren(of: expected) }
                remaining -= names.count
                for child in names.sorted() {
                    var entry = stat()
                    guard fstatat(folder, child, &entry, AT_SYMLINK_NOFOLLOW) == 0, entry.st_dev == info.st_dev,
                          created?.contains(StagedEntry.Identity(entry)) != false, versions?.matches(entry) != false,
                          clone?.include(entry, name: child, depth: depth + 1, in: folder) != false,
                          let bytes = try? encoder.encode(Self(entry)) else { return false }
                    hash.update(data: Data(child.utf8))
                    hash.update(data: bytes)
                    let childPath = proof == nil ? "" : path + "/" + child
                    if let proof {
                        var old = bytes
                        if let change = proof.changes[childPath] {
                            guard Self(entry) == change.after.shallow,
                                  let original = try? encoder.encode(change.before.shallow) else { return false }
                            old = original
                            substitutions += 1
                        }
                        prior.update(data: Data(child.utf8))
                        prior.update(data: old)
                    }
                    if entry.st_mode & S_IFMT == S_IFDIR,
                       !visit(folder, child, entry, depth: depth + 1, path: childPath) { return false }
                }
                var final = stat()
                return fstat(folder, &final) == 0 && Self(final) == Self(expected)
            }
            guard visit(directory, name, info, depth: 0, path: url.path) else { return nil }
            if let proof {
                // Reconstruct every byte of the original metadata snapshot.
                // Unrelated entries must match without any substitutions.
                var root = Self(info)
                if let change = proof.changes[url.path] {
                    guard root == change.after else { return nil }
                    root = change.before
                    substitutions += 1
                }
                guard substitutions == proof.changes.count, root == proof.ancestor.shallow,
                      Data(prior.finalize()) == proof.ancestor.tree else { return nil }
            }
            return Self(info, tree: Data(hash.finalize()))
        }
    }

    struct AncestorProof {
        let ancestor: Stamp
        let changes: [String: Change]
    }

    /// Compose inverse renames in reverse order. A sibling may still have its
    /// new name, so publish a new stamp only once the entire old tree matches.
    func reconcile(_ item: UndoReceipt, restored: Stamp, inverse: Change) -> AncestorUpdate? {
        guard kind == .copy, stamp.tree != nil, let forward = item.folderChange,
              let original = item.before else { return nil }
        func path(_ url: URL) -> String { "/" + url.path.split(separator: "/").joined(separator: "/") }
        let leaf = path(item.original)
        guard leaf.hasPrefix(current.path + "/") else { return nil }
        let folder = (leaf as NSString).deletingLastPathComponent
        var changes = pending ?? [:]
        if let prior = changes[folder] {
            guard prior.before == forward.after, prior.after == inverse.before else { return nil }
        } else if forward.after != inverse.before {
            return nil
        }
        // In a→b→c, the verified c→b transition has already advanced b's
        // receipt. The next inverse replaces that intermediate name with a.
        if let prior = changes.removeValue(forKey: path(item.current)), prior.after != item.stamp { return nil }
        guard changes[leaf] == nil else { return nil }
        changes[leaf] = Change(before: original, after: restored)
        changes[folder] = Change(before: forward.before, after: inverse.after)
        guard changes.count <= 64 else { return nil }
        let proof = AncestorProof(ancestor: stamp, changes: changes)
        if let new = Stamp.read(current, proving: proof) {
            return AncestorUpdate(before: stamp, after: new, pending: nil)
        }
        return AncestorUpdate(before: stamp, after: stamp, pending: changes)
    }

    /// Capture the source before it goes away. Do not follow a link at the leaf.
    struct Source {
        let stamp: Stamp
        let parent: Identity
        let folder: Stamp
        init?(_ url: URL) {
            guard let parent = Identity.parent(of: url), let stamp = Stamp.read(url),
                  let folder = Stamp.folder(url), folder.identity == parent else { return nil }
            self.stamp = stamp
            self.parent = parent
            self.folder = folder
        }
    }

    static func capture(_ kind: OperationUndoJournal.Kind, from original: URL, to current: URL,
                        expected: StagedEntry.Identity?, source: Source? = nil, created: StagedEntry.Manifest? = nil,
                        versions: CopyVersions? = nil, publishedClone: Stamp? = nil) -> Self? {
        guard let expected, original.path != current.path, let parent = Identity.parent(of: current),
              let stamp = Stamp.read(current, created: created, versions: versions),
              publishedClone == nil || publishedClone == stamp,
              stamp.identity.device == expected.device, stamp.identity.inode == expected.inode,
              kind == .copy || source?.stamp.matchesAfterRename(stamp) == true else { return nil }
        var receipt = Self(kind: kind, original: original, current: current, parent: parent,
                           originalParent: source?.parent, before: source?.stamp, stamp: stamp)
        if kind == .copy, stamp.tree != nil {
            guard created != nil, versions != nil || publishedClone != nil else { return nil }
            receipt.ownedTree = true
        }
        if let source, source.parent == parent, let folder = Stamp.folder(current), folder.identity == parent {
            receipt.folderChange = Change(before: source.folder, after: folder)
        }
        return receipt
    }

    func unchanged() -> Bool {
        guard Stamp.read(current) == stamp, Identity.parent(of: current) == parent,
              kind == .copy || (originalParent != nil && Identity.parent(of: original) == originalParent) else { return false }
        var info = stat()
        return lstat(current.path, &info) == 0 && Stamp(info) == stamp.shallow
    }

    // Test seam at the boundary between the potentially long tree walk and
    // the final checks. Both parent descriptors are already held here.
    @TaskLocal static var afterValidation: (@Sendable (URL, URL) -> Void)?

    @TaskLocal static var afterRelocation: (@Sendable (URL, URL) -> Void)?

    struct Unrestored: Error {
        let location: URL
    }

    struct RenameResult {
        let destination: URL
        let restored: Stamp
        let folder: Change?
    }

    static func rename(_ source: URL, parent: Identity, expected: Stamp, to target: URL,
                       targetParent: Identity, trash: Bool = false) throws -> RenameResult {
        // Search access is sufficient for renameatx_np and works when the
        // user may move items into Trash but cannot list its contents.
        let from = open(source.deletingLastPathComponent().path, O_SEARCH | O_CLOEXEC)
        guard from >= 0 else { throw CocoaError(.fileReadUnknown) }
        defer { close(from) }
        let to = open(target.deletingLastPathComponent().path, O_SEARCH | O_CLOEXEC | (trash ? O_NOFOLLOW : 0))
        guard to >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(to) }
        var fromInfo = stat(), toInfo = stat(), entry = stat()
        guard fstat(from, &fromInfo) == 0, Identity(fromInfo) == parent,
              fstat(to, &toInfo) == 0, Identity(toInfo) == targetParent,
              !trash || toInfo.st_uid == geteuid(),
              Stamp.read(source, in: from) == expected else { throw CocoaError(.fileReadUnknown) }

        afterValidation?(source, target)
        var destination = target
        if trash && fstatat(to, target.lastPathComponent, &entry, AT_SYMLINK_NOFOLLOW) == 0 {
            destination = target.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        }
        try ProtectedLocations().validate(source)
        guard Identity.parent(of: source) == parent, Identity.parent(of: destination) == targetParent,
              fstat(from, &fromInfo) == 0, fstatat(from, source.lastPathComponent, &entry, AT_SYMLINK_NOFOLLOW) == 0,
              Stamp(entry) == expected.shallow else { throw CocoaError(.fileReadUnknown) }
        guard renameatx_np(from, source.lastPathComponent, to, destination.lastPathComponent, UInt32(RENAME_EXCL)) == 0 else {
            throw CorePOSIXError(code: errno, path: destination.path)
        }
        let folder = parent == targetParent && fstat(to, &toInfo) == 0
            ? Change(before: Stamp(fromInfo), after: Stamp(toInfo)) : nil
        afterRelocation?(source, destination)
        // The first leaf may have changed while we scanned its siblings.
        // Verify the entire relocated tree, including its new name, before
        // consuming the undo. Never roll a replacement or overwrite a collision.
        guard let restored = Stamp.read(destination, in: to), expected.matchesAfterRename(restored),
              fstatat(to, destination.lastPathComponent, &entry, AT_SYMLINK_NOFOLLOW) == 0,
              Stamp(entry) == restored.shallow, Identity.parent(of: destination) == targetParent else {
            guard fstatat(to, destination.lastPathComponent, &entry, AT_SYMLINK_NOFOLLOW) == 0,
                  Identity(entry) == expected.identity,
                  renameatx_np(to, destination.lastPathComponent, from, source.lastPathComponent, UInt32(RENAME_EXCL)) == 0 else {
                throw Unrestored(location: destination)
            }
            throw CocoaError(.fileReadUnknown)
        }
        return RenameResult(destination: destination, restored: restored, folder: folder)
    }

    func reverse() throws -> RenameResult {
        if kind == .copy {
            // Use the system-selected Trash on this volume. The path-only
            // trashItem API cannot keep the verified parent pinned.
            let folder = try SystemTrashCapabilityProvider().trashDirectory(for: current)
            let target = folder.appendingPathComponent(current.lastPathComponent)
            guard let trash = Identity.parent(of: target), trash.device == parent.device else {
                throw CocoaError(.fileWriteUnknown)
            }
            return try Self.rename(current, parent: parent, expected: stamp, to: target, targetParent: trash, trash: true)
        }
        guard let originalParent else { throw CocoaError(.fileReadUnknown) }
        return try Self.rename(current, parent: parent, expected: stamp, to: original, targetParent: originalParent)
    }

}

extension OperationUndoJournal.Transaction {
    func execute(progress: @escaping @Sendable (FileOperationProgress) -> Void) -> FileOperationReport {
        let snapshot = history.snapshot
        guard let position = snapshot.firstIndex(where: { $0.id == id }), snapshot[position].items.count == count else {
            return FileOperationReport(items: [.init(source: record.items[0].current, destination: nil,
                                                     outcome: .failed(CocoaError(.fileReadUnknown).localizedDescription))],
                                       wasCancelled: false)
        }
        var items = snapshot[position].items
        let protection = ProtectedLocations()
        let staged = kind == .batchRename || (kind != .copy && count == 1 &&
            items[0].original.deletingLastPathComponent() == items[0].current.deletingLastPathComponent() &&
            items[0].original.lastPathComponent.caseInsensitiveCompare(items[0].current.lastPathComponent) == .orderedSame)
        var results: [FileOperationItemResult] = []

        func failure(_ item: UndoReceipt, _ error: Error) -> FileOperationReport {
            if let partial = error as? UndoReceipt.Unrestored {
                results.append(.init(source: item.current, destination: partial.location,
                                     outcome: .partialOutput(partial.location, CocoaError(.fileWriteUnknown).localizedDescription)))
            } else {
                results.append(.init(source: item.current, destination: kind == .copy ? nil : item.original,
                                     outcome: .failed(error.localizedDescription)))
            }
            return FileOperationReport(items: results, wasCancelled: false)
        }
        // Check the whole selection before changing its first item, then check each
        // source again after any pause. RENAME_EXCL closes the target-name race.
        for item in items {
            if Task.isCancelled { return FileOperationReport(items: [], wasCancelled: true) }
            guard item.unchanged(), protection.refusal(for: item.current.path) == nil else {
                return failure(item, CocoaError(.fileReadUnknown))
            }
            if kind != .copy && !staged {
                var info = stat()
                guard lstat(item.original.path, &info) != 0, errno == ENOENT else {
                    return failure(item, CocoaError(.fileWriteFileExists))
                }
            }
        }

        func completed(_ item: UndoReceipt, _ inverse: UndoReceipt.RenameResult) -> FileOperationItemResult {
            var result = FileOperationItemResult(source: item.current, destination: inverse.destination, outcome: .completed)
            guard item.before != nil else { return result }
            result.restoredStamp = inverse.restored
            if let folder = inverse.folder {
                for record in snapshot[..<position] {
                    for older in record.items {
                        if let update = older.reconcile(item, restored: inverse.restored, inverse: folder) {
                            result.ancestorChanges[older.current] = update
                        }
                    }
                }
            }
            return result
        }

        if staged {
            let plan = BatchRenamePlan(pairs: items.map { BatchRenamePair(source: $0.current, destination: $0.original) })
            let checked = CheckedRenameFileSystem(items)
            let report = BatchRenameExecutor(fileSystem: checked).execute(plan)
            var renamed = report.items
            for index in renamed.indices {
                let item = items[index]
                if let partial = checked.unrestored(for: item) {
                    renamed[index] = .init(source: item.current, destination: partial,
                                           outcome: .partialOutput(partial, CocoaError(.fileWriteUnknown).localizedDescription))
                } else if renamed[index].outcome == .completed {
                    guard let version = checked.verifiedVersion(at: item.original, matching: item.stamp) else {
                        renamed[index] = .init(source: item.current, destination: item.original,
                                               outcome: .partialOutput(item.original, CocoaError(.fileReadUnknown).localizedDescription))
                        continue
                    }
                    renamed[index] = completed(item, .init(destination: item.original, restored: version,
                                                           folder: count == 1 ? checked.folderChange : nil))
                } else if let version = checked.verifiedVersion(at: item.current, matching: item.stamp), version != item.stamp {
                    renamed[index].rollbackChange = .init(before: item.stamp, after: version)
                }
            }
            return FileOperationReport(items: renamed, wasCancelled: report.wasCancelled)
        }

        for index in items.indices {
            let item = items[index]
            progress(.init(completedItems: results.count, totalItems: count, currentPath: item.current.path, bytesCopied: 0))
            if Task.isCancelled { return FileOperationReport(items: results, wasCancelled: true) }
            do {
                let inverse = try item.reverse()
                for next in items.indices where next > index && items[next].stamp == item.stamp {
                    items[next].stamp = inverse.restored
                }
                results.append(completed(item, inverse))
            } catch { return failure(item, error) }
        }
        progress(.init(completedItems: count, totalItems: count, currentPath: nil, bytesCopied: 0))
        return FileOperationReport(items: results, wasCancelled: false)
    }
}

/// Keep the batch executor's staging, cycle support and rollback, but require a
/// known version at every step, including moving a staged file back on failure.
private final class CheckedRenameFileSystem: BatchRenameFileSystem, @unchecked Sendable {
    private let base = LocalBatchRenameFileSystem()
    private let lock = NSLock()
    private var expected: [String: UndoReceipt.Stamp] = [:]
    private let parent: UndoReceipt.Identity
    private var partial: [(UndoReceipt.Identity, URL)] = []
    private var firstFolder: UndoReceipt.Stamp?
    private var lastFolder: UndoReceipt.Stamp?
    private var continuous = true

    var folderChange: UndoReceipt.Change? {
        lock.withLock {
            guard continuous, let firstFolder, let lastFolder else { return nil }
            return .init(before: firstFolder, after: lastFolder)
        }
    }

    func unrestored(for item: UndoReceipt) -> URL? {
        lock.withLock { partial.first { $0.0 == item.stamp.identity }?.1 }
    }

    func verifiedVersion(at url: URL, matching original: UndoReceipt.Stamp) -> UndoReceipt.Stamp? {
        lock.withLock {
            guard let stamp = expected[url.path], original.matchesAfterRename(stamp),
                  UndoReceipt.Identity.parent(of: url) == parent, UndoReceipt.Stamp.read(url) == stamp else { return nil }
            return stamp
        }
    }

    init(_ items: [UndoReceipt]) {
        parent = items[0].parent
        for item in items { expected[item.current.path] = item.stamp }
    }

    func listEntries(in directory: URL) throws -> [URL] { try base.listEntries(in: directory) }
    func isCaseSensitive(at directory: URL) -> Bool { base.isCaseSensitive(at: directory) }
    func identity(of url: URL) throws -> BatchRenameIdentity { try base.identity(of: url) }

    func renameExclusively(_ source: URL, to destination: URL) throws {
        try lock.withLock {
            guard let stamp = expected[source.path] else { throw CocoaError(.fileReadUnknown) }
            let moved: UndoReceipt.RenameResult
            do {
                moved = try UndoReceipt.rename(source, parent: parent, expected: stamp, to: destination, targetParent: parent)
            } catch let error as UndoReceipt.Unrestored {
                partial.append((stamp.identity, error.location))
                throw error
            }
            if let folder = moved.folder {
                if let lastFolder, lastFolder != folder.before { continuous = false }
                firstFolder = firstFolder ?? folder.before
                lastFolder = folder.after
            } else { continuous = false }
            expected[source.path] = nil
            for (path, value) in expected where value == stamp { expected[path] = moved.restored }
            expected[destination.path] = moved.restored
        }
    }
}
