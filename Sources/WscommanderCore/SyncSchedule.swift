import Foundation
import Darwin

public enum SyncSchedule: Codable, Equatable, Sendable {
    case off
    case interval(minutes: Int)
    case daily(hour: Int, minute: Int)

    func validate() throws {
        switch self {
        case .off: return
        case .interval(let minutes) where (1...1440).contains(minutes): return
        case .daily(let hour, let minute) where (0...23).contains(hour) && (0...59).contains(minute): return
        default: throw SyncRunError.invalidSchedule
        }
    }
}

/// A distinct token on every authorization prevents stale callbacks or a previously
/// loaded launchd job from running an edited or newly re-enabled profile.
public struct SyncAutomation: Codable, Equatable, Sendable {
    let schema: Int
    public let token: UUID
    public let profile: SyncProfile
    let pins: [SyncRootPin]
    public let schedule: SyncSchedule
    public let debounce: Int?
    let launcher: URL

    var label: String { "io.wsagency.Wscommander.sync." + profile.id.uuidString }

    func permits(_ trigger: SyncTrigger) -> Bool {
        switch trigger {
        case .watch(let token): return debounce != nil && token == self.token
        case .schedule(let token): return schedule != .off && token == self.token
        case .command: return false
        }
    }

    public func matchesMount(_ url: URL) -> Bool {
        pins.contains { $0.mount == url.standardizedFileURL.path }
    }

    func propertyList() throws -> [String: Any] {
        try schedule.validate()
        var values: [String: Any] = [
            "Label": label, "ProcessType": "Background",
            "ProgramArguments": [launcher.path, "sync", "--profile", profile.name, "--scheduled", token.uuidString]
        ]
        switch schedule {
        case .off: throw SyncRunError.invalidSchedule
        case .interval(let minutes): values["StartInterval"] = minutes * 60
        case .daily(let hour, let minute): values["StartCalendarInterval"] = ["Hour": hour, "Minute": minute]
        }
        return values
    }
}

extension SyncProfileStore {
    func automationURL(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".automation") }

    public func automation(_ id: UUID) throws -> SyncAutomation? {
        let file = automationURL(id)
        guard try SyncStamp.read(file, requireSingleLink: true) != nil else { return nil }
        let grant = try JSONDecoder().decode(SyncAutomation.self, from: Data(contentsOf: file))
        try grant.schedule.validate()
        guard grant.schema == 1, grant.profile.id == id, grant.pins.count == 2,
              (1...3600).contains(grant.debounce ?? 1), grant.launcher.isFileURL,
              grant.schedule != .off || grant.debounce != nil else { throw SyncRunError.invalidSchedule }
        return grant
    }
}

public enum SyncAgentAction: Equatable, Sendable {
    case bootstrap(URL)
    case bootout(String)
}

/// Only the application supplies launchctl. Tests supply a recorder and private fixtures.
public struct SyncScheduler: Sendable {
    let store: SyncProfileStore
    let agents: URL
    let launcher: URL
    let perform: @Sendable (SyncAgentAction) throws -> Void

    public init(store: SyncProfileStore, agents: URL, launcher: URL,
                perform: @escaping @Sendable (SyncAgentAction) throws -> Void) {
        self.store = store
        self.agents = agents
        self.launcher = launcher
        self.perform = perform
    }

    public func configure(_ profile: SyncProfile, schedule: SyncSchedule, debounce: Int?) throws {
        try schedule.validate()
        guard (1...3600).contains(debounce ?? 1) else { throw SyncRunError.invalidSchedule }
        let lock = try store.acquireLock()
        defer { close(lock) }
        let previous = try store.automation(profile.id)
        let next: SyncAutomation?
        if schedule == .off && debounce == nil {
            next = nil // Disabling must also work with the volume disconnected.
        } else {
            try store.validateRun(profile)
            guard let pins = try store.savedPins(profile),
                  !SyncProfileStore(directory: agents).overlapsRoots(profile),
                  profile.name.rangeOfCharacter(from: .controlCharacters) == nil,
                  launcher.isFileURL, launcher.path.hasPrefix("/") else { throw SyncRunError.invalidSchedule }
            // Prevent feedback chains, including profiles that overlap only in a subtree.
            for other in try store.profiles() where other.id != profile.id {
                guard let active = try store.automation(other.id) else { continue }
                for folder in [active.profile.left, active.profile.right] {
                    guard !SyncProfileStore(directory: folder).overlapsRoots(profile) else { throw SyncFailure.unsafeRoots }
                }
            }
            next = SyncAutomation(schema: 1, token: UUID(), profile: profile, pins: pins,
                                  schedule: schedule, debounce: debounce, launcher: launcher)
        }

        let receipt = store.automationURL(profile.id)
        let oldJob = previous.flatMap { $0.schedule == .off ? nil : $0 }
        let newJob = next.flatMap { $0.schedule == .off ? nil : $0 }
        if oldJob != nil || newJob != nil {
            try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            var info = stat()
            guard lstat(agents.path, &info) == 0, info.st_uid == getuid(),
                  info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o022 == 0 else { throw SyncRunError.privateStorage }
        }
        if let oldJob { try uninstall(oldJob) }
        var installed = false
        do {
            if let newJob { try install(newJob); installed = true }
            if let next { try JSONEncoder().encode(next).write(to: receipt, options: .atomic) }
            else if previous != nil { try FileManager.default.removeItem(at: receipt) }
        } catch {
            if installed, let newJob { try? uninstall(newJob) }
            // Never bootstrap a different executable read back from a saved receipt.
            if let oldJob, oldJob.launcher == launcher { try? install(oldJob) }
            throw error
        }
    }

    private func install(_ job: SyncAutomation) throws {
        let file = agents.appendingPathComponent(job.label + ".plist")
        let data = try PropertyListSerialization.data(fromPropertyList: job.propertyList(), format: .xml, options: 0)
        let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw SyncRunError.agent }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var created = stat()
        guard fstat(fd, &created) == 0 else { throw SyncRunError.agent }
        do {
            try handle.write(contentsOf: data)
            try handle.close()
            try perform(.bootstrap(file))
        } catch {
            if let stamp = try? SyncStamp.read(file, requireSingleLink: true),
               stamp.identity.inode == created.st_ino, stamp.identity.device == created.st_dev {
                try? FileManager.default.removeItem(at: file)
            }
            throw error
        }
    }

    private func uninstall(_ job: SyncAutomation) throws {
        let file = agents.appendingPathComponent(job.label + ".plist")
        let stamp = try SyncStamp.read(file, requireSingleLink: true)
        if let stamp {
            let contents = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil)
            guard !stamp.identity.directory, try (contents as? NSDictionary) == job.propertyList() as NSDictionary else {
                throw SyncRunError.agent
            }
        }
        try perform(.bootout(job.label))
        if let stamp {
            guard try SyncStamp.read(file) == stamp else { throw SyncRunError.agent }
            try FileManager.default.removeItem(at: file)
        }
    }
}
