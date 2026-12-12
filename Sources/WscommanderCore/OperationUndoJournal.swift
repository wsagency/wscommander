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
    private var records: [Record] = []
    public var latest: Transaction? { records.last.map(Transaction.init) }
    public var latestBatch: Transaction? { records.last(where: { $0.items.first?.kind == .batchRename }).map(Transaction.init) }

    public init(fileURL: URL, capacity: Int = 32) throws {
        self.fileURL = fileURL
        self.capacity = max(1, capacity)
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        let document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: fileURL))
        guard document.version == 1, document.records.reduce(0, { $0 + $1.items.count }) <= 1024,
              document.records.allSatisfy({ Self.valid($0.items) }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        records = Array(document.records.suffix(self.capacity))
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
        var updated = Array((records + [Record(id: UUID(), items: items)]).suffix(capacity))
        while updated.reduce(0, { $0 + $1.items.count }) > 1024 { updated.removeFirst() }
        try save(updated)
    }

    /// Consume only the items that actually completed. If another operation finished
    /// in the meantime, its record is not popped by this completion.
    public mutating func finish(_ transaction: Transaction, report: FileOperationReport) throws {
        guard let index = records.firstIndex(where: { $0.id == transaction.id }) else { return }
        var updated = records
        for result in report.items where result.outcome == .completed {
            guard let item = transaction.record.items.first(where: { $0.current == result.source }) else { continue }
            updated[index].items.removeAll { $0.current == item.current }
            // Our own inverse rename advances ctime. Rebase an earlier receipt only
            // when the next operation started with exactly that recorded version.
            if let before = item.before, let restored = result.restoredStamp,
               before.matchesAfterRename(restored) {
                for previous in updated.indices where previous < index {
                    for i in updated[previous].items.indices {
                        let older = updated[previous].items[i]
                        if older.current == item.original && older.stamp == before {
                            updated[previous].items[i].stamp = restored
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
        records = updated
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
        let tree: Data?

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

        static func read(_ url: URL, created: StagedEntry.Manifest? = nil, versions: CopyVersions? = nil) -> Self? {
            var info = stat()
            guard lstat(url.path, &info) == 0, versions?.matches(info) != false else { return nil }
            if info.st_mode & S_IFMT != S_IFDIR { return Self(info) }
            // Hash metadata, never file contents. A directory mtime alone does not
            // detect a write to an existing descendant. Fail closed on large trees.
            var hash = SHA256()
            var remaining = 4096
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            func visit(_ parent: Int32, _ name: String, _ expected: stat, depth: Int) -> Bool {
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
                    if entry.st_mode & S_IFMT == S_IFDIR, !visit(folder, child, entry, depth: depth + 1) { return false }
                }
                var final = stat()
                return fstat(folder, &final) == 0 && Self(final) == Self(expected)
            }
            guard visit(AT_FDCWD, url.path, info, depth: 0) else { return nil }
            return Self(info, tree: Data(hash.finalize()))
        }
    }

    /// Capture the source before it goes away. Do not follow a link at the leaf.
    struct Source {
        let stamp: Stamp
        let parent: Identity
        init?(_ url: URL) {
            guard let parent = Identity.parent(of: url), let stamp = Stamp.read(url) else { return nil }
            self.stamp = stamp
            self.parent = parent
        }
    }

    static func capture(_ kind: OperationUndoJournal.Kind, from original: URL, to current: URL,
                        expected: StagedEntry.Identity?, source: Source? = nil, created: StagedEntry.Manifest? = nil,
                        versions: CopyVersions? = nil) -> Self? {
        guard let expected, original.path != current.path, let parent = Identity.parent(of: current),
              let stamp = Stamp.read(current, created: created, versions: versions),
              stamp.identity.device == expected.device, stamp.identity.inode == expected.inode,
              kind == .copy || source?.stamp.matchesAfterRename(stamp) == true else { return nil }
        return Self(kind: kind, original: original, current: current, parent: parent,
                    originalParent: source?.parent, before: source?.stamp, stamp: stamp)
    }

    func unchanged() -> Bool {
        guard kind == .copy || (originalParent != nil && Identity.parent(of: original) == originalParent),
              Stamp.read(current) == stamp, Identity.parent(of: current) == parent else { return false }
        // A directory traversal can take time. Recheck the root name after the walk.
        var info = stat()
        return lstat(current.path, &info) == 0 && Stamp(info, tree: stamp.tree) == stamp
    }
}

extension OperationUndoJournal.Transaction {
    func execute(progress: @escaping @Sendable (FileOperationProgress) -> Void) -> FileOperationReport {
        let items = record.items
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

        for item in items {
            progress(.init(completedItems: results.count, totalItems: count, currentPath: item.current.path, bytesCopied: 0))
            if Task.isCancelled { return FileOperationReport(items: results, wasCancelled: true) }
            do {
                try protection.validate(item.current)
                guard item.unchanged() else { return failure(item, CocoaError(.fileReadUnknown)) }
                var result = FileOperationItemResult(source: item.current, destination: nil, outcome: .completed)
                if kind == .copy {
                    // There is deliberately no permanent-delete fallback.
                    var trashed: NSURL?
                    try FileManager.default.trashItem(at: item.current, resultingItemURL: &trashed)
                    result = .init(source: item.current, destination: trashed as URL?, outcome: .completed)
                } else {
                    try LocalBatchRenameFileSystem().renameExclusively(item.current, to: item.original)
                    result = .init(source: item.current, destination: item.original, outcome: .completed)
                    result.restoredStamp = UndoReceipt.Stamp.read(item.original)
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
            guard let stamp = expected[source.path], UndoReceipt.Identity.parent(of: source) == parent,
                  UndoReceipt.Identity.parent(of: destination) == parent, UndoReceipt.Stamp.read(source) == stamp else {
                throw CocoaError(.fileReadUnknown)
            }
            try base.renameExclusively(source, to: destination)
            expected[source.path] = nil
            if let next = UndoReceipt.Stamp.read(destination), stamp.matchesAfterRename(next) {
                expected[destination.path] = next
            }
        }
    }
}
