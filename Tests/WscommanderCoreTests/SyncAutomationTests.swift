import Darwin
import Foundation
import XCTest
@testable import WscommanderCore

final class SyncAutomationTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var left: URL { root.appendingPathComponent("left", isDirectory: true) }
    private var right: URL { root.appendingPathComponent("right", isDirectory: true) }
    private var agents: URL { root.appendingPathComponent("mock agents", isDirectory: true) }
    private var store: SyncProfileStore { .init(directory: root.appendingPathComponent("profiles")) }
    private var profile: SyncProfile!
    private let launcher = URL(fileURLWithPath: "/Fixture App.app/Contents/Resources/bin/wsc")
    private var runner: SyncRunner { SyncRunner(store: store) }
    private var scheduler: SyncScheduler { SyncScheduler(store: store, agents: agents, launcher: launcher) { _ in } }

    override func setUpWithError() throws {
        for folder in [left, right] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        profile = SyncProfile(name: "Private Ž $() ' &", left: left, right: right)
        profile.method = .content
        try store.save(profile)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    func testAddedFilesAndPrivateLog() async throws {
        XCTAssertNil(try store.automation(profile.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: agents.path))
        let file = "secret name"
        try Data("fixture".utf8).write(to: left.appendingPathComponent(file))
        let result = await runner.run(name: profile.name)
        XCTAssertEqual(result, .success(1))
        XCTAssertEqual(try String(contentsOf: right.appendingPathComponent(file)), "fixture")
        let log = store.directory.appendingPathComponent("runs.log")
        let attributes = try FileManager.default.attributesOfItem(atPath: log.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
        let contents = try String(contentsOf: log)
        XCTAssertTrue(contents.contains("completed 1"))
        for secret in [profile.name, root.path, file] { XCTAssertFalse(contents.contains(secret)) }
    }

    func testLogSymlinkRefusesWrites() async throws {
        let target = root.appendingPathComponent("target")
        try Data().write(to: target)
        try FileManager.default.createSymbolicLink(at: store.directory.appendingPathComponent("runs.log"), withDestinationURL: target)
        try Data().write(to: left.appendingPathComponent("new"))
        let result = await runner.run(name: profile.name)
        XCTAssertEqual(result, .failure(.privateStorage))
        XCTAssertTrue(try Data(contentsOf: target).isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: right.path).isEmpty)
    }

    func testRefusesWholePlanForRemovalReplacementAndCustomConflict() async throws {
        try Data().write(to: left.appendingPathComponent("new"))
        let file = right.appendingPathComponent("existing")
        try Data("keep".utf8).write(to: file)
        profile.mode = .mirrorRight
        try store.save(profile)
        let removal = await runner.run(name: profile.name)
        XCTAssertEqual(removal, .failure(.needsReview))
        try Data("different".utf8).write(to: left.appendingPathComponent("existing"))
        let replacement = await runner.run(name: profile.name)
        XCTAssertEqual(replacement, .failure(.needsReview))
        profile.mode = .custom
        profile.tolerance = 3600
        profile.rules[.conflict] = .copyRight
        try store.save(profile)
        let conflict = await runner.run(name: profile.name)
        XCTAssertEqual(conflict, .failure(.needsReview))
        XCTAssertEqual(try String(contentsOf: file), "keep")
        XCTAssertFalse(FileManager.default.fileExists(atPath: right.appendingPathComponent("new").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.checkpointURL(profile).path))
    }

    func testNoManualPolicyCanAuthorizeUnattendedDestruction() async throws {
        profile.mode = .mirrorRight
        let extra = right.appendingPathComponent("extra")
        try Data("keep".utf8).write(to: extra)
        try Data("add".utf8).write(to: left.appendingPathComponent("addition"))
        for policy in SyncRecoveryPolicy.allCases {
            profile.recoveryPolicy = policy
            try store.save(profile)
            try scheduler.configure(profile, schedule: .interval(minutes: 10), debounce: 4)
            let approval = try XCTUnwrap(store.automation(profile.id))
            for trigger in [SyncTrigger.command, .schedule(approval.token), .watch(approval.token)] {
                let result = await runner.run(name: profile.name, trigger: trigger)
                XCTAssertEqual(result, .failure(.needsReview))
            }
            XCTAssertEqual(try String(contentsOf: extra), "keep")
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: right.path), ["extra"])
            try scheduler.configure(profile, schedule: .off, debounce: nil)
        }
        try FileManager.default.removeItem(at: extra)
        let addition = await runner.run(name: profile.name)
        XCTAssertEqual(addition, .success(1))
        try Data("changed".utf8).write(to: left.appendingPathComponent("addition"))
        let replacement = await runner.run(name: profile.name)
        XCTAssertEqual(replacement, .failure(.needsReview))
        XCTAssertEqual(try String(contentsOf: right.appendingPathComponent("addition")), "add")
    }

    func testMissingMountAndReplacedRootBeforeFirstRun() async throws {
        let ghost = SyncProfile(name: "ghost", left: left, right: URL(fileURLWithPath: "/Volumes/Unplugged/Photos"))
        XCTAssertThrowsError(try SyncRootPin.capture(ghost, volumes: [
            MountedVolume(url: URL(fileURLWithPath: "/"), isLocal: true, isBrowsable: true, availableCapacity: nil, networkVolume: nil, networkLabel: nil)
        ]))
        try Data().write(to: left.appendingPathComponent("new"))
        try FileManager.default.moveItem(at: right, to: root.appendingPathComponent("original"))
        try FileManager.default.createDirectory(at: right, withIntermediateDirectories: false)
        let result = await runner.run(name: profile.name)
        XCTAssertEqual(result, .failure(.unavailable))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: right.path).isEmpty)
    }

    func testDuplicateNamesAndConcurrentRunsFailClosed() async throws {
        let lock = try store.acquireLock()
        let result = await runner.run(name: profile.name)
        XCTAssertThrowsError(try store.save(profile))
        close(lock)
        XCTAssertEqual(result, .failure(.busy))
        let duplicate = SyncProfile(name: profile.name, left: left, right: right)
        try store.save(duplicate)
        let ambiguous = await runner.run(name: profile.name)
        XCTAssertEqual(ambiguous, .failure(.changedProfile))
        XCTAssertThrowsError(try scheduler.configure(profile, schedule: .interval(minutes: 5), debounce: nil))
    }

    func testWatchRetriesBusyLockWithoutAnotherHintAndLogsOnlyIdentity() async throws {
        try scheduler.configure(profile, schedule: .off, debounce: 1)
        let job = try XCTUnwrap(store.automation(profile.id))
        let lock = try store.acquireLock()
        let sleeps = RetryRecorder(fd: lock)
        defer { sleeps.release() }
        try Data("fixture".utf8).write(to: left.appendingPathComponent("private-name"))
        let result = await runner.run(name: profile.name, trigger: .watch(job.token)) { seconds in
            sleeps.record(seconds)
            if sleeps.values.count == 7 { sleeps.release() }
            if sleeps.values.count > 7 { throw SyncRunError.failed }
        }
        XCTAssertEqual(sleeps.values, [1, 2, 4, 8, 16, 30, 30])
        XCTAssertEqual(result, .success(1))
        XCTAssertEqual(try String(contentsOf: right.appendingPathComponent("private-name")), "fixture")
        let log = try String(contentsOf: store.directory.appendingPathComponent("runs.log"))
        let busy = log.split(separator: "\n").filter { $0.hasSuffix(" busy") }
        XCTAssertEqual(busy.count, 1)
        XCTAssertTrue(busy.first?.hasSuffix("watch \(profile.id.uuidString) busy") == true)
        for secret in [profile.name, root.path, job.token.uuidString, "private-name"] { XCTAssertFalse(log.contains(secret)) }
    }

    func testCancelledWatchRetryCannotApplyAfterUnlock() async throws {
        try scheduler.configure(profile, schedule: .off, debounce: 1)
        let job = try XCTUnwrap(store.automation(profile.id))
        let lock = try store.acquireLock()
        try Data().write(to: left.appendingPathComponent("pending"))
        let waiting = expectation(description: "Watch reached backoff")
        let run = runner
        let task = Task {
            await run.run(name: job.profile.name, trigger: .watch(job.token)) { _ in
                waiting.fulfill()
                try await Task.sleep(for: .seconds(60))
            }
        }
        await fulfillment(of: [waiting], timeout: 3)
        task.cancel()
        close(lock)
        _ = await task.value
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: right.path).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.checkpointURL(profile).path))
    }

    func testWatchRevalidatesApprovalAfterBackoff() async throws {
        try scheduler.configure(profile, schedule: .off, debounce: 1)
        let job = try XCTUnwrap(store.automation(profile.id))
        let sleeps = RetryRecorder(fd: try store.acquireLock())
        defer { sleeps.release() }
        let manager = scheduler
        try Data().write(to: left.appendingPathComponent("pending"))
        let result = await runner.run(name: job.profile.name, trigger: .watch(job.token)) { _ in
            sleeps.release()
            try manager.configure(job.profile, schedule: .off, debounce: nil)
        }
        XCTAssertEqual(result, .failure(.changedProfile))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: right.path).isEmpty)
    }

    func testRecursiveWatchSeesNestedEditorWriteAndSkipsScratchNames() async throws {
        let nested = left.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        XCTAssertTrue(DirectorySync.isStagingName(".wsc-sync-" + UUID().uuidString))
        XCTAssertFalse(DirectorySync.isStagingName(".wsc-sync-user.txt"))
        let session = try FSEventsDirectoryWatcher(latency: 0.05, recursive: true).watch(left)
        defer { session.stop() }
        let file = nested.appendingPathComponent("editor.txt")
        try TextDocumentFile.write(Data("fixture".utf8), to: file)
        let observed = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await _ in session.events { return true }
                return false
            }
            group.addTask { try? await Task.sleep(for: .seconds(5)); return false }
            let first = await group.next()
            group.cancelAll()
            return first
        }
        XCTAssertEqual(observed, true)
    }

    private final class RetryRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var descriptor: Int32
        private var intervals: [Int] = []
        init(fd: Int32) { descriptor = fd }
        func record(_ seconds: Int) { lock.withLock { intervals.append(seconds) } }
        var values: [Int] { lock.withLock { intervals } }
        func release() {
            lock.withLock {
                if descriptor >= 0 { close(descriptor); descriptor = -1 }
            }
        }
    }

    func testCalendarIntervalUpdateAndRemovalWithMockLaunchd() throws {
        let calls = Recorder()
        let manager = SyncScheduler(store: store, agents: agents, launcher: launcher) { calls.record($0) }
        try manager.configure(profile, schedule: .daily(hour: 23, minute: 5), debounce: 4)
        let grant = try XCTUnwrap(store.automation(profile.id))
        let file = agents.appendingPathComponent(grant.label + ".plist")
        XCTAssertEqual(calls.actions, [.bootstrap(file)])
        func plist() throws -> [String: Any] {
            try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any])
        }
        let daily = try plist()
        XCTAssertEqual(daily["StartCalendarInterval"] as? [String: Int], ["Hour": 23, "Minute": 5])
        XCTAssertEqual(daily["ProgramArguments"] as? [String], [launcher.path, "sync", "--profile", profile.name, "--scheduled", grant.token.uuidString])
        XCTAssertNil(daily["RunAtLoad"])
        XCTAssertNil(daily["StartInterval"])
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        try manager.configure(profile, schedule: .interval(minutes: 5), debounce: nil)
        let interval = try plist()
        XCTAssertEqual(interval["StartInterval"] as? Int, 300)
        XCTAssertNil(interval["StartCalendarInterval"])
        try manager.configure(profile, schedule: .off, debounce: nil)
        XCTAssertEqual(calls.actions, [.bootstrap(file), .bootout(grant.label), .bootstrap(file), .bootout(grant.label)])
        XCTAssertNil(try store.automation(profile.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testInvalidScheduleOverlapAndBootstrapFailure() throws {
        for schedule in [SyncSchedule.interval(minutes: 0), .interval(minutes: .max), .daily(hour: 24, minute: 0), .daily(hour: 8, minute: -1)] {
            XCTAssertThrowsError(try scheduler.configure(profile, schedule: schedule, debounce: nil))
        }
        XCTAssertThrowsError(try scheduler.configure(profile, schedule: .off, debounce: 0))
        let failed = SyncScheduler(store: store, agents: agents, launcher: launcher) { _ in throw SyncRunError.agent }
        XCTAssertThrowsError(try failed.configure(profile, schedule: .interval(minutes: 15), debounce: nil))
        XCTAssertNil(try store.automation(profile.id))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: agents.path).isEmpty)
        try scheduler.configure(profile, schedule: .off, debounce: 3)
        let overlap = SyncProfile(name: "reverse", left: right, right: left)
        try store.save(overlap)
        XCTAssertThrowsError(try scheduler.configure(overlap, schedule: .off, debounce: 1))
    }

    func testWatchOnlyDoesNotInvokeLaunchdAndRejectsStaleApprovals() async throws {
        let manager = SyncScheduler(store: store, agents: agents, launcher: launcher) { _ in XCTFail("No launchd for a watch") }
        try manager.configure(profile, schedule: .off, debounce: 5)
        let grant = try XCTUnwrap(store.automation(profile.id))
        XCTAssertFalse(grant.matchesMount(root.appendingPathComponent("unrelated")))
        XCTAssertTrue(grant.matchesMount(URL(fileURLWithPath: grant.pins[0].mount)))
        let failure = expectation(description: "Failure notice")
        let notifying = SyncRunner(store: store) { reason in
            XCTAssertEqual(reason, .changedProfile)
            failure.fulfill()
        }
        let wrongKind = await notifying.run(name: profile.name, trigger: .schedule(grant.token))
        XCTAssertEqual(wrongKind, .failure(.changedProfile))
        await fulfillment(of: [failure], timeout: 1)
        try Data().write(to: left.appendingPathComponent("new"))
        try manager.configure(profile, schedule: .off, debounce: 2)
        let stale = await runner.run(name: profile.name, trigger: .watch(grant.token))
        XCTAssertEqual(stale, .failure(.changedProfile))
        let updated = try XCTUnwrap(store.automation(profile.id))
        profile.exclude = "*.tmp"
        try store.save(profile)
        let changed = await runner.run(name: profile.name, trigger: .watch(updated.token))
        XCTAssertEqual(changed, .failure(.changedProfile))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: right.path).isEmpty)
        try manager.configure(profile, schedule: .off, debounce: nil)
        let disabled = await runner.run(name: profile.name, trigger: .watch(updated.token))
        XCTAssertEqual(disabled, .failure(.changedProfile))
    }

    func testApprovedScheduledAndWatchRunsReuseThePlanner() async throws {
        profile.include = "*.txt"
        try store.save(profile)
        try scheduler.configure(profile, schedule: .interval(minutes: 15), debounce: 4)
        let grant = try XCTUnwrap(store.automation(profile.id))
        try Data().write(to: left.appendingPathComponent("first.txt"))
        try Data().write(to: left.appendingPathComponent("excluded.bin"))
        let scheduled = await runner.run(name: profile.name, trigger: .schedule(grant.token))
        XCTAssertEqual(scheduled, .success(1))
        try Data().write(to: left.appendingPathComponent("second.txt"))
        let watched = await runner.run(name: profile.name, trigger: .watch(grant.token))
        XCTAssertEqual(watched, .success(1))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: right.path).sorted(), ["first.txt", "second.txt"])
        let repeatRun = await runner.run(name: profile.name, trigger: .watch(grant.token))
        XCTAssertEqual(repeatRun, .success(0))
    }

    func testFailedUpdateRestoresPreviousCalendarAndApproval() throws {
        try scheduler.configure(profile, schedule: .daily(hour: 8, minute: 5), debounce: 5)
        let grant = try XCTUnwrap(store.automation(profile.id))
        let file = agents.appendingPathComponent(grant.label + ".plist")
        let prior = try Data(contentsOf: file)
        let manager = SyncScheduler(store: store, agents: agents, launcher: launcher) { action in
            if case .bootstrap(let url) = action, try Data(contentsOf: url) != prior { throw SyncRunError.agent }
        }
        XCTAssertThrowsError(try manager.configure(profile, schedule: .interval(minutes: 10), debounce: nil))
        XCTAssertEqual(try store.automation(profile.id), grant)
        XCTAssertEqual(try Data(contentsOf: file), prior)
    }

    func testBuiltHeadlessCommandUsesDisposableHome() throws {
        let wsc = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
            .appendingPathComponent("WS Commander.app/Contents/Resources/bin/wsc")
        guard FileManager.default.isExecutableFile(atPath: wsc.path) else {
            throw XCTSkip("Build the app bundle to run the process fixture")
        }
        let home = root.appendingPathComponent("home", isDirectory: true)
        let fixture = SyncProfileStore(directory: home.appendingPathComponent("Library/Application Support/Wscommander/Sync"))
        var isolated = profile!
        isolated.name = UUID().uuidString + " fixture"
        try fixture.save(isolated)
        try Data("headless".utf8).write(to: left.appendingPathComponent("added"))
        let process = Process()
        process.environment = ["HOME": home.path, "CFFIXED_USER_HOME": home.path, "PATH": "/usr/bin:/bin", "TMPDIR": root.path]
        process.executableURL = wsc
        process.arguments = ["sync", "--profile", isolated.name]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let finished = expectation(description: "CLI exits without a workspace")
        process.terminationHandler = { _ in finished.fulfill() }
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        guard XCTWaiter.wait(for: [finished], timeout: 15) == .completed else { return XCTFail("CLI did not exit") }
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(try String(contentsOf: right.appendingPathComponent("added")), "headless")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.directory.appendingPathComponent("runs.log").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.directory.deletingLastPathComponent().appendingPathComponent("workspace.json").path))
    }

    func testStaleCheckpointAndUnexpectedPlistCannotBeApplied() async throws {
        try scheduler.configure(profile, schedule: .daily(hour: 1, minute: 5), debounce: nil)
        let job = try XCTUnwrap(store.automation(profile.id))
        let file = agents.appendingPathComponent(job.label + ".plist")
        let foreign = try PropertyListSerialization.data(fromPropertyList: ["Label": "fixture"], format: .xml, options: 0)
        try foreign.write(to: file)
        XCTAssertThrowsError(try scheduler.configure(profile, schedule: .off, debounce: nil))
        XCTAssertEqual(try Data(contentsOf: file), foreign)
        try Data(#"{"schema":999}"#.utf8).write(to: store.checkpointURL(profile))
        try Data().write(to: left.appendingPathComponent("new"))
        let result = await runner.run(name: profile.name, trigger: .schedule(job.token))
        XCTAssertEqual(result, .failure(.failed))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: right.path).isEmpty)
    }

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [SyncAgentAction] = []
        func record(_ action: SyncAgentAction) { lock.withLock { values.append(action) } }
        var actions: [SyncAgentAction] { lock.withLock { values } }
    }
}
