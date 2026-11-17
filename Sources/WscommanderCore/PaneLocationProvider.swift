import Foundation

public enum PaneLocation: Codable, Equatable, Sendable, Hashable {
    case local(URL)
    case archive(archiveURL: URL, innerPath: String)
    case remote(profileID: String, path: String)

    public var displayString: String {
        switch self {
        case .local(let url): return url.path
        case .archive(let url, let path): return "\(url.lastPathComponent)!/\(path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))"
        case .remote(_, let path): return path
        }
    }

}

public enum PaneEntryKind: String, Codable, Sendable { case file, directory, symbolicLink }

public enum PaneEntryID: Hashable, Codable, Sendable {
    case local(String)
    case archive(String, String)
    case remote(String, String)
}

public enum PaneEntryReference: Hashable, Codable, Sendable {
    case local(URL)
    case archive(archiveURL: URL, path: String)
    case remote(profileID: String, path: String)
}

public struct PaneEntry: Sendable, Identifiable {
    public let id: PaneEntryID
    public let reference: PaneEntryReference
    public let name: String
    public let kind: PaneEntryKind
    public let size: UInt64?
    public let modifiedAt: Date?
    public let attributes: String?

    public init(id: PaneEntryID, reference: PaneEntryReference, name: String, kind: PaneEntryKind,
                size: UInt64?, modifiedAt: Date?, attributes: String? = nil) {
        self.id = id; self.reference = reference; self.name = name; self.kind = kind
        self.size = size; self.modifiedAt = modifiedAt; self.attributes = attributes
    }
}

public struct PaneCapabilities: OptionSet, Sendable, Codable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let create = Self(rawValue: 1 << 0)
    public static let rename = Self(rawValue: 1 << 1)
    public static let delete = Self(rawValue: 1 << 2)
    public static let watch = Self(rawValue: 1 << 3)
    public static let write = Self(rawValue: 1 << 4)
    public static let localWritable: Self = [.create, .rename, .delete, .watch, .write]
}

public enum PaneConnectionState: Sendable, Equatable { case notApplicable, disconnected, connecting, connected, failed(String) }

public struct PaneListing: Sendable {
    public let entries: [PaneEntry]
    public let capabilities: PaneCapabilities
    public let connectionState: PaneConnectionState
    public init(entries: [PaneEntry], capabilities: PaneCapabilities, connectionState: PaneConnectionState = .notApplicable) {
        self.entries = entries; self.capabilities = capabilities; self.connectionState = connectionState
    }
}

public protocol PaneLocationProvider: Sendable {
    func supports(_ location: PaneLocation) -> Bool
    func list(_ location: PaneLocation) async throws -> PaneListing
    func parent(of location: PaneLocation) -> PaneLocation?
    func childLocation(for entry: PaneEntry, in location: PaneLocation) -> PaneLocation?
}

public struct LocalPaneLocationProvider: PaneLocationProvider {
    private let listing: any DirectoryListing
    public init(listing: any DirectoryListing = LocalDirectoryListing()) { self.listing = listing }
    public func supports(_ location: PaneLocation) -> Bool { if case .local = location { true } else { false } }
    public func list(_ location: PaneLocation) async throws -> PaneListing {
        guard case .local(let url) = location else { throw NavigationError.notAFileURL }
        let entries = try await listing.list(url).map { item in
            let reference = PaneEntryReference.local(item.url)
            let id = PaneEntryID.local(item.url.standardizedFileURL.path)
            let kind: PaneEntryKind = item.attributes.contains("l") ? .symbolicLink : (item.isDirectory ? .directory : .file)
            return PaneEntry(id: id, reference: reference, name: item.name, kind: kind,
                             size: item.size >= 0 ? UInt64(item.size) : nil, modifiedAt: item.modifiedAt, attributes: item.attributes)
        }
        return PaneListing(entries: entries, capabilities: .localWritable)
    }
    public func parent(of location: PaneLocation) -> PaneLocation? {
        guard case .local(let url) = location else { return nil }
        let parent = url.deletingLastPathComponent().standardizedFileURL
        return parent == url.standardizedFileURL ? nil : .local(parent)
    }
    public func childLocation(for entry: PaneEntry, in location: PaneLocation) -> PaneLocation? {
        guard case .local(let url) = entry.reference else { return nil }
        if entry.kind == .directory { return .local(url) }
        if entry.kind == .file, ArchiveFormat.isArchiveFilename(url) {
            return .archive(archiveURL: url, innerPath: "")
        }
        return nil
    }
}

public enum ArchiveProviderError: Error, LocalizedError, Sendable {
    case unsupportedFormat(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let format):
            String(localized: "Archive format \(format) is unsupported on this macOS version.", bundle: .main, comment: "Pane location error or entry attribute note.")
        }
    }
}

public struct ArchivePaneLocationProvider: PaneLocationProvider {
    private let cache: ArchiveDirectoryCache

    public init(cache: ArchiveDirectoryCache = ArchiveDirectoryCache()) {
        self.cache = cache
    }

    public func supports(_ location: PaneLocation) -> Bool {
        if case .archive = location { true } else { false }
    }

    public func list(_ location: PaneLocation) async throws -> PaneListing {
        guard case .archive(let url, let inner) = location else {
            throw NavigationError.notAFileURL
        }
        let format = try await cache.format(at: url)
        let entries: [PaneEntry]
        var archiveWritable = format?.isModifiable == true
        switch format {
        case let format? where format == .gzip || format == .xz || format == .bzip2:
            let archive = try await cache.streamArchive(at: url, format: format)
            entries = archive.children(of: inner).map { item in
                let path = item.path
                return PaneEntry(id: .archive(url.standardizedFileURL.path, path),
                                 reference: .archive(archiveURL: url, path: path),
                                 name: path.split(separator: "/").last.map(String.init) ?? path,
                                 kind: .file, size: item.size, modifiedAt: item.modificationDate,
                                 attributes: nil)
            }
        default:
            guard let archive = try await cache.backend(at: url) else {
                throw ArchiveProviderError.unsupportedFormat(format?.rawValue ?? "unknown")
            }
            archiveWritable = archive.isWritable
            entries = archive.children(of: inner).map { item in
                let path = item.path.hasSuffix("/") ? String(item.path.dropLast()) : item.path
                let kind: PaneEntryKind = item.isSymlink ? .symbolicLink : (item.isDirectory ? .directory : .file)
                return PaneEntry(id: .archive(url.standardizedFileURL.path, path),
                                 reference: .archive(archiveURL: url, path: path),
                                 name: path.split(separator: "/").last.map(String.init) ?? path,
                                 kind: kind, size: item.size, modifiedAt: item.modificationDate,
                                 attributes: item.isLatin1FallbackName
                                    ? String(localized: "Latin-1 fallback; individual extraction unavailable", bundle: .main, comment: "Pane location error or entry attribute note.") : nil)
            }
        }
        return PaneListing(entries: entries, capabilities: archiveWritable ? .localWritable : [])
    }

    public func parent(of location: PaneLocation) -> PaneLocation? {
        guard case .archive(let url, let inner) = location else { return nil }
        let components = inner.split(separator: "/")
        guard !components.isEmpty else {
            return NestedArchiveCache.containingLocation(for: url) ?? .local(url.deletingLastPathComponent())
        }
        return .archive(archiveURL: url, innerPath: components.dropLast().joined(separator: "/"))
    }

    public func childLocation(for entry: PaneEntry, in location: PaneLocation) -> PaneLocation? {
        guard entry.kind == .directory, case .archive(let url, let path) = entry.reference else { return nil }
        return .archive(archiveURL: url, innerPath: path)
    }
}

public actor ArchiveDirectoryCache {
    private struct Key: Equatable {
        let path: String
        let inode: UInt64
        let modified: Date
        let size: UInt64
    }

    private enum CachedArchive {
        case zip(ZipArchive)
        case tar(TarArchive)
        case bsdtar(BsdtarArchiveReader)
        case stream(CompressedStreamArchiveReader)
        case backend(any ArchiveBackend)
    }

    private struct CachedValue {
        let key: Key
        let archive: CachedArchive
    }

    private let maximumEntries: Int
    private let backendRegistry: ArchiveBackendRegistry
    private var values: [String: CachedValue] = [:]
    private var leastRecentlyUsed: [String] = []

    public init(maximumEntries: Int = 64, backendRegistry: ArchiveBackendRegistry? = nil) {
        self.maximumEntries = max(1, maximumEntries)
        self.backendRegistry = backendRegistry ?? ArchiveBackendRegistry.shared
    }

    public func format(at url: URL) throws -> ArchiveFormat? {
        try ArchiveFormat.detect(at: url)
    }

    public func archive(at url: URL) throws -> ZipArchive {
        let key = try cacheKey(for: url)
        if let cached = values[key.path], cached.key == key, case .zip(let archive) = cached.archive {
            touch(key.path)
            return archive
        }
        let archive = try ZipArchive(url: url)
        store(archive: .zip(archive), for: key)
        return archive
    }

    func backend(at url: URL) throws -> (any ArchiveBackend)? {
        let key = try cacheKey(for: url)
        if let cached = values[key.path], cached.key == key, case .backend(let backend) = cached.archive {
            touch(key.path)
            return backend
        }
        guard let backend = try backendRegistry.backend(at: url) else { return nil }
        store(archive: .backend(backend), for: key)
        return backend
    }
    func writableBackend(at url: URL) throws -> (any ArchiveBackend)? {
        try backendRegistry.writableBackend(at: url)
    }

    public func tarArchive(at url: URL) throws -> TarArchive {
        let key = try cacheKey(for: url)
        if let cached = values[key.path], cached.key == key, case .tar(let archive) = cached.archive {
            touch(key.path)
            return archive
        }
        let archive = try TarArchive(url: url)
        store(archive: .tar(archive), for: key)
        return archive
    }
    public func bsdtarArchive(at url: URL, format: ArchiveFormat) throws -> BsdtarArchiveReader {
        let key = try cacheKey(for: url)
        if let cached = values[key.path], cached.key == key,
           case .bsdtar(let archive) = cached.archive, archive.format == format {
            touch(key.path)
            return archive
        }
        let archive = try BsdtarArchiveReader(url: url, format: format)
        store(archive: .bsdtar(archive), for: key)
        return archive
    }
    public func streamArchive(at url: URL, format: ArchiveFormat) throws -> CompressedStreamArchiveReader {
        let key = try cacheKey(for: url)
        if let cached = values[key.path], cached.key == key,
           case .stream(let archive) = cached.archive, archive.format == format {
            touch(key.path)
            return archive
        }
        let archive = try CompressedStreamArchiveReader(url: url, format: format)
        store(archive: .stream(archive), for: key)
        return archive
    }

    private func cacheKey(for url: URL) throws -> Key {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return Key(path: url.standardizedFileURL.path,
                   inode: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0,
                   modified: attributes[.modificationDate] as? Date ?? .distantPast,
                   size: (attributes[.size] as? NSNumber)?.uint64Value ?? 0)
    }

    private func store(archive: CachedArchive, for key: Key) {
        values[key.path] = CachedValue(key: key, archive: archive)
        touch(key.path)
        while values.count > maximumEntries, let oldest = leastRecentlyUsed.first {
            leastRecentlyUsed.removeFirst()
            values.removeValue(forKey: oldest)
        }
    }

    private func touch(_ path: String) {
        leastRecentlyUsed.removeAll { $0 == path }
        leastRecentlyUsed.append(path)
    }
}

public struct RemotePaneLocationProvider: PaneLocationProvider {
    public typealias FileSystemFactory = @Sendable (RemoteConnectionProfile) async throws -> any RemoteFileSystem
    let profiles: [String: RemoteConnectionProfile]
    let factory: FileSystemFactory
    let sessions: RemotePaneSessionRegistry
    public init(profiles: [RemoteConnectionProfile], sessions: RemotePaneSessionRegistry = RemotePaneSessionRegistry(),
                credentials: any RemoteCredentialStore = KeychainRemoteCredentialStore(),
                factory: FileSystemFactory? = nil) {
        self.profiles = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, $0) })
        self.sessions = sessions
        self.factory = factory ?? { profile in
            switch profile.protocolKind {
            case .ftp: return FTPClient(profile: profile, credentials: credentials)
            case .sftp: return SFTPClient(profile: profile, remoteSettings: .init(), credentials: credentials)
            }
        }
    }
    public func supports(_ location: PaneLocation) -> Bool { if case .remote = location { true } else { false } }
    public func connect(profileID: String) async throws {
        guard let profile = profiles[profileID] else { throw RemoteFileSystemError.connectionLost(String(localized: "Remote profile is unavailable", bundle: .main, comment: "Pane location error or entry attribute note.")) }
        let session = try await sessions.session(profileID: profileID, profile: profile, factory: factory, reconnect: true)
        _ = try await session.list(path: profile.initialPath)
    }
    public func disconnect(profileID: String) async { await sessions.disconnect(profileID: profileID) }
    public func connectionState(profileID: String) async -> PaneConnectionState { await sessions.state(profileID: profileID) }
    public func list(_ location: PaneLocation) async throws -> PaneListing {
        guard case .remote(let profileID, let path) = location, let profile = profiles[profileID] else {
            throw RemoteFileSystemError.connectionLost(String(localized: "Remote profile is unavailable", bundle: .main, comment: "Pane location error or entry attribute note."))
        }
        let fs = try await sessions.session(profileID: profileID, profile: profile, factory: factory)
        let entries = try await fs.list(path: path).map { item in
            let child = Self.join(path, item.name)
            return PaneEntry(id: .remote(profileID, child), reference: .remote(profileID: profileID, path: child), name: item.name,
                             kind: item.isSymlink ? .symbolicLink : (item.isDirectory ? .directory : .file), size: item.size,
                             modifiedAt: item.modified, attributes: item.permissions)
        }
        return PaneListing(entries: entries, capabilities: .localWritable.subtracting(.watch), connectionState: .connected)
    }
    public func parent(of location: PaneLocation) -> PaneLocation? {
        guard case .remote(let profile, let path) = location else { return nil }
        let normalized = Self.normalize(path)
        guard normalized != "/" else { return nil }
        return .remote(profileID: profile, path: (normalized as NSString).deletingLastPathComponent.isEmpty ? "/" : (normalized as NSString).deletingLastPathComponent)
    }
    public func childLocation(for entry: PaneEntry, in location: PaneLocation) -> PaneLocation? {
        guard entry.kind == .directory, case .remote(let profile, let path) = entry.reference else { return nil }
        return .remote(profileID: profile, path: path)
    }
    public static func normalize(_ path: String) -> String {
        let parts = path.split(separator: "/").reduce(into: [Substring]()) { result, part in
            if part == ".." { if !result.isEmpty { result.removeLast() } }
            else if part != "." && !part.isEmpty { result.append(part) }
        }
        return "/" + parts.joined(separator: "/")
    }
    private static func join(_ base: String, _ name: String) -> String { normalize((base.hasSuffix("/") ? base : base + "/") + name) }
}

public actor RemotePaneSessionRegistry {
    private var sessions: [String: any RemoteFileSystem] = [:]
    private var states: [String: PaneConnectionState] = [:]
    /// Profiles the user disconnected; listings and operations do not reopen them until an explicit connect.
    private var disconnectedProfiles: Set<String> = []
    private var disconnectEpochs: [String: Int] = [:]
    public init() {}
    /// Returns the profile's session, creating one lazily unless the profile was explicitly disconnected.
    /// `reconnect` is the explicit Connect path that lifts a previous disconnect.
    public func session(profileID: String, profile: RemoteConnectionProfile, factory: RemotePaneLocationProvider.FileSystemFactory,
                        reconnect: Bool = false) async throws -> any RemoteFileSystem {
        if reconnect { disconnectedProfiles.remove(profileID) }
        guard !disconnectedProfiles.contains(profileID) else { throw Self.disconnectedError }
        if let session = sessions[profileID] { return session }
        let epoch = disconnectEpochs[profileID, default: 0]
        states[profileID] = .connecting
        let session: any RemoteFileSystem
        do { session = try await factory(profile) }
        catch {
            if disconnectEpochs[profileID, default: 0] == epoch { states[profileID] = .failed(error.localizedDescription) }
            throw error
        }
        // A disconnect that ran while the factory was suspended wins over this creation.
        guard disconnectEpochs[profileID, default: 0] == epoch else {
            await session.disconnect()
            throw Self.disconnectedError
        }
        sessions[profileID] = session
        states[profileID] = .connected
        return session
    }
    public func disconnect(profileID: String) async {
        // Publish the disconnect before suspending so concurrent listings cannot observe or recreate the old session.
        let session = sessions.removeValue(forKey: profileID)
        states[profileID] = .disconnected
        disconnectedProfiles.insert(profileID)
        disconnectEpochs[profileID, default: 0] += 1
        await session?.disconnect()
    }
    private static var disconnectedError: RemoteFileSystemError {
        .connectionLost(String(localized: "Remote location disconnected.", bundle: .main, comment: "Remote session error after an explicit disconnect."))
    }
    public func state(profileID: String) -> PaneConnectionState { states[profileID] ?? .disconnected }
}

public struct PaneLocationRouter: Sendable {
    public let local: LocalPaneLocationProvider
    public let archive: ArchivePaneLocationProvider
    public let remote: RemotePaneLocationProvider
    public init(local: LocalPaneLocationProvider = LocalPaneLocationProvider(), archive: ArchivePaneLocationProvider = ArchivePaneLocationProvider(), remote: RemotePaneLocationProvider) {
        self.local = local; self.archive = archive; self.remote = remote
    }
    public func provider(for location: PaneLocation) throws -> any PaneLocationProvider {
        if local.supports(location) { return local }; if archive.supports(location) { return archive }; if remote.supports(location) { return remote }
        throw NavigationError.notAFileURL
    }
    public func list(_ location: PaneLocation) async throws -> PaneListing { try await provider(for: location).list(location) }
    public func parent(of location: PaneLocation) -> PaneLocation? { (try? provider(for: location))?.parent(of: location) }
    public func childLocation(for entry: PaneEntry, in location: PaneLocation) -> PaneLocation? { (try? provider(for: location))?.childLocation(for: entry, in: location) }
    public func displayString(for location: PaneLocation) -> String {
        switch location {
        case .local(let url): return url.path
        case .archive(let url, let inner): return inner.isEmpty ? "\(url.lastPathComponent)!/" : "\(url.lastPathComponent)!/\(inner)"
        case .remote(let profileID, let path):
            let p = remote.profile(profileID: profileID)
            return "\(p?.protocolKind.rawValue ?? "remote")://\(p?.username.isEmpty == false ? "\(p!.username)@" : "")\(p?.host ?? profileID)\(RemotePaneLocationProvider.normalize(path))"
        }
    }
}

public extension RemotePaneLocationProvider {
    func sessionForOperation(profileID: String, profile: RemoteConnectionProfile) async throws -> any RemoteFileSystem {
        try await sessions.session(profileID: profileID, profile: profile, factory: factory)
    }
    func profile(profileID: String) -> RemoteConnectionProfile? { profiles[profileID] }
}
