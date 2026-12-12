import Darwin
import Foundation

/// An ordinary pane listing may use LIST, omit malformed records, or lose file type information.
/// Only providers that can supply a complete typed listing can participate in a review.
protocol RemoteSyncListing: RemoteFileSystem {
    func syncListing(path: String) async throws -> [RemoteEntry]
    func replaceForSync(_ replacement: RemoteSyncReplacement,
                        progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws
}

struct RemoteSyncReplacement: Sendable {
    let source: URL
    let stamp: SyncStamp
    let target: String
    let previous: RemoteEntry
    let digest: RemoteContentDigest
    let backup: String
}

/// Private scratch space for a single preview read or reviewed upload. Never leave
/// the bytes in the sync roots, or remove a file that took the temporary name.
func withSyncScratch<T>(_ body: (StagedEntry.Workshop) async throws -> T) async throws -> T {
    let workshop = try StagedEntry.Workshop(for: FileManager.default.temporaryDirectory.appendingPathComponent("payload"))
    let result: T
    do { result = try await body(workshop) }
    catch { throw workshop.abandon(after: error) }
    if let error = LocalFileOperations.discardingFolder(workshop.work, after: nil) { throw error }
    return result
}

private extension RemoteSyncListing {
    /// Listing metadata cannot distinguish two versions of equal length. Without a
    /// server checksum, read the source once during review, retaining only its hash.
    func sourceFingerprint(_ path: String, size: Int64?) async throws -> String {
        try await withSyncScratch { workshop in
            guard try await workshop.producing({
                try await download(from: path, to: workshop.output, conflict: .fail, progress: { _ in })
            }) == .completed else { throw RemoteSyncError.changed }
            try workshop.work.require(workshop.output)
            guard let stamp = try SyncStamp.read(workshop.output, hash: true, requireSingleLink: true),
                  stamp.size == size, let digest = stamp.digest else { throw RemoteSyncError.changed }
            return digest
        }
    }
}

public enum RemoteSyncError: Error, Equatable {
    case disconnected, incompleteListing, invalidProfile, unsafeName, changed
}

/// Never serialize a connection, server address, username, credential or session generation.
public struct RemoteSyncProfile: Codable, Equatable, Sendable {
    public enum Direction: String, Codable, Sendable { case download, upload }
    public let id: UUID
    public var name: String
    public let profileID: String
    public let localPath: String
    public let remotePath: String
    public var direction: Direction
    public var include = ""
    public var exclude = ".DS_Store;.git/;node_modules/"
    public var maximumBytes: Int64?
    public var recursive = true

    public init(name: String, local: URL, profileID: String, remotePath: String, direction: Direction) {
        id = UUID()
        self.name = name
        self.localPath = local.isFileURL && (local.host ?? "").isEmpty ? local.path : ""
        self.profileID = profileID
        self.remotePath = remotePath
        self.direction = direction
    }

    var local: URL { URL(fileURLWithPath: localPath, isDirectory: true) }
    func remote(_ path: String) -> String { (remotePath == "/" ? "/" : remotePath + "/") + path }

    static func validName(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." && !value.contains("/") && !value.contains("\\")
            && value.rangeOfCharacter(from: .controlCharacters) == nil
    }

    static func reserved(_ name: String) -> Bool {
        let folded = name.lowercased()
        return folded == DirectorySync.historyName || DirectorySync.isStagingName(folded)
            || folded.hasPrefix(RemoteSyncDirectory.backupPrefix)
    }

    func validate() throws {
        guard Self.validName(profileID), !profileID.contains("@"), !profileID.contains(":"),
              maximumBytes ?? 0 >= 0,
              [localPath, remotePath].allSatisfy({ path in
                  path == RemotePaneLocationProvider.normalize(path)
                      && path.split(separator: "/").allSatisfy {
                          Self.validName(String($0)) && !Self.reserved(String($0))
                      }
              }), !local.resolvingSymlinksInPath().pathComponents.contains(where: Self.reserved)
        else { throw RemoteSyncError.invalidProfile }
    }

    func validateStorage(_ store: SyncProfileStore) throws {
        let root = local.resolvingSymlinksInPath().path.lowercased() + "/"
        let storage = store.directory.resolvingSymlinksInPath().path.lowercased() + "/"
        guard localPath != "/", !root.hasPrefix(storage), !storage.hasPrefix(root) else { throw SyncFailure.unsafeRoots }
    }
}

extension SyncProfileStore {
    private struct RemoteDocument: Codable {
        var schema = 1
        let profile: RemoteSyncProfile
    }

    // Deliberately disjoint from the suffix enumerated by SyncRunner, watches and schedules.
    private func remoteURL(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString + ".wscommander-remote-sync")
    }

    public func remoteProfiles() throws -> [RemoteSyncProfile] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "wscommander-remote-sync" }
            .map { file in
                let document = try JSONDecoder().decode(RemoteDocument.self, from: Data(contentsOf: file))
                let profile = document.profile
                guard document.schema == 1, file.lastPathComponent == remoteURL(profile.id).lastPathComponent,
                      !profile.name.isEmpty else { throw RemoteSyncError.invalidProfile }
                try profile.validate()
                return profile
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func saveRemote(_ profile: RemoteSyncProfile) throws {
        try profile.validate()
        try profile.validateStorage(self)
        guard !profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw RemoteSyncError.invalidProfile }
        let lock = try acquireLock()
        defer { close(lock) }
        guard try !remoteProfiles().contains(where: { $0.id != profile.id && $0.name == profile.name }),
              try !profiles().contains(where: { $0.name == profile.name }) else { throw RemoteSyncError.invalidProfile }
        try JSONEncoder().encode(RemoteDocument(profile: profile)).write(to: remoteURL(profile.id), options: .atomic)
    }
}

public struct RemoteSyncRow: Sendable {
    public enum Action: Sendable {
        case add, createFolder, replace, identical, keep, unsupported, cannotReplace
    }
    public let path: String
    public let action: Action
    public var selectable: Bool { action == .add || action == .createFolder || action == .replace }
    public var localBytes: Int64? { local?.identity.directory == false ? local?.size : nil }
    public var remoteBytes: Int64? { remote?.transferPayloadSize }
    public let previousName: String?
    let local: SyncStamp?
    let remote: RemoteEntry?
    let digest: RemoteContentDigest?
    let sourceFingerprint: String?
}

public struct RemoteSyncPreview: Sendable {
    public let profile: RemoteSyncProfile
    public let rows: [RemoteSyncRow]
    public let filtered: Int
    let generation: UUID
    let store: SyncProfileStore
    let folders: [String: SyncIdentity]

    public func operation(selecting paths: Set<String>, validationFailure: String,
                          publicationWarning: String = "The server accepted the upload. Check the destination and any previous copy before retrying.") throws -> PaneOperation {
        let selected = rows.filter { paths.contains($0.path) && $0.selectable }
        guard !paths.isEmpty, selected.count == paths.count else { throw RemoteSyncError.invalidProfile }
        let omitted = Set(rows.filter { $0.action == .createFolder && !paths.contains($0.path) }.map(\.path))
        for row in selected {
            let parent = (row.path as NSString).deletingLastPathComponent
            if omitted.contains(parent) { throw SyncFailure.missingParent(row.path) }
        }
        let selection = RemoteSyncSelection(plan: self, items: selected, validationFailure: validationFailure,
                                            publicationWarning: publicationWarning)
        var operation = PaneOperation.copy(selected.map { selection.references($0).source }, to: selection.roots[1])
        operation.remoteSync = selection
        return operation
    }
}

extension RemotePaneLocationProvider {
    func syncSession(_ id: String, generation: UUID) async throws -> any RemoteSyncListing {
        guard let connected = await sessions.connectedProfile(profileID: id), connected.profile == profiles[id],
              let session = try? await sessions.connectedSession(profileID: id, expectedGeneration: generation)
                as? any RemoteSyncListing else { throw RemoteSyncError.disconnected }
        return session
    }

    public func previewSync(_ profile: RemoteSyncProfile, store: SyncProfileStore) async throws -> RemoteSyncPreview {
        try profile.validate()
        try profile.validateStorage(store)
        guard let connected = await sessions.connectedProfile(profileID: profile.profileID) else {
            throw RemoteSyncError.disconnected
        }
        let fs = try await syncSession(profile.profileID, generation: connected.generationID)
        guard ProtectedLocations().refusal(for: profile.localPath) == nil,
              let root = try SyncStamp.read(profile.local), root.identity.directory else { throw SyncFailure.unsafeRoots }
        let include = SyncPatterns(profile.include), exclude = SyncPatterns(profile.exclude)
        let upload = profile.direction == .upload
        var rows: [RemoteSyncRow] = []
        var folders = ["": root.identity]
        var filtered = 0

        func visit(_ prefix: String, local: Bool, remote: Bool, included: Bool) async throws {
            try Task.checkCancellation()
            let folder = prefix.isEmpty ? profile.local : profile.local.appendingPathComponent(prefix)
            let path = prefix.isEmpty ? profile.remotePath : profile.remote(prefix)
            let server = remote ? try await fs.syncListing(path: path) : []
            let names = local ? try FileManager.default.contentsOfDirectory(atPath: folder.path) : []
            let listing = try RemoteSyncDirectory(local: names, remote: server)
            for name in listing.names {
                try Task.checkCancellation()
                let relative = prefix.isEmpty ? name : prefix + "/" + name
                let entry = listing.remote[name]
                let file = folder.appendingPathComponent(name)
                var stamp: SyncStamp?
                var unsupported = entry?.isSymlink == true
                if listing.local.contains(name) {
                    do {
                        guard let value = try SyncStamp.read(file, requireSingleLink: true) else { throw RemoteSyncError.changed }
                        stamp = value
                        if value.identity.device != root.identity.device { unsupported = true }
                    } catch SyncFailure.unsupported { unsupported = true }
                    catch SyncFailure.hardLinkedTarget { unsupported = true }
                }
                let directory = entry?.isDirectory == true || stamp?.identity.directory == true
                if RemoteSyncProfile.reserved(name) || exclude.matches(relative, directory: directory)
                    || max(stamp?.size ?? 0, entry?.transferPayloadSize ?? 0) > (profile.maximumBytes ?? .max) {
                    filtered += 1
                    continue
                }
                let subtree = included || (directory && include.matches(relative, directory: true, explicitFolder: true))
                if !directory && !subtree && !include.matches(relative, directory: false) {
                    filtered += 1
                    continue
                }
                let sourcePresent = upload ? stamp != nil : entry != nil
                let targetPresent = upload ? entry != nil : stamp != nil
                let mismatch = stamp != nil && entry != nil && entry?.isDirectory != stamp?.identity.directory
                var digest: RemoteContentDigest?
                var fingerprint: String?
                let action: RemoteSyncRow.Action
                if unsupported || mismatch || (!directory && entry != nil && entry?.transferPayloadSize == nil) {
                    action = .unsupported
                } else if !sourcePresent {
                    action = .keep
                } else if directory {
                    guard profile.recursive else { filtered += 1; continue }
                    if let stamp { folders[relative] = stamp.identity }
                    let index = rows.count
                    try await visit(relative, local: stamp != nil, remote: entry != nil, included: subtree)
                    if !targetPresent && (subtree || rows.count > index) {
                        rows.insert(.init(path: relative, action: .createFolder, previousName: nil,
                                          local: stamp, remote: entry, digest: nil, sourceFingerprint: nil), at: index)
                    }
                    continue
                } else {
                    if entry != nil { digest = try await fs.contentDigest(of: profile.remote(relative)) }
                    if !upload && digest == nil {
                        fingerprint = try await fs.sourceFingerprint(profile.remote(relative), size: entry?.transferPayloadSize)
                    }
                    if !targetPresent {
                        action = .add
                    } else {
                        let same: Bool
                        if stamp?.size != entry?.transferPayloadSize { same = false }
                        else if let digest { same = try digest.matches(file) }
                        else if let fingerprint { same = try FileChecksums.digest(file, algorithm: .blake3) == fingerprint }
                        else { same = try await fs.content(of: profile.remote(relative), equals: file) }
                        if same { action = .identical }
                        else if !upload { action = .replace }
                        else if connected.profile.protocolKind == .sftp, digest != nil, await fs.canReplaceUploadedFile() {
                            action = .replace
                        } else { action = .cannotReplace }
                    }
                    if upload && (action == .add || action == .replace) {
                        fingerprint = try FileChecksums.digest(file, algorithm: .blake3)
                        guard try SyncStamp.read(file, requireSingleLink: true) == stamp else { throw RemoteSyncError.changed }
                    }
                }
                let backup = action == .replace ? RemoteSyncDirectory.backupName(for: name) : nil
                rows.append(.init(path: relative, action: action, previousName: backup,
                                  local: stamp, remote: entry, digest: digest, sourceFingerprint: fingerprint))
            }
        }
        try await RemoteSyncDirectory.validateRoot(profile.remotePath, fs: fs)
        try await visit("", local: true, remote: true, included: include.patterns.isEmpty)
        try Task.checkCancellation()
        return RemoteSyncPreview(profile: profile, rows: rows, filtered: filtered, generation: connected.generationID,
                                 store: store, folders: folders)
    }
}

struct RemoteSyncDirectory {
    static let backupPrefix = ".wscommander-previous-"
    static func backupName(for name: String) -> String {
        let prefix = backupPrefix + UUID().uuidString
        return prefix.utf8.count + 1 + name.utf8.count <= 255 ? prefix + "-" + name : prefix
    }

    let local: Set<String>
    let remote: [String: RemoteEntry]
    let names: [String]

    init(local: [String], remote: [RemoteEntry]) throws {
        var spelling: [String: String] = [:]
        for name in local + remote.map(\.name) {
            guard RemoteSyncProfile.validName(name) else { throw RemoteSyncError.unsafeName }
            let key = name.folding(options: [.caseInsensitive], locale: nil)
            if let old = spelling[key], !old.utf8.elementsEqual(name.utf8) { throw RemoteSyncError.unsafeName }
            spelling[key] = name
        }
        guard Set(remote.map(\.name)).count == remote.count, Set(local).count == local.count else {
            throw RemoteSyncError.unsafeName
        }
        self.local = Set(local)
        self.remote = Dictionary(uniqueKeysWithValues: remote.map { ($0.name, $0) })
        names = spelling.values.sorted()
    }

    /// Reject traversal through a link, including one in a saved root or a changed ancestor.
    static func validateRoot(_ path: String, fs: any RemoteSyncListing) async throws {
        var parent = "/"
        for part in path.split(separator: "/") {
            let listing = try Self(local: [String(part)], remote: await fs.syncListing(path: parent))
            guard let entry = listing.remote[String(part)], entry.isDirectory, !entry.isSymlink else {
                throw RemoteSyncError.changed
            }
            parent = (parent as NSString).appendingPathComponent(String(part))
        }
    }
}
