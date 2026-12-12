import AppKit
import UserNotifications
import WscommanderCore

enum SyncServices {
    static var store: SyncProfileStore {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return SyncProfileStore(directory: support.appendingPathComponent("Wscommander/Sync", isDirectory: true))
    }

    static func command(_ arguments: [String]) async -> Int32 {
        guard arguments.count == 2 || arguments.count == 4, arguments[0] == "--profile",
              !arguments[1].isEmpty else { return 2 }
        let trigger: SyncTrigger
        if arguments.count == 4 {
            guard arguments[2] == "--scheduled", let token = UUID(uuidString: arguments[3]) else { return 2 }
            trigger = .schedule(token)
        } else { trigger = .command }
        switch await runner.run(name: arguments[1], trigger: trigger) {
        case .success(let count):
            print("wsc sync: completed \(count)")
            return 0
        case .failure(let error):
            fputs("wsc sync: \(error.rawValue)\n", stderr)
            return 1
        }
    }

    static var runner: SyncRunner {
        SyncRunner(store: store) { _ in
            let center = UNUserNotificationCenter.current()
            let content = UNMutableNotificationContent()
            content.title = String(localized: "Automatic sync stopped")
            content.body = String(localized: "Check runs.log and preview the profile in Synchronize Directories.")
            try? await center.add(UNNotificationRequest(identifier: "wscommander.sync.failure", content: content, trigger: nil))
        }
    }

    static func configure(_ store: SyncProfileStore, _ profile: SyncProfile, _ schedule: SyncSchedule,
                          _ debounce: Int?) async throws {
        guard Bundle.main.bundleIdentifier == "io.wsagency.Wscommander",
              let launcher = Bundle.main.resourceURL?.appendingPathComponent("bin/wsc"),
              schedule == .off || FileManager.default.isExecutableFile(atPath: launcher.path) else {
            throw SyncRunError.agent
        }
        let agents = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
        let manager = SyncScheduler(store: store, agents: agents, launcher: launcher) { action in
            let domain = "gui/\(getuid())"
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            switch action {
            case .bootstrap(let file): process.arguments = ["bootstrap", domain, file.path]
            case .bootout(let label): process.arguments = ["bootout", domain + "/" + label]
            }
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationReason == .exit else { throw SyncRunError.agent }
            if case .bootout = action, process.terminationStatus == ESRCH { return }
            guard process.terminationStatus == 0 else { throw SyncRunError.agent }
        }
        try manager.configure(profile, schedule: schedule, debounce: debounce)
        if schedule != .off || debounce != nil {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        }
    }
}

/// One coalescing task per approved profile, including when both trees change.
/// A hint received during a run gets one follow-up scan after another quiet period.
@MainActor
final class SyncWatch {
    let grant: SyncAutomation
    private let run: () async -> Void
    private let delay: (Int) async throws -> Void
    private var sessions: [DirectoryWatchSession] = []
    private var observers: [Task<Void, Never>] = []
    private var pending: Task<Void, Never>?
    private var running: Task<Void, Never>?
    private var dirty = false
    private var stopped = false

    init(grant: SyncAutomation, delay: @escaping (Int) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
         run: @escaping () async -> Void) {
        self.grant = grant
        self.delay = delay
        self.run = run
    }

    func attach() {
        guard !stopped else { return }
        sessions.forEach { $0.stop() }
        observers.forEach { $0.cancel() }
        let watcher = FSEventsDirectoryWatcher(recursive: true)
        sessions = [grant.profile.left, grant.profile.right].compactMap { try? watcher.watch($0) }
        observers = sessions.map { session in
            Task { [weak self] in
                for await _ in session.events {
                    guard !Task.isCancelled else { break }
                    self?.signal()
                }
            }
        }
    }

    func signal() {
        guard !stopped, let seconds = grant.debounce else { return }
        guard running == nil else { dirty = true; return }
        pending?.cancel()
        pending = Task { [weak self, delay] in
            do { try await delay(seconds) } catch { return }
            guard !Task.isCancelled, let self else { return }
            running = Task { [weak self, run] in
                await run()
                guard let self else { return }
                running = nil
                if dirty { dirty = false; signal() }
            }
        }
    }

    func stop() {
        stopped = true
        pending?.cancel()
        running?.cancel()
        observers.forEach { $0.cancel() }
        sessions.forEach { $0.stop() }
    }
}

@MainActor
final class SyncWatchCoordinator {
    private var watches: [UUID: SyncWatch] = [:]

    func reload() {
        let store = SyncServices.store
        let profiles = (try? store.profiles()) ?? []
        let grants = profiles.compactMap { profile -> SyncAutomation? in
            guard let job = try? store.automation(profile.id), job.profile == profile, job.debounce != nil else { return nil }
            return job
        }
        for (id, watch) in watches where !grants.contains(watch.grant) {
            watch.stop()
            watches[id] = nil
        }
        for job in grants where watches[job.profile.id] == nil {
            let watch = SyncWatch(grant: job) {
                _ = await SyncServices.runner.run(name: job.profile.name, trigger: .watch(job.token))
            }
            watches[job.profile.id] = watch
            watch.attach()
        }
    }

    func mounted(_ url: URL) {
        for watch in watches.values where watch.grant.matchesMount(url) {
            watch.attach()
            watch.signal()
        }
    }

    func stop() {
        watches.values.forEach { $0.stop() }
        watches.removeAll()
    }
}
