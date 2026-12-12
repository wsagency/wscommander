import Foundation
import Darwin

public enum SyncMode: String, Codable, CaseIterable, Sendable {
    case updateRight, updateLeft, mirrorRight, mirrorLeft, twoWay, custom
}

public enum SyncMethod: String, Codable, CaseIterable, Sendable {
    case timeAndSize, content, size
}

public enum SyncRecoveryPolicy: String, Codable, CaseIterable, Sendable {
    case versioning, trash, permanent
}

public enum SyncRule: String, Codable, CaseIterable, Sendable {
    case skip, copyRight, copyLeft, removeLeft, removeRight
}

public enum SyncCategory: String, Codable, CaseIterable, Sendable {
    case leftOnly, rightOnly, newerLeft, newerRight, conflict, equal, incompatible, deletedLeft, deletedRight
}

public struct SyncProfile: Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public let left: URL
    public let right: URL
    public var mode: SyncMode = .updateRight
    public var method: SyncMethod = .timeAndSize
    public var recursive = true
    public var tolerance: TimeInterval = 0
    public var include = ""
    public var exclude = ".DS_Store;.git/;node_modules/"
    public var maximumBytes: Int64?
    // A missing value in schema 1 profiles and scheduler grants means versioning.
    private var recovery: SyncRecoveryPolicy?
    public var recoveryPolicy: SyncRecoveryPolicy {
        get { recovery ?? .versioning }
        set { recovery = newValue == .versioning ? nil : newValue }
    }
    public var versionFolder: URL?
    public var maximumVersions: Int?
    public var maximumDays: Int?
    public var rules: [SyncCategory: SyncRule] = [.leftOnly: .copyRight, .rightOnly: .copyLeft,
                                                  .newerLeft: .copyRight, .newerRight: .copyLeft]
    public init(name: String, left: URL, right: URL) {
        id = UUID()
        self.name = name
        self.left = left
        self.right = right
    }

    func validate() throws {
        guard ([left, right] + [versionFolder].compactMap { $0 }).allSatisfy({
            $0.isFileURL && ($0.host ?? "").isEmpty && $0.path.hasPrefix("/") && !$0.path.contains("\0")
        }),
              tolerance.isFinite, tolerance >= 0, maximumBytes ?? 0 >= 0,
              maximumVersions ?? 1 > 0, maximumDays ?? 1 > 0 else { throw SyncFailure.invalidProfile }
    }
}

public enum SyncFailure: Error, Equatable {
    case invalidProfile, unsafeRoots, changed(String), unsupported(String), missingProfile, missingParent(String), busy
    case hardLinkedTarget(String), unsafeHistory, recoveryKept(String)
}

/// Profile documents and their independent, atomically replaced checkpoints live outside both trees.
/// A profile name is a display string, never part of a path.
public struct SyncProfileStore: Sendable {
    public let directory: URL
    public init(directory: URL) { self.directory = directory }

    private struct Document: Codable {
        var schema = 1
        let profile: SyncProfile
        var pins: [SyncRootPin]?
        var versionFolderIdentity: SyncIdentity?
    }

    func url(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString + ".wscommander-sync")
    }

    public func profiles() throws -> [SyncProfile] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "wscommander-sync" }
            .map { file in
                let document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: file))
                guard document.schema == 1, file.lastPathComponent == url(document.profile.id).lastPathComponent
                else { throw SyncFailure.invalidProfile }
                try document.profile.validate()
                return document.profile
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func save(_ profile: SyncProfile) throws {
        try profile.validate()
        guard !profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !overlapsRoots(profile) else { throw SyncFailure.invalidProfile }
        let lock = try acquireLock()
        defer { close(lock) }
        let document = Document(profile: profile, pins: try? SyncRootPin.capture(profile),
                                versionFolderIdentity: try profile.versionFolder.map(SyncHistory.customIdentity))
        try JSONEncoder().encode(document).write(to: url(profile.id), options: .atomic)
    }

    func savedPins(_ profile: SyncProfile) throws -> [SyncRootPin]? {
        let document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: url(profile.id)))
        guard document.schema == 1, document.profile == profile else { throw SyncFailure.invalidProfile }
        return document.pins
    }

    func checkSavedDestinations(_ profile: SyncProfile, roots: [SyncIdentity], history: SyncIdentity?) throws -> SyncStamp? {
        let file = url(profile.id)
        guard let stamp = try SyncStamp.read(file) else { return nil }
        let document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: file))
        guard document.profile.left == profile.left, document.profile.right == profile.right,
              document.pins?.map(\.identity) ?? roots == roots else { throw SyncFailure.unsafeRoots }
        if let history, document.profile.versionFolder?.path == profile.versionFolder?.path,
           document.versionFolderIdentity != history { throw SyncFailure.unsafeHistory }
        return stamp
    }

    func overlapsRoots(_ profile: SyncProfile) -> Bool {
        let paths = ([profile.left, profile.right, directory] + [profile.versionFolder].compactMap { $0 }).map {
            $0.resolvingSymlinksInPath().standardizedFileURL.path.lowercased() + "/"
        }
        return paths.indices.contains { i in paths.indices.contains { j in
            i != j && paths[i].hasPrefix(paths[j])
        } }
    }

    func prepare() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    func checkpointURL(_ profile: SyncProfile) -> URL {
        directory.appendingPathComponent(profile.id.uuidString + ".json")
    }

    func checkpoint(_ profile: SyncProfile) throws -> SyncCheckpoint {
        if profile.mode == .twoWay || profile.maximumVersions != nil || profile.maximumDays != nil {
            guard try profiles().contains(profile) else { throw SyncFailure.missingProfile }
        }
        let file = checkpointURL(profile)
        do {
            let state = try JSONDecoder().decode(SyncCheckpoint.self, from: Data(contentsOf: file))
            guard state.schema == 1, state.id == profile.id else { throw SyncFailure.invalidProfile }
            return state
        } catch CocoaError.fileReadNoSuchFile { return SyncCheckpoint(id: profile.id) }
    }
}

struct SyncCheckpoint: Codable, Sendable {
    var schema = 1
    let id: UUID
    var revision: UUID?
    var roots: [SyncIdentity] = []
    var common: [String: SyncPair] = [:]
    var versions: [SyncVersion] = []
}

struct SyncIdentity: Codable, Hashable, Sendable {
    let device: dev_t
    let inode: ino_t
    let directory: Bool
}

struct SyncStamp: Codable, Equatable, Sendable {
    let identity: SyncIdentity
    let size: Int64
    let modified: Timestamp
    let changed: Timestamp
    var digest: String?

    struct Timestamp: Codable, Equatable, Sendable {
        let seconds: Int
        let nanos: Int
        var time: Double { Double(seconds) + Double(nanos) / 1e9 }
    }

    static func read(_ url: URL, hash: Bool = false, requireSingleLink: Bool = false) throws -> Self? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return nil }
            throw CorePOSIXError(code: errno, path: url.path)
        }
        let kind = info.st_mode & S_IFMT
        guard kind == S_IFREG || kind == S_IFDIR else { throw SyncFailure.unsupported(url.path) }
        let directory = kind == S_IFDIR
        // Renaming a hard link into history would leave its bytes mutable via the other name.
        if requireSingleLink && !directory && info.st_nlink != 1 {
            throw SyncFailure.hardLinkedTarget(url.path)
        }
        var stamp = Self(identity: SyncIdentity(device: info.st_dev, inode: info.st_ino, directory: directory),
                         size: directory ? 0 : info.st_size,
                         modified: .init(seconds: directory ? 0 : info.st_mtimespec.tv_sec,
                                         nanos: directory ? 0 : info.st_mtimespec.tv_nsec),
                         changed: .init(seconds: directory ? 0 : info.st_ctimespec.tv_sec,
                                        nanos: directory ? 0 : info.st_ctimespec.tv_nsec))
        if hash && !directory {
            let digest = try FileChecksums.digest(url, algorithm: .blake3)
            guard try read(url) == stamp else { throw SyncFailure.changed(url.path) }
            stamp.digest = digest
        }
        return stamp
    }

    func equivalent(to other: Self, profile: SyncProfile) -> Bool {
        guard identity.directory == other.identity.directory, size == other.size else { return false }
        if identity.directory { return true }
        switch profile.method {
        case .size: return true
        case .content: return digest != nil && digest == other.digest
        case .timeAndSize: return abs(modified.time - other.modified.time) <= profile.tolerance
        }
    }
}

struct SyncPair: Codable, Equatable, Sendable {
    var left: SyncStamp?
    var right: SyncStamp?
    var isDirectory: Bool { (left ?? right)?.identity.directory == true }
}

struct SyncVersion: Codable, Sendable {
    let folder: String
    let path: String
    let left: Bool
    let date: Date
    let stamp: SyncStamp
    // Older records always belong to the default history under the affected root.
    var customFolder: SyncIdentity?

    /// Only known records are candidates. Never enumerate a version folder to infer ownership.
    static func expired(_ records: [Self], profile: SyncProfile, now: Date) -> [Self] {
        var counts: [String: Int] = [:]
        return records.sorted { $0.date > $1.date }.filter { record in
            let key = (record.left ? "L/" : "R/") + record.path
            counts[key, default: 0] += 1
            let tooOld = profile.maximumDays.map { now.timeIntervalSince(record.date) > Double($0) * 86400 } ?? false
            return counts[key]! > (profile.maximumVersions ?? .max) || tooOld
        }
    }
}
