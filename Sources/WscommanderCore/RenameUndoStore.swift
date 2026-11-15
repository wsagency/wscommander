import Darwin
import Foundation

public struct RenameUndoEntry: Codable, Equatable, Sendable {
    public let device: UInt64
    public let inode: UInt64
    public let modificationTime: TimeInterval
    public let oldName: String
    public let newName: String
    public let directory: URL
    public init(device: UInt64, inode: UInt64, modificationTime: TimeInterval, oldName: String, newName: String, directory: URL) {
        self.device = device; self.inode = inode; self.modificationTime = modificationTime
        self.oldName = oldName; self.newName = newName; self.directory = directory
    }
}

public struct RenameUndoLog: Codable, Equatable, Sendable {
    public let version: Int
    public let entries: [RenameUndoEntry]
    public init(entries: [RenameUndoEntry]) { version = 1; self.entries = entries }
}

public struct RenameUndoStore: Sendable {
    public let directoryURL: URL
    public init(directoryURL: URL) { self.directoryURL = directoryURL }
    public func save(_ log: RenameUndoLog) throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(log)
        try data.write(to: directoryURL.appendingPathComponent("last.json"), options: .atomic)
    }
    public func load() throws -> RenameUndoLog {
        let log = try JSONDecoder().decode(RenameUndoLog.self, from: Data(contentsOf: directoryURL.appendingPathComponent("last.json")))
        guard log.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
        return log
    }
}
extension RenameUndoStore {
    public func undo(using executor: BatchRenameExecutor = BatchRenameExecutor()) throws -> RenameUndoReport {
        let log = try load()
        var pairs: [BatchRenamePair] = []
        var conflicts: [RenameUndoConflict] = []
        for entry in log.entries {
            let current = entry.directory.appendingPathComponent(entry.newName, isDirectory: false)
            var info = stat()
            let result = current.withUnsafeFileSystemRepresentation { path in path.map { lstat($0, &info) } ?? -1 }
            let modificationTime = result == 0
                ? TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000
                : nil
            guard result == 0,
                  UInt64(info.st_dev) == entry.device,
                  UInt64(info.st_ino) == entry.inode,
                  modificationTime == entry.modificationTime else {
                conflicts.append(RenameUndoConflict(entry: entry, reason: String(localized: "The renamed item is missing or has changed since the rename.", bundle: .main, comment: "Rename undo error.")))
                continue
            }
            pairs.append(BatchRenamePair(source: current, newName: entry.oldName))
        }
        let report = pairs.isEmpty
            ? nil
            : executor.execute(BatchRenamePlan(pairs: pairs))
        return RenameUndoReport(execution: report, conflicts: conflicts)
    }
}

public struct RenameUndoConflict: Equatable, Sendable {
    public let entry: RenameUndoEntry
    public let reason: String
    public init(entry: RenameUndoEntry, reason: String) { self.entry = entry; self.reason = reason }
}

public struct RenameUndoReport: Sendable {
    public let execution: BatchRenameReport?
    public let conflicts: [RenameUndoConflict]
    public init(execution: BatchRenameReport?, conflicts: [RenameUndoConflict]) {
        self.execution = execution
        self.conflicts = conflicts
    }
}
