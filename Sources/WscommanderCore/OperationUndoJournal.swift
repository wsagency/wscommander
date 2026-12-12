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
        guard document.version == 1, document.records.reduce(0, { $0 + $1.items.count }) <= 1024,
              document.records.allSatisfy({ Self.valid($0.items) }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        history.publish(Array(document.records.suffix(self.capacity)))
    }

    private static func valid(_ items: [UndoReceipt]) -> Bool {
        guard let first = items.first, items.count <= 1024 else { return false }
        return items.allSatisfy {
            $0.kind == first.kind && $0.current.isFileURL && $0.original.isFileURL &&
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
        // Never undo just one side of a swap.
        if receipts.count == changed.count { try append(receipts) }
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
        for result in report.items where result.outcome == .completed {
            guard let item = updated[index].items.first(where: { $0.current == result.source }) else { continue }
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
        let data = try JSONEncoder().encode(Document(version: 1, records: updated))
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
    var folderChange: Change?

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

        static func read(_ url: URL, in directory: Int32 = AT_FDCWD,
                         created: StagedEntry.Manifest? = nil, versions: CopyVersions? = nil,
                         proving proof: AncestorProof? = nil) -> Self? {
            var info = stat()
            let name = directory == AT_FDCWD ? url.path : url.lastPathComponent
            guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  versions?.matches(info) != false else { return nil }
            if info.st_mode & S_IFMT != S_IFDIR { return proof == nil ? Self(info) : nil }
            // Hash metadata, never file contents. A directory mtime alone does not
            // detect a write to an existing descendant. Fail closed on large trees.
            var hash = SHA256()
            var prior = SHA256()
            var foundLeaf = false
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
                remaining -= names.count
                for child in names.sorted() {
                    var entry = stat()
                    guard fstatat(folder, child, &entry, AT_SYMLINK_NOFOLLOW) == 0, entry.st_dev == info.st_dev,
                          created?.contains(StagedEntry.Identity(entry)) != false, versions?.matches(entry) != false,
                          let bytes = try? encoder.encode(Self(entry)) else { return false }
                    hash.update(data: Data(child.utf8))
                    hash.update(data: bytes)
                    let childPath = proof == nil ? "" : path + "/" + child
                    if let proof {
                        var old = bytes
                        if childPath == proof.leafPath || childPath == proof.folderPath {
                            let change = childPath == proof.leafPath ? proof.leaf : proof.folder
                            guard Self(entry) == change.after.shallow,
                                  let original = try? encoder.encode(change.before.shallow) else { return false }
                            old = original
                            if childPath == proof.leafPath { foundLeaf = true }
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
                // Reconstruct the prior snapshot, substituting only the two
                // versions changed by the forward and inverse renames. Every
                // sibling and all other directory metadata must still match.
                let direct = url.path == proof.folderPath
                guard foundLeaf, !direct || Self(info) == proof.folder.after,
                      (direct ? proof.folder.before : Self(info)) == proof.ancestor.shallow,
                      Data(prior.finalize()) == proof.ancestor.tree else { return nil }
            }
            return Self(info, tree: Data(hash.finalize()))
        }
    }

    struct AncestorProof {
        let ancestor: Stamp
        let leafPath: String
        let folderPath: String
        let leaf: Change
        let folder: Change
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
                        versions: CopyVersions? = nil) -> Self? {
        guard let expected, original.path != current.path, let parent = Identity.parent(of: current),
              let stamp = Stamp.read(current, created: created, versions: versions),
              stamp.identity.device == expected.device, stamp.identity.inode == expected.inode,
              kind == .copy || source?.stamp.matchesAfterRename(stamp) == true else { return nil }
        var receipt = Self(kind: kind, original: original, current: current, parent: parent,
                           originalParent: source?.parent, before: source?.stamp, stamp: stamp)
        if let source, source.parent == parent, let folder = Stamp.folder(current), folder.identity == parent {
            receipt.folderChange = Change(before: source.folder, after: folder)
        }
        return receipt
    }

    func unchanged() -> Bool {
        guard Stamp.read(current) == stamp, Identity.parent(of: current) == parent,
              kind == .copy || (originalParent != nil && Identity.parent(of: original) == originalParent) else { return false }
        var info = stat()
        return lstat(current.path, &info) == 0 && Stamp(info, tree: stamp.tree) == stamp
    }

    // Test seam at the boundary between the potentially long tree walk and
    // the final checks. Both parent descriptors are already held here.
    @TaskLocal static var afterValidation: (@Sendable (URL, URL) -> Void)?

    struct RenameResult {
        let destination: URL
        let restored: Stamp?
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
              Stamp(entry, tree: expected.tree) == expected else { throw CocoaError(.fileReadUnknown) }
        guard renameatx_np(from, source.lastPathComponent, to, destination.lastPathComponent, UInt32(RENAME_EXCL)) == 0 else {
            throw CorePOSIXError(code: errno, path: destination.path)
        }
        let folder = parent == targetParent && fstat(to, &toInfo) == 0
            ? Change(before: Stamp(fromInfo), after: Stamp(toInfo)) : nil
        let restored = Stamp.read(destination, in: to).flatMap { expected.matchesAfterRename($0) ? $0 : nil }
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
            results.append(.init(source: item.current, destination: kind == .copy ? nil : item.original,
                                 outcome: .failed(error.localizedDescription)))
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

        if staged {
            let plan = BatchRenamePlan(pairs: items.map { BatchRenamePair(source: $0.current, destination: $0.original) })
            let executor = BatchRenameExecutor(fileSystem: CheckedRenameFileSystem(items))
            let report = executor.execute(plan)
            var renamed = report.items
            for index in renamed.indices where renamed[index].outcome == .completed {
                renamed[index].restoredStamp = UndoReceipt.Stamp.read(items[index].original)
            }
            return FileOperationReport(items: renamed, wasCancelled: report.wasCancelled)
        }

        for index in items.indices {
            let item = items[index]
            progress(.init(completedItems: results.count, totalItems: count, currentPath: item.current.path, bytesCopied: 0))
            if Task.isCancelled { return FileOperationReport(items: results, wasCancelled: true) }
            do {
                let inverse = try item.reverse()
                var result = FileOperationItemResult(source: item.current, destination: inverse.destination, outcome: .completed)
                if let restored = inverse.restored, let before = item.before {
                    result.restoredStamp = restored
                    for next in items.indices where next > index && items[next].stamp == item.stamp {
                        items[next].stamp = restored
                    }
                    if let forward = item.folderChange, let back = inverse.folder, forward.after == back.before {
                        // URL construction can leave repeated separators. Compare
                        // components without resolving links or traversing "..".
                        let leafPath = "/" + item.original.path.split(separator: "/").joined(separator: "/")
                        for older in snapshot[..<position].flatMap(\.items) where older.kind == .copy && older.stamp.tree != nil &&
                            leafPath.hasPrefix(older.current.path + "/") {
                            let proof = UndoReceipt.AncestorProof(
                                ancestor: older.stamp, leafPath: leafPath,
                                folderPath: (leafPath as NSString).deletingLastPathComponent,
                                leaf: .init(before: before, after: restored),
                                folder: .init(before: forward.before, after: back.after))
                            if let new = UndoReceipt.Stamp.read(older.current, proving: proof) {
                                result.ancestorChanges[older.current] = .init(before: older.stamp, after: new)
                            }
                        }
                    }
                }
                results.append(result)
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
            let moved = try UndoReceipt.rename(source, parent: parent, expected: stamp, to: destination, targetParent: parent)
            expected[source.path] = nil
            if let next = moved.restored {
                for (path, value) in expected where value == stamp { expected[path] = next }
                expected[destination.path] = next
            }
        }
    }
}
