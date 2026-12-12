import Foundation
import os

// Swift String equality folds canonically equivalent spellings. A remote
// server can store both, so use the exact UTF-8 bytes for pane identity.
private enum PaneIdentity: Hashable {
    case local(URL), archive(URL, String), remote(String, Data)
    case localID(String), archiveID(String, String)
}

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

    private var identity: PaneIdentity {
        switch self {
        case .local(let value): .local(value)
        case .archive(let archive, let path): .archive(archive, path)
        case .remote(let profile, let path): .remote(profile, Data(path.utf8))
        }
    }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.identity == rhs.identity }
    public func hash(into hasher: inout Hasher) { hasher.combine(identity) }
}

public enum PaneEntryKind: String, Codable, Sendable { case file, directory, symbolicLink }

public enum PaneEntryID: Hashable, Codable, Sendable {
    case local(String)
    case archive(String, String)
    case remote(String, String)

    private var identity: PaneIdentity {
        switch self {
        case .local(let value): .localID(value)
        case .archive(let archive, let path): .archiveID(archive, path)
        case .remote(let profile, let path): .remote(profile, Data(path.utf8))
        }
    }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.identity == rhs.identity }
    public func hash(into hasher: inout Hasher) { hasher.combine(identity) }
}

public enum PaneEntryReference: Hashable, Codable, Sendable {
    case local(URL)
    case archive(archiveURL: URL, path: String)
    case remote(profileID: String, path: String)

    private var identity: PaneIdentity {
        switch self {
        case .local(let value): .local(value)
        case .archive(let archive, let path): .archive(archive, path)
        case .remote(let profile, let path): .remote(profile, Data(path.utf8))
        }
    }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.identity == rhs.identity }
    public func hash(into hasher: inout Hasher) { hasher.combine(identity) }
}

public struct PaneEntry: Sendable, Identifiable, Equatable {
    public let id: PaneEntryID
    public let reference: PaneEntryReference
    public let name: String
    public let kind: PaneEntryKind
    public let size: UInt64?
    public let modifiedAt: Date?
    public let attributes: String?
    public let networkVolumeLabel: String?
    fileprivate(set) var remoteSessionGeneration: UUID?

    public var displayName: String {
        guard let networkVolumeLabel else { return name }
        return String.localizedStringWithFormat(String(localized: "%1$@ (%2$@)", bundle: .main), name, networkVolumeLabel)
    }

    public init(id: PaneEntryID, reference: PaneEntryReference, name: String, kind: PaneEntryKind,
                size: UInt64?, modifiedAt: Date?, attributes: String? = nil, networkVolumeLabel: String? = nil) {
        self.id = id; self.reference = reference; self.name = name; self.kind = kind
        self.size = size; self.modifiedAt = modifiedAt; self.attributes = attributes
        self.networkVolumeLabel = networkVolumeLabel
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

    /// Remote servers may list distinct UTF-8 spellings of the same visible name.
    public func directory(named component: String) -> PaneEntry? {
        entries.first { entry in
            guard entry.kind == .directory else { return false }
            if case .remote = entry.reference { return entry.name.utf8.elementsEqual(component.utf8) }
            return entry.name == component
        }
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
    private let mountedNetworkVolumeLabels: @Sendable () -> [String: String]

    public init(listing: any DirectoryListing = LocalDirectoryListing()) {
        self.init(listing: listing, mountedNetworkVolumeLabels: NetworkVolumeMounter.mountedNetworkVolumeLabels)
    }

    init(listing: any DirectoryListing, mountedNetworkVolumeLabels: @escaping @Sendable () -> [String: String]) {
        self.listing = listing
        self.mountedNetworkVolumeLabels = mountedNetworkVolumeLabels
    }

    public func supports(_ location: PaneLocation) -> Bool { if case .local = location { true } else { false } }
    public func list(_ location: PaneLocation) async throws -> PaneListing {
        guard case .local(let url) = location else { throw NavigationError.notAFileURL }
        let networkLabels = url.standardizedFileURL.path == "/Volumes" ? mountedNetworkVolumeLabels() : [:]
        let entries = try await listing.list(url).map { item in
            let reference = PaneEntryReference.local(item.url)
            let path = item.url.standardizedFileURL.path
            let kind: PaneEntryKind = item.attributes.contains("l") ? .symbolicLink : (item.isDirectory ? .directory : .file)
            return PaneEntry(id: .local(path), reference: reference, name: item.name, kind: kind,
                             size: item.size >= 0 ? UInt64(item.size) : nil, modifiedAt: item.modifiedAt,
                             attributes: item.attributes, networkVolumeLabel: networkLabels[path])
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
            try await profile.makeFileSystem(credentials: credentials)
        }
    }
    public func supports(_ location: PaneLocation) -> Bool { if case .remote = location { true } else { false } }
    public func connect(profileID: String) async throws {
        guard let profile = profiles[profileID] else { throw RemoteFileSystemError.connectionLost(String(localized: "Remote profile is unavailable", bundle: .main, comment: "Pane location error or entry attribute note.")) }
        try await sessions.connect(profileID: profileID, profile: profile, factory: factory)
    }
    public func disconnect(profileID: String) async { await sessions.disconnect(profileID: profileID) }
    public func connectionState(profileID: String) async -> PaneConnectionState { await sessions.state(profileID: profileID) }
    public func list(_ location: PaneLocation) async throws -> PaneListing {
        guard case .remote(let profileID, let path) = location, let profile = profiles[profileID] else {
            throw RemoteFileSystemError.connectionLost(String(localized: "Remote profile is unavailable", bundle: .main, comment: "Pane location error or entry attribute note."))
        }
        let fs = try await sessions.establishedSession(profileID: profileID, profile: profile, factory: factory)
        let entries = try await fs.listForPane(path: path).map { item in
            let child = Self.join(path, item.name)
            var entry = PaneEntry(id: .remote(profileID, child), reference: .remote(profileID: profileID, path: child), name: item.name,
                                  kind: item.isSymlink ? .symbolicLink : (item.isDirectory ? .directory : .file), size: item.size,
                                  modifiedAt: item.modified, attributes: item.permissions)
            entry.remoteSessionGeneration = fs.generationID
            return entry
        }
        var capabilities = PaneCapabilities.localWritable.subtracting(.watch)
        if profile.protocolKind == .s3, !entries.contains(where: { $0.kind == .file }) { capabilities.remove(.rename) }
        return PaneListing(entries: entries, capabilities: capabilities, connectionState: .connected)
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
    private var sessions: [String: RemotePaneSession] = [:]
    private var states: [String: PaneConnectionState] = [:]
    private struct Generation: Sendable {
        var epoch = 0
        var canLookUp = true
    }
    private let generations = OSAllocatedUnfairLock(initialState: [String: Generation]())
    /// The in-flight session creation per profile, shared by every lookup that arrives while it runs.
    private var creations: [String: PendingCreation] = [:]
    private var nextCreationID = 0
    private struct PendingCreation {
        let id: Int
        let epoch: Int
    }
    /// Lookups waiting for a creation, by creation and then by lookup. Each one resumes on its own, so a cancelled
    /// lookup returns without waiting for the client and the others keep waiting.
    private var creationWaiters: [Int: [Int: CheckedContinuation<RemotePaneSession, Error>]] = [:]
    private var nextWaiterID = 0
    public init() {}

    /// The generation a starting transfer is allowed to use, even if it first needs the
    /// transport after a conflict or a handoff. Nil while an explicit Connect is required.
    nonisolated func generation(for profileID: String) -> Int? {
        generations.withLock {
            let generation = $0[profileID, default: Generation()]
            return generation.canLookUp ? generation.epoch : nil
        }
    }

    private func invalidateGeneration(for profileID: String) {
        generations.withLock {
            $0[profileID, default: Generation()].epoch += 1
            $0[profileID, default: Generation()].canLookUp = false
        }
    }
    /// Returns the profile's session, creating one lazily unless the profile was explicitly disconnected,
    /// its last Connect failed, or a Connect is under way. Only `connect` lifts that, and only when it got in.
    /// The returned session is valid until the next disconnect of the profile; callers may hold it across awaits.
    /// Concurrent lookups share one creation, so a profile has at most one session per connection generation.
    public func session(profileID: String, profile: RemoteConnectionProfile,
                        factory: @escaping RemotePaneLocationProvider.FileSystemFactory) async throws -> any RemoteFileSystem {
        try await establishedSession(profileID: profileID, profile: profile, factory: factory)
    }

    func establishedSession(profileID: String, profile: RemoteConnectionProfile,
                            factory: @escaping RemotePaneLocationProvider.FileSystemFactory,
                            requiring generation: Int? = nil) async throws -> RemotePaneSession {
        guard let epoch = self.generation(for: profileID), generation == nil || generation == epoch else {
            throw Self.disconnectedError
        }
        if let session = sessions[profileID] { return session }
        let creationID: Int
        if let pending = creations[profileID], pending.epoch == epoch {
            creationID = pending.id
        } else {
            states[profileID] = .connecting
            nextCreationID += 1
            creationID = nextCreationID
            creations[profileID] = PendingCreation(id: creationID, epoch: epoch)
            creationWaiters[creationID] = [:]
            // The creation is not cancelled with its lookups: a client that arrives after every lookup was cancelled
            // becomes the profile's session, owned by the registry and closed by Disconnect like any other.
            Task { await self.runCreation(profileID: profileID, profile: profile, epoch: epoch, creationID: creationID, factory: factory) }
        }
        nextWaiterID += 1
        let waiterID = nextWaiterID
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                creationWaiters[creationID]?[waiterID] = continuation
                if Task.isCancelled { cancelWaiter(waiterID, of: creationID) }
            }
        } onCancel: {
            Task { await self.cancelWaiter(waiterID, of: creationID) }
        }
    }
    /// A Connect that has not got in yet, with the session it made once it has one.
    private struct ConnectAttempt {
        let id: Int
        var session: RemotePaneSession?
    }
    /// The Connect under way per profile. The session it works with is its own until its first
    /// listing has succeeded: no lookup is given it before that.
    private var connecting: [String: ConnectAttempt] = [:]
    private var nextConnectID = 0

    /// The explicit Connect. It lifts a previous Disconnect, and only when it gets in: the
    /// clients open their transport on their first call, so a session that was merely created
    /// has connected to nothing. Until the first listing has worked, the session belongs to
    /// this Connect alone. The profile stays "connecting" and refuses every lookup, which
    /// includes an operation that was queued before a Disconnect and is resumed now: it would
    /// otherwise change the server through a connection the user did not get. A Connect that
    /// fails (no client, a refused password, an unknown host key, a cancelled dialog) closes
    /// the session it made, and only that one, and leaves the profile disconnected. A Connect
    /// that a Disconnect or a later Connect overtook closes its own session and changes nothing
    /// else: the profile's state and session are the later one's.
    public func connect(profileID: String, profile: RemoteConnectionProfile,
                        factory: @escaping RemotePaneLocationProvider.FileSystemFactory) async throws {
        try Task.checkCancellation()
        // A session that is there, or that a lookup is creating, is other work's: the listing
        // goes through it. One that was there before this Connect stays when the listing fails.
        if generation(for: profileID) != nil, sessions[profileID] != nil || creations[profileID] != nil {
            let hadSession = sessions[profileID] != nil
            let session = try await establishedSession(profileID: profileID, profile: profile, factory: factory)
            do {
                _ = try await session.list(path: profile.initialPath)
            } catch {
                if !hadSession { await connectFailed(profileID: profileID, session: session, error: error) }
                throw error
            }
            try Task.checkCancellation()
            guard sessions[profileID] === session else { throw Self.disconnectedError }
            return
        }
        nextConnectID += 1
        let attempt = nextConnectID
        connecting[profileID]?.session?.invalidate()
        connecting[profileID] = ConnectAttempt(id: attempt)
        invalidateGeneration(for: profileID)
        states[profileID] = .connecting
        var made: RemotePaneSession?
        do {
            let session = RemotePaneSession(try await factory(profile), profile: profile)
            made = session
            try Task.checkCancellation()
            guard connecting[profileID]?.id == attempt else { throw Self.disconnectedError }
            connecting[profileID]?.session = session
            _ = try await session.list(path: profile.initialPath)
            try Task.checkCancellation()
            guard connecting[profileID]?.id == attempt else { throw Self.disconnectedError }
            connecting[profileID] = nil
            sessions[profileID] = session
            states[profileID] = .connected
            generations.withLock { $0[profileID, default: Generation()].canLookUp = true }
        } catch {
            if connecting[profileID]?.id == attempt {
                connecting[profileID] = nil
                states[profileID] = error is CancellationError ? .disconnected : .failed(error.localizedDescription)
            }
            made?.invalidate()
            await made?.closeWhenIdle()
            throw error
        }
    }
    /// Ends the generation of `session`, which a Connect's failed listing went through, when it
    /// is still the profile's session. A session that took its place meanwhile is not touched.
    private func connectFailed(profileID: String, session: RemotePaneSession, error: Error) async {
        if sessions[profileID] === session {
            sessions[profileID] = nil
            invalidateGeneration(for: profileID)
            states[profileID] = .failed(error.localizedDescription)
        }
        session.invalidate()
        await session.closeWhenIdle()
    }
    private func cancelWaiter(_ waiterID: Int, of creationID: Int) {
        creationWaiters[creationID]?.removeValue(forKey: waiterID)?.resume(throwing: CancellationError())
    }
    private func runCreation(profileID: String, profile: RemoteConnectionProfile, epoch: Int, creationID: Int,
                             factory: RemotePaneLocationProvider.FileSystemFactory) async {
        let result: Result<RemotePaneSession, Error>
        do { result = .success(try await createSession(profileID: profileID, profile: profile, epoch: epoch, creationID: creationID, factory: factory)) }
        catch { result = .failure(error) }
        creationWaiters.removeValue(forKey: creationID)?.values.forEach { $0.resume(with: result) }
    }
    private func createSession(profileID: String, profile: RemoteConnectionProfile, epoch: Int, creationID: Int,
                               factory: RemotePaneLocationProvider.FileSystemFactory) async throws -> RemotePaneSession {
        let fileSystem: any RemoteFileSystem
        do { fileSystem = try await factory(profile) }
        catch {
            if creations[profileID]?.id == creationID { creations[profileID] = nil }
            if generation(for: profileID) == epoch { states[profileID] = .failed(error.localizedDescription) }
            throw error
        }
        if creations[profileID]?.id == creationID { creations[profileID] = nil }
        // A disconnect that ran while the factory was suspended wins over this creation.
        guard generation(for: profileID) == epoch else {
            await fileSystem.disconnect()
            throw Self.disconnectedError
        }
        // Never keep a second client for one connection generation.
        if let session = sessions[profileID] {
            await fileSystem.disconnect()
            return session
        }
        let session = RemotePaneSession(fileSystem, profile: profile)
        sessions[profileID] = session
        states[profileID] = .connected
        return session
    }
    /// Lookups currently waiting for the profile's in-flight session creation; tests use it to hold an interleaving open.
    func lookupsAwaitingCreation(profileID: String) -> Int {
        creations[profileID].flatMap { creationWaiters[$0.id]?.count } ?? 0
    }
    public func disconnect(profileID: String) async {
        let session = invalidate(profileID: profileID)
        await session?.closeWhenIdle()
    }

    public func connectedProfile(profileID: String) -> (profile: RemoteConnectionProfile, generationID: UUID)? {
        guard let session = sessions[profileID] else { return nil }
        return (session.profile, session.generationID)
    }

    /// A confirmation applies only to the session that was connected when it was shown.
    public func disconnect(profileID: String, expectedGeneration: UUID) async -> Bool {
        guard !Task.isCancelled, sessions[profileID]?.generationID == expectedGeneration else { return false }
        let session = invalidate(profileID: profileID)
        await session?.closeWhenIdle()
        return true
    }

    private func invalidate(profileID: String) -> RemotePaneSession? {
        // Publish the disconnect before suspending so concurrent listings cannot observe or recreate the old session,
        // and end the session's generation so callers still holding it cannot reopen its transport.
        let session = sessions.removeValue(forKey: profileID)
        session?.invalidate()
        // A Connect under way is overtaken: its session takes no further call, and that Connect closes it.
        connecting.removeValue(forKey: profileID)?.session?.invalidate()
        states[profileID] = .disconnected
        invalidateGeneration(for: profileID)
        return session
    }
    static var disconnectedError: RemoteFileSystemError {
        .connectionLost(String(localized: "Remote location disconnected.", bundle: .main, comment: "Remote session error after an explicit disconnect."))
    }
    public func state(profileID: String) -> PaneConnectionState { states[profileID] ?? .disconnected }

    /// A read of the existing pane's metadata never looks up or creates a transport.
    func listedTransferSizes(profileID: String, path: String, requiring generation: Int) -> [Data: Int64] {
        guard self.generation(for: profileID) == generation else { return [:] }
        return sessions[profileID]?.listedTransferSizes(path: path) ?? [:]
    }

    /// An interactive change operates on the user's current session and never waits for a
    /// connection attempt or causes a disconnected profile to be reopened.
    func connectedSession(profileID: String, expectedGeneration: UUID) throws -> any RemoteFileSystem {
        guard let session = sessions[profileID], states[profileID] == .connected else { throw Self.disconnectedError }
        guard session.generationID == expectedGeneration else { throw InteractiveRenameError.sourceChanged }
        return session
    }
}

/// One connection generation of a remote profile, as handed out by `RemotePaneSessionRegistry`.
/// Clients such as `SFTPClient` reopen a closed transport on their next call, so a caller that held the
/// session across an await (a conflict sheet, a queued step, the next file of a transfer) could otherwise
/// reconnect a profile the user disconnected. After `invalidate()` every call fails with
/// "Remote location disconnected."; calls already running finish before the transport is closed.
final class RemotePaneSession: RemoteFileSystem, @unchecked Sendable {
    let generationID = UUID()
    let profile: RemoteConnectionProfile
    private let fileSystem: any RemoteFileSystem
    private let lock = NSLock()
    private var invalidated = false
    private var runningCalls = 0
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private var lastPaneSizes: (path: String, sizes: [Data: Int64])?

    init(_ fileSystem: any RemoteFileSystem, profile: RemoteConnectionProfile) {
        self.fileSystem = fileSystem
        self.profile = profile
    }

    func list(path: String) async throws -> [RemoteEntry] {
        try await admitted { try await self.fileSystem.list(path: path) }
    }
    func transferOnServer(from source: String, to destination: String, move: Bool) async throws {
        guard let client = fileSystem as? WebDAVClient else { throw RemoteFileSystemError.unsupported("WebDAV") }
        try await admitted {
            if move { try await client.rename(from: source, to: destination) }
            else { try await client.copy(from: source, to: destination) }
        }
    }

    var supportsConditionalRemoval: Bool { fileSystem is any HTTPFileSystem }

    func replacementTag(_ path: String) async throws -> String? {
        guard let client = fileSystem as? any HTTPFileSystem else { return nil }
        return try await admitted { try await client.replacementTag(path) }
    }

    func removeDownloadedFile(_ path: String, matching local: URL, originalTag: String) async throws {
        guard let client = fileSystem as? any HTTPFileSystem else { throw RemoteFileSystemError.unsupported("HTTP") }
        try await admitted { try await client.removeDownloadedFile(path, matching: local, originalTag: originalTag) }
    }

    func listForPane(path: String) async throws -> [RemoteEntry] {
        let entries = try await list(path: path)
        // Bound the metadata kept in addition to the pane's own listing.
        let sizes = entries.prefix(4096).reduce(into: [Data: Int64]()) { $0[Data($1.name.utf8)] = $1.transferPayloadSize }
        lock.withLock {
            if !invalidated { lastPaneSizes = (RemotePaneLocationProvider.normalize(path), sizes) }
        }
        return entries
    }
    func listedTransferSizes(path: String) -> [Data: Int64] {
        lock.withLock {
            guard !invalidated, let lastPaneSizes, lastPaneSizes.path.utf8.elementsEqual(path.utf8) else { return [:] }
            return lastPaneSizes.sizes
        }
    }
    func download(from remotePath: String, to localURL: URL, conflict: RemoteConflictPolicy,
                  progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
        try await admitted { try await self.fileSystem.download(from: remotePath, to: localURL, conflict: conflict, progress: progress) }
    }
    func upload(from localURL: URL, to remotePath: String, conflict: RemoteConflictPolicy,
                progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
        try await admitted { try await self.fileSystem.upload(from: localURL, to: remotePath, conflict: conflict, progress: progress) }
    }
    func makeDirectory(path: String) async throws {
        try await admitted { try await self.fileSystem.makeDirectory(path: path) }
    }
    func delete(path: String, isDirectory: Bool) async throws {
        try await admitted { try await self.fileSystem.delete(path: path, isDirectory: isDirectory) }
    }
    func rename(from sourcePath: String, to destinationPath: String) async throws {
        try await admitted { try await self.fileSystem.rename(from: sourcePath, to: destinationPath) }
    }
    // Every requirement is forwarded: the protocol's defaults would otherwise answer for the client
    // (no atomic replacement, no digest, a comparison by download) without asking it.
    func renameAcceptingUnconfirmedName(from sourcePath: String, to destinationPath: String) async throws {
        try await admitted { try await self.fileSystem.renameAcceptingUnconfirmedName(from: sourcePath, to: destinationPath) }
    }
    /// After Disconnect the client is not asked, which would open its transport again; the
    /// upload itself is refused then.
    func canReplaceUploadedFile() async -> Bool {
        guard (try? admit()) != nil else { return true }
        defer { leave() }
        return await fileSystem.canReplaceUploadedFile()
    }
    /// False after Disconnect, without asking the client: asking would open its transport again.
    func canRenameReplacingFile() async -> Bool {
        guard (try? admit()) != nil else { return false }
        defer { leave() }
        return await fileSystem.canRenameReplacingFile()
    }
    func renameReplacingFile(from sourcePath: String, to destinationPath: String) async throws {
        try await admitted { try await self.fileSystem.renameReplacingFile(from: sourcePath, to: destinationPath) }
    }
    func contentDigest(of path: String) async throws -> RemoteContentDigest? {
        try await admitted { try await self.fileSystem.contentDigest(of: path) }
    }
    func content(of path: String, equals localURL: URL) async throws -> Bool {
        try await admitted { try await self.fileSystem.content(of: path, equals: localURL) }
    }
    func disconnect() async {
        invalidate()
        await closeWhenIdle()
    }

    /// Ends this generation: calls that have not started yet fail from now on.
    func invalidate() {
        lock.lock(); defer { lock.unlock() }
        invalidated = true
    }

    /// Waits for calls admitted before `invalidate()` and then closes the underlying client.
    /// The clients serialize their own calls and close, so this waits no longer than closing them directly did.
    func closeWhenIdle() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if !addIdleWaiter(continuation) { continuation.resume() }
        }
        await fileSystem.disconnect()
    }

    private func admitted<T>(_ call: () async throws -> T) async throws -> T {
        try admit()
        defer { leave() }
        return try await call()
    }
    private func admit() throws {
        lock.lock(); defer { lock.unlock() }
        guard !invalidated else { throw RemotePaneSessionRegistry.disconnectedError }
        // FTP and SFTP hold their serialized client slot across the whole call, including
        // while delivering transfer progress. A UI rename must not wait for that slot.
        if InteractiveRenameSource.current != nil, runningCalls > 0 { throw InteractiveRenameError.remoteBusy }
        runningCalls += 1
    }
    private func leave() {
        lock.lock()
        runningCalls -= 1
        let waiters = runningCalls == 0 ? idleWaiters : []
        if runningCalls == 0 { idleWaiters.removeAll() }
        lock.unlock()
        waiters.forEach { $0.resume() }
    }
    /// Returns false when no admitted call is running, so the caller resumes immediately.
    private func addIdleWaiter(_ continuation: CheckedContinuation<Void, Never>) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard runningCalls > 0 else { return false }
        idleWaiters.append(continuation)
        return true
    }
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
            if let p, p.protocolKind.usesHTTPS { return p.httpDisplayPath(RemotePaneLocationProvider.normalize(path)) }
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
