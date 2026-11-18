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
            throw ProcessGroupRunnerError.failed(String(localized: "The nested archive session cache is full.", bundle: .main, comment: "Nested archive error."))
        }

        let session = try storage.rootDirectory()
        let root = session.url
        // The folder the entry is extracted into is the session folder's, and is removed with
        // what the extraction recorded in it.
        let stageFolder = try session.recording {
            try StagedEntry.createFolder(at: root.appendingPathComponent("stage-\(UUID().uuidString)", isDirectory: true))
        }
        let stage = stageFolder.url
        defer { _ = stageFolder.remove() }
        let formatCache = ArchiveDirectoryCache()
        let format = try await formatCache.format(at: outerURL)
        let prefix = entryPath.hasSuffix("/") ? entryPath : entryPath + "/"
        if let format, [.gzip, .xz, .bzip2].contains(format) {
            let archive = try await formatCache.streamArchive(at: outerURL, format: format)
            let selected = archive.entries.filter { $0.path == entryPath || $0.path.hasPrefix(prefix) }
            guard !selected.isEmpty else { throw ArchiveError.invalidArchive("archive entry not found: \(entryPath)") }
            _ = try stageFolder.recording { try archive.extract(selected, to: stage, conflict: .fail, progress: nil) }
        } else if let archive = try await formatCache.backend(at: outerURL) {
            let selected = archive.entries.filter { $0.path == entryPath || $0.path.hasPrefix(prefix) }
            guard !selected.isEmpty else { throw ArchiveError.invalidArchive("archive entry not found: \(entryPath)") }
            _ = try stageFolder.recording { try archive.extract(paths: selected.map(\.path), to: stage, conflict: .fail, progress: nil) }
        } else {
            throw ArchiveProviderError.unsupportedFormat(format?.rawValue ?? "unknown")
        }

        let extractedURL = stage.appendingPathComponent(entryPath)
        // Only what the extraction made is taken for the nested archive.
        try stageFolder.require(extractedURL)
        var info = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: extractedURL.path, isDirectory: &info), !info.boolValue else {
            throw ProcessGroupRunnerError.failed(String(localized: "The nested archive entry is not a regular file.", bundle: .main, comment: "Nested archive error."))
        }
        let nestedFormat = try ArchiveFormat.detect(at: extractedURL)
        let externalBackend = try ArchiveBackendRegistry.shared.backend(at: extractedURL)
        guard nestedFormat != nil || externalBackend != nil else {
            throw ArchiveProviderError.unsupportedFormat("unknown nested file")
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: extractedURL.path)
        let archiveSize = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        guard archiveSize <= Self.maximumArchiveBytes,
              bytesUsed <= Self.maximumCacheBytes - archiveSize else {
            throw ProcessGroupRunnerError.failed(String(localized: "The nested archive exceeds the session cache size limit.", bundle: .main, comment: "Nested archive error."))
        }

        let cacheURL = root.appendingPathComponent("archive-\(UUID().uuidString)-\(extractedURL.lastPathComponent)")
        try session.copy(extractedURL, to: cacheURL)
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
    /// The session folder as it was created, with what was put in it: only that folder is
    /// removed under its name, and only those entries with it.
    private var root: StagedEntry.Folder?

    func rootDirectory() throws -> StagedEntry.Folder {
        lock.lock()
        defer { lock.unlock() }
        if let root, FileManager.default.fileExists(atPath: root.url.path) { return root }
        let base = FileManager.default.temporaryDirectory
        let prefix = "wscommander-nested-archives-"
        let now = Date()
        for item in (try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        where item.lastPathComponent.hasPrefix(prefix) {
            let modified = (try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? now
            if now.timeIntervalSince(modified) > 86_400 { try? FileManager.default.removeItem(at: item) }
        }
        let directory = try StagedEntry.createFolder(at: base.appendingPathComponent(prefix + UUID().uuidString, isDirectory: true))
        root = directory
        return directory
    }

    func cleanup() {
        lock.lock()
        defer { lock.unlock() }
        if let root { _ = root.remove() }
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
