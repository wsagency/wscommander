import Foundation

/// Session-scoped staging for opening archive files stored inside another archive.
public actor NestedArchiveCache {
    public static let shared = NestedArchiveCache()
    public static let maximumArchiveCount = 64
    public static let maximumArchiveBytes: UInt64 = 512 * 1024 * 1024
    public static let maximumCacheBytes: UInt64 = 2 * 1024 * 1024 * 1024

    private let storage = NestedArchiveSessionStorage.shared
    private var materialized: [String: URL] = [:]
    private var bytesUsed: UInt64 = 0

    public init() {}

    public func openNestedArchive(outerURL: URL, entryPath: String) async throws -> URL {
        let key = outerURL.standardizedFileURL.path + "!" + entryPath
        if let cached = materialized[key], FileManager.default.fileExists(atPath: cached.path) {
            return cached
        }
        guard materialized.count < Self.maximumArchiveCount else {
            throw ProcessGroupRunnerError.failed("The nested archive session cache is full.")
        }

        let root = try storage.rootDirectory()
        let stage = root.appendingPathComponent("stage-\(UUID().uuidString)", isDirectory: true)
        try ArchiveStagingDirectory.prepare(stage)
        defer { try? FileManager.default.removeItem(at: stage) }
        let formatCache = ArchiveDirectoryCache()
        guard let format = try await formatCache.format(at: outerURL) else {
            throw ArchiveProviderError.unsupportedFormat("unknown")
        }
        let prefix = entryPath.hasSuffix("/") ? entryPath : entryPath + "/"
        switch format {
        case .zip:
            let archive = try await formatCache.archive(at: outerURL)
            let selected = archive.entries.filter { $0.path == entryPath || $0.path.hasPrefix(prefix) }
            guard !selected.isEmpty else { throw ArchiveError.invalidArchive("archive entry not found: \(entryPath)") }
            _ = try archive.extract(selected, to: stage, conflict: .fail, progress: nil)
        case .tar:
            let archive = try await formatCache.tarArchive(at: outerURL)
            let selected = archive.entries.filter { $0.path == entryPath || $0.path.hasPrefix(prefix) }
            guard !selected.isEmpty else { throw TarArchiveError.invalidArchive("archive entry not found: \(entryPath)") }
            _ = try archive.extract(selected, to: stage, conflict: .fail, progress: nil)
        case let processFormat where BsdtarArchiveReader.isProcessBacked(processFormat):
            let archive = try await formatCache.bsdtarArchive(at: outerURL, format: processFormat)
            let selected = archive.entries.filter { $0.path == entryPath || $0.path.hasPrefix(prefix) }
            guard !selected.isEmpty else { throw TarArchiveError.invalidArchive("archive entry not found: \(entryPath)") }
            _ = try archive.extract(selected, to: stage, conflict: .fail, progress: nil)
        default:
            throw ArchiveProviderError.unsupportedFormat(format.rawValue)
        }

        let extractedURL = stage.appendingPathComponent(entryPath)
        var info = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: extractedURL.path, isDirectory: &info), !info.boolValue else {
            throw ProcessGroupRunnerError.failed("The nested archive entry is not a regular file.")
        }
        guard let nestedFormat = try ArchiveFormat.detect(at: extractedURL) else {
            throw ArchiveProviderError.unsupportedFormat("unknown nested file")
        }
        guard nestedFormat == .zip || nestedFormat == .tar || nestedFormat == .tarGzip
            || nestedFormat == .tarXZ || nestedFormat == .tarBzip2
            || nestedFormat == .gzip || nestedFormat == .xz || nestedFormat == .bzip2
            || BsdtarArchiveReader.isProcessBacked(nestedFormat) else {
            throw ArchiveProviderError.unsupportedFormat(nestedFormat.rawValue)
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: extractedURL.path)
        let archiveSize = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        guard archiveSize <= Self.maximumArchiveBytes,
              bytesUsed <= Self.maximumCacheBytes - archiveSize else {
            throw ProcessGroupRunnerError.failed("The nested archive exceeds the session cache size limit.")
        }

        let cacheURL = root.appendingPathComponent("archive-\(UUID().uuidString)-\(extractedURL.lastPathComponent)")
        try FileManager.default.copyItem(at: extractedURL, to: cacheURL)
        let containingDirectory = (entryPath as NSString).deletingLastPathComponent
        let location = PaneLocation.archive(archiveURL: outerURL, innerPath: containingDirectory == "." ? "" : containingDirectory)
        NestedArchiveLocationRegistry.shared.register(
            cacheURL,
            containingLocation: location,
            entryName: (entryPath as NSString).lastPathComponent
        )
        materialized[key] = cacheURL
        bytesUsed += archiveSize
        return cacheURL
    }
    public nonisolated static func cleanupSession() {
        NestedArchiveSessionStorage.shared.cleanup()
        NestedArchiveLocationRegistry.shared.removeAll()
    }

    public func cleanup() {
        storage.cleanup()
        materialized.removeAll()
        bytesUsed = 0
        NestedArchiveLocationRegistry.shared.removeAll()
    }

    public static func containingLocation(for nestedURL: URL) -> PaneLocation? {
        NestedArchiveLocationRegistry.shared.containingLocation(for: nestedURL)
    }

    public static func containingEntryName(for nestedURL: URL) -> String? {
        NestedArchiveLocationRegistry.shared.containingEntryName(for: nestedURL)
    }

    public static func persistedLocation(_ location: PaneLocation) -> PaneLocation {
        guard case .archive(let url, _) = location,
              let containing = containingLocation(for: url) else { return location }
        return containing
    }
}

private final class NestedArchiveSessionStorage: @unchecked Sendable {
    static let shared = NestedArchiveSessionStorage()

    private let lock = NSLock()
    private var root: URL?

    func rootDirectory() throws -> URL {
        lock.lock()
        defer { lock.unlock() }
        if let root, FileManager.default.fileExists(atPath: root.path) { return root }
        let base = FileManager.default.temporaryDirectory
        let prefix = "wscommander-nested-archives-"
        let now = Date()
        for item in (try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        where item.lastPathComponent.hasPrefix(prefix) {
            let modified = (try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? now
            if now.timeIntervalSince(modified) > 86_400 { try? FileManager.default.removeItem(at: item) }
        }
        let directory = base.appendingPathComponent(prefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        root = directory
        return directory
    }

    func cleanup() {
        lock.lock()
        defer { lock.unlock() }
        if let root { try? FileManager.default.removeItem(at: root) }
        root = nil
    }
}

private final class NestedArchiveLocationRegistry: @unchecked Sendable {
    static let shared = NestedArchiveLocationRegistry()

    private struct Origin {
        let location: PaneLocation
        let entryName: String
    }

    private let lock = NSLock()
    private var origins: [String: Origin] = [:]

    func register(_ nestedURL: URL, containingLocation: PaneLocation, entryName: String) {
        lock.lock()
        origins[nestedURL.standardizedFileURL.path] = Origin(location: containingLocation, entryName: entryName)
        lock.unlock()
    }

    func containingLocation(for nestedURL: URL) -> PaneLocation? {
        lock.lock()
        defer { lock.unlock() }
        return origins[nestedURL.standardizedFileURL.path]?.location
    }

    func containingEntryName(for nestedURL: URL) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return origins[nestedURL.standardizedFileURL.path]?.entryName
    }

    func removeAll() {
        lock.lock()
        origins.removeAll()
        lock.unlock()
    }
}
