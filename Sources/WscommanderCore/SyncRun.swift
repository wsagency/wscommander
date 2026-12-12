import Darwin
import Foundation

/// A path under /Volumes can be an ordinary local folder while a share is offline.
/// Bind even the first headless run to the directories present at Save, independently
/// of the two-way checkpoint. Older profiles remain usable interactively.
struct SyncRootPin: Codable, Equatable, Sendable {
    let identity: SyncIdentity
    let mount: String
    let volume: String?
    let server: String?

    static func capture(_ profile: SyncProfile, volumes: [MountedVolume] = NetworkVolumeMounter.mountedVolumes()) throws -> [Self] {
        try [profile.left, profile.right].map { root in
            let resolved = root.resolvingSymlinksInPath().standardizedFileURL
            guard let mounted = MountedVolume.containing(resolved, among: volumes),
                  !resolved.path.hasPrefix("/Volumes/") || mounted.url.path.hasPrefix("/Volumes/"),
                  let stamp = try SyncStamp.read(root), stamp.identity.directory else { throw SyncFailure.unsafeRoots }
            let uuid = try resolved.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
            return Self(identity: stamp.identity, mount: mounted.url.path, volume: uuid, server: mounted.serverHost)
        }
    }
}

public enum SyncTrigger: Sendable, Equatable {
    case command
    case schedule(UUID)
    case watch(UUID)

    var kind: String {
        switch self {
        case .command: return "command"
        case .schedule: return "schedule"
        case .watch: return "watch"
        }
    }
}

public enum SyncRunError: String, Error, Sendable {
    case needsReview, unavailable, changedProfile, invalidSchedule, privateStorage, agent, busy, failed
}

extension SyncProfileStore {
    func acquireLock() throws -> Int32 {
        try prepare()
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw SyncRunError.privateStorage }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); throw SyncFailure.busy }
        return fd
    }

    func uniqueProfile(_ name: String) throws -> SyncProfile {
        let matches = try profiles().filter { $0.name == name }
        guard matches.count == 1, let profile = matches.first, !name.isEmpty else { throw SyncRunError.changedProfile }
        return profile
    }

    func validateRun(_ profile: SyncProfile) throws {
        guard try uniqueProfile(profile.name) == profile, !overlapsRoots(profile),
              let pins = try savedPins(profile), pins == (try SyncRootPin.capture(profile)) else {
            throw SyncRunError.unavailable
        }
    }
}

/// No path, profile name, or underlying error text goes to stdout, the log or a notification.
public struct SyncRunner: Sendable {
    public let store: SyncProfileStore
    private let notify: @Sendable (SyncRunError) async -> Void

    public init(store: SyncProfileStore, notify: @escaping @Sendable (SyncRunError) async -> Void = { _ in }) {
        self.store = store
        self.notify = notify
    }

    public func run(name: String, trigger: SyncTrigger = .command) async -> Result<Int, SyncRunError> {
        await run(name: name, trigger: trigger, retryDelay: { try await Task.sleep(for: .seconds($0)) })
    }

    /// Keep a watch hint alive while another sync holds the store. A single busy
    /// record describes this wait. Never hold a descriptor across the backoff.
    private func lockForRun(name: String, trigger: SyncTrigger,
                            retryDelay: @Sendable (Int) async throws -> Void) async throws -> Int32 {
        var seconds = 1
        while true {
            try Task.checkCancellation()
            do { return try store.acquireLock() }
            catch SyncFailure.busy {
                guard case .watch = trigger else { throw SyncFailure.busy }
                // Read-only lookup while contended. Authorize again under the lock before scanning.
                let profile = try store.uniqueProfile(name)
                guard let job = try store.automation(profile.id), job.profile == profile,
                      job.permits(trigger) else { throw SyncRunError.changedProfile }
                if seconds == 1 { try log(trigger, profile.id, "busy") }
                try await retryDelay(seconds)
                seconds = min(30, seconds * 2)
            }
        }
    }

    func run(name: String, trigger: SyncTrigger,
             retryDelay: @Sendable (Int) async throws -> Void) async -> Result<Int, SyncRunError> {
        var id: UUID?
        let result: Result<Int, SyncRunError>
        do {
            let lock = try await lockForRun(name: name, trigger: trigger, retryDelay: retryDelay)
            defer { close(lock) }
            try Task.checkCancellation()
            let profile = try store.uniqueProfile(name)
            id = profile.id
            try log(trigger, id, "started")
            func authorize() throws {
                try store.validateRun(profile)
                if trigger != .command {
                    guard let grant = try store.automation(profile.id), grant.profile == profile,
                          grant.pins == (try store.savedPins(profile)), grant.permits(trigger) else { throw SyncRunError.changedProfile }
                }
            }
            let files = [store.url(profile.id), store.automationURL(profile.id), store.checkpointURL(profile)]
            let originals = try files.map { try SyncStamp.read($0) }
            try authorize()
            let engine = DirectorySync()
            let plan = try engine.preview(profile, store: store)
            guard plan.rows.allSatisfy({ row in
                !row.replacesOrRemoves && !DirectorySync.isStagingName((row.path as NSString).lastPathComponent)
                    && row.category != .conflict && row.category != .incompatible
                    && row.category != .deletedLeft && row.category != .deletedRight && row.renamedFrom == nil
            }) else { throw SyncRunError.needsReview }
            try authorize()
            // Check the saved documents again before each commit. Normal saves and
            // scheduler edits use the same lock. Also reject out-of-band edits.
            let count = try await engine.applyLocked(plan, selecting: Set(plan.rows.map(\.path)), prune: false, additionsOnly: true) {
                guard try files.map({ try SyncStamp.read($0) }) == originals else { throw SyncRunError.changedProfile }
            }
            try log(trigger, id, "completed \(count)")
            return .success(count)
        } catch let error as SyncRunError { result = .failure(error) }
        catch is CancellationError { return .failure(.failed) }
        catch SyncFailure.busy {
            id = try? store.uniqueProfile(name).id
            result = .failure(.busy)
        }
        catch SyncFailure.unsafeRoots { result = .failure(.unavailable) }
        catch { result = .failure(.failed) }
        if case .failure(let failure) = result {
            try? log(trigger, id, failure.rawValue)
            if trigger != .command && !Task.isCancelled { await notify(failure) }
        }
        return result
    }

    private func log(_ trigger: SyncTrigger, _ id: UUID?, _ outcome: String) throws {
        let directory = open(store.directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw SyncRunError.privateStorage }
        defer { close(directory) }
        var info = stat()
        guard fstat(directory, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
            throw SyncRunError.privateStorage
        }
        let fd = openat(directory, "runs.log", O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw SyncRunError.privateStorage }
        defer { close(fd) }
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0 else { throw SyncRunError.privateStorage }
        let line = "\(Date().ISO8601Format()) \(trigger.kind) \(id?.uuidString ?? "-") \(outcome)\n"
        guard line.withCString({ write(fd, $0, line.utf8.count) }) == line.utf8.count else {
            throw SyncRunError.privateStorage
        }
    }
}
