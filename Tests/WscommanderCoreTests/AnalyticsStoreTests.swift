import Foundation
import XCTest
@testable import WscommanderCore

final class AnalyticsStoreTests: XCTestCase {
    func testDefaultsDisablePersistenceAndReset() throws {
        let url = try AutomationFixture(self).root.appendingPathComponent("analytics.json")
        let store = AnalyticsStore(url: url, isEnabled: false)
        XCTAssertTrue(GeneralSettings().analyticsEnabled)
        store.record(.launches)
        try store.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        store.isEnabled = true
        store.record(.launches)
        store.recordCommand(CommandID("file.edit"))
        store.recordCommand(CommandID("/private/notes.txt"))
        try store.flush()
        let original = try Data(contentsOf: url)
        store.isEnabled = false
        store.record(.launches)
        store.recordRuntime(from: Date().addingTimeInterval(-15), to: Date(), active: true)
        try store.flush()
        XCTAssertEqual(try Data(contentsOf: url), original)
        let reopened = AnalyticsStore(url: url)
        XCTAssertEqual(reopened.report(.today)[.launches], 1)
        XCTAssertEqual(reopened.report(.today).commands, ["file.edit": 1])
        try reopened.reset()
        try reopened.flush()
        XCTAssertTrue(reopened.report(.all).counters.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testOldSettingsMigrateAndOptOutSurvivesRelaunch() throws {
        let url = try AutomationFixture(self).root.appendingPathComponent("settings.json")
        let settings = SettingsStore(url: url)
        try settings.save(.default)
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var document = try XCTUnwrap(root["settings"] as? [String: Any])
        var general = try XCTUnwrap(document["general"] as? [String: Any])
        general.removeValue(forKey: "analyticsEnabled")
        general.removeValue(forKey: "analyticsRetention")
        document["general"] = general
        root["settings"] = document
        try JSONSerialization.data(withJSONObject: root).write(to: url)
        var value = try settings.loadOrBackup().settings
        XCTAssertTrue(value.general.analyticsEnabled)
        XCTAssertEqual(value.general.analyticsRetention, .quarter)
        value.general.analyticsEnabled = false
        value.general.analyticsRetention = .forever
        try settings.save(value)
        XCTAssertEqual(try settings.loadOrBackup().settings.general, value.general)
    }

    func testRecordingBoundaryRejectsOldJobsAndCapsRecentCalls() throws {
        let store = AnalyticsStore(url: try AutomationFixture(self).root.appendingPathComponent("analytics.json"))
        let oldJob = try XCTUnwrap(TransferMeasurement(store))
        store.isEnabled = false
        XCTAssertNil(TransferMeasurement(store))
        store.isEnabled = true
        oldJob.cancel()
        let next = try XCTUnwrap(TransferMeasurement(store))
        try store.reset()
        next.cancel()
        let session = UUID()
        for i in 1...100 {
            store.recordCall(.init(time: Date(), session: session, client: .other, tool: "get_state",
                                   outcome: i == 100 ? .timeout : .success, milliseconds: Double(i)),
                             method: .appState, inspected: 0)
        }
        let report = store.report(.all)
        XCTAssertEqual(report[.jobs], 0)
        XCTAssertEqual(report[.timeouts], 1)
        XCTAssertEqual(report[.calls], 100)
        XCTAssertEqual(report.recent.count, 50)
        XCTAssertEqual(report.recent.first?.milliseconds, 100)
        XCTAssertEqual(report.latencyMS.percentile(0.95), 95)
    }

    func testCalendarWindowsAndRetentionSplitRuntimeAtMidnight() throws {
        let url = try AutomationFixture(self).root.appendingPathComponent("analytics.json")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let today = calendar.startOfDay(for: Date())
        let store = AnalyticsStore(url: url, retention: .forever, calendar: calendar, now: { today })
        store.recordRuntime(from: today - 10, to: today + 20, active: true)
        store.recordRuntime(from: today + 20, to: today + 30, active: false)
        for days in [6, 7, 29, 30, 90, 365] {
            let start = today - Double(days * 86400)
            store.recordRuntime(from: start, to: start + 5, active: true)
        }
        XCTAssertEqual(store.report(.today).uptimeSeconds, 30)
        XCTAssertEqual(store.report(.today).activeSeconds, 20)
        XCTAssertEqual(store.report(.week)[.activeDays], 3)
        XCTAssertEqual(store.report(.month)[.activeDays], 5)
        XCTAssertEqual(store.report(.all)[.activeDays], 8)
        store.configure(enabled: true, retention: .month)
        try store.flush()
        let reopened = AnalyticsStore(url: url, retention: .forever, calendar: calendar, now: { today })
        XCTAssertEqual(reopened.report(.all)[.activeDays], 5)
    }

    func testVolumeRollupsPercentilesAndPrivateExports() throws {
        let url = try AutomationFixture(self).root.appendingPathComponent("analytics.json")
        let store = AnalyticsStore(url: url)
        for n in 1...20 {
            store.recordTransfer(.init(operation: .copy, route: .sftpWrite,
                endpoints: [.init(kind: "SFTP", name: "secret.example")], items: 1,
                bytes: Int64(n * 1_000_000), seconds: 1, wait: Double(n), agent: true))
        }
        let report = store.report(.all)
        XCTAssertEqual(report.throughput.average, 10.5)
        XCTAssertEqual(report.throughput.peak, 20)
        XCTAssertEqual(report.throughput.percentile(0.5), 10.5)
        XCTAssertEqual(report.throughput.percentile(0.95), 19)
        XCTAssertEqual(report.waitSeconds.peak, 20)
        XCTAssertEqual(report.routes["sftpWrite"]?.items, 20)
        XCTAssertEqual(report.endpoints.count, 1)
        XCTAssertEqual(report.endpoints.values.first?.bytes, 210_000_000)
        XCTAssertEqual(report[.agentCopyBytes], 210_000_000)
        try store.flush()
        let json = try report.json()
        let export = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
        let rates = try XCTUnwrap(export["throughput"] as? [String: Double])
        XCTAssertEqual(rates["average"], 10.5)
        XCTAssertEqual(rates["p50"], 10.5)
        XCTAssertEqual(rates["p95"], 19)
        XCTAssertNil(rates["bins"])
        XCTAssertEqual(AnalyticsStore(url: url).report(.all).throughput.percentile(0.95), 19)
        XCTAssertTrue(String(decoding: report.csv(), as: UTF8.self).contains("operation,copy,bytes,210000000"))
        for data in [json, report.csv(), try Data(contentsOf: url)] {
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("secret.example"))
        }
    }

    func testBackendRoutesUsePrivateStableIDsUntilReset() throws {
        let store = AnalyticsStore(url: try AutomationFixture(self).root.appendingPathComponent("analytics.json"))
        let local = URL(fileURLWithPath: "/tmp/private.txt")
        let disk = URL(fileURLWithPath: "/Volumes/PrivateDisk")
        let share = URL(fileURLWithPath: "/Volumes/PrivateShare")
        let network = NetworkVolumeInfo(name: "PrivateShare", url: share,
                                        serverURL: URL(string: "smb://user@secret.example/PrivateShare"), protocolName: "SMB")
        let mounts = [MountedVolume(url: disk, isLocal: true, isBrowsable: true, availableCapacity: nil,
                                    networkVolume: nil, networkLabel: nil),
                      MountedVolume(url: share, isLocal: false, isBrowsable: true, availableCapacity: nil,
                                    networkVolume: network, networkLabel: nil)]
        func check(_ source: PaneEntryReference, _ destination: PaneLocation, _ route: AnalyticsRoute) {
            var sample = AnalyticsTransfer(operation: .copy, items: 1, bytes: 42, seconds: 1)
            sample.classify(source: source, destination: destination, direct: route == .direct, mounts: mounts) { id in
                RemoteConnectionProfile(host: "secret.example", username: "private-name", protocolKind: id == "ssh" ? .sftp : .ftp)
            }
            XCTAssertEqual(sample.route, route)
            store.recordTransfer(sample)
        }
        check(.local(disk.appendingPathComponent("private.txt")), .local(local), .external)
        check(.local(share), .local(local), .smbRead)
        check(.local(local), .local(share), .smbWrite)
        check(.local(share), .local(share), .smbBoth)
        check(.local(share), .local(share), .direct)
        check(.remote(profileID: "ssh", path: "/private"), .local(local), .sftpRead)
        check(.local(local), .remote(profileID: "ssh", path: "/private"), .sftpWrite)
        check(.remote(profileID: "ftp", path: "/private"), .local(local), .ftpRead)
        check(.local(local), .remote(profileID: "ftp", path: "/private"), .ftpWrite)
        let report = store.report(.all)
        XCTAssertEqual(report.endpoints.count, 4)
        XCTAssertEqual(report.endpoints.first { $0.key.hasPrefix("SMB-") }?.value.bytes, 168)
        let exported = String(decoding: try report.json(), as: UTF8.self).lowercased()
        XCTAssertFalse(exported.contains("private"))
        XCTAssertFalse(exported.contains("secret.example"))
        try store.reset()
        check(.local(share), .local(local), .smbRead)
        XCTAssertTrue(Set(report.endpoints.keys).isDisjoint(with: store.report(.all).endpoints.keys))
    }

    func testDispatcherCountsOnlyToolsAndRedactsInputs() async throws {
        let fixture = try AutomationFixture(self)
        let store = AnalyticsStore(url: fixture.root.appendingPathComponent("analytics.json"))
        let host = FakeAutomationHost()
        let dispatcher = AutomationDispatcher(host: host, permissions: { .init(mutations: true) },
                                              analytics: store, homeDirectory: fixture.root.path)
        defer { dispatcher.shutdown() }
        let session = AutomationSession(dispatcher: dispatcher, processID: 99)
        func call(_ method: AutomationMethod, _ params: JSONValue) async {
            _ = await dispatcher.perform(.init(id: .int(1), method: method.rawValue, params: params), session: session)
        }
        await call(.hello, ["client": ["name": "Codex"]])
        await call(.fileReadText, ["path": AutomationFixture.local(fixture.file)])
        await call(.hello, ["client": ["name": "ftp://user:password@secret.example"]])
        await call(.commandRun, ["id": "file.copy"])
        await call(.operationDelete, ["paths": [AutomationFixture.local(fixture.root)]])
        let report = store.report(.today)
        XCTAssertEqual(report[.calls], 3)
        XCTAssertEqual(report[.commandBlocks], 1)
        XCTAssertEqual(report[.protectedBlocks], 1)
        XCTAssertEqual(report[.inspected], 1)
        XCTAssertEqual(report.clients, ["codex": 1, "other": 2])
        XCTAssertEqual(report.tools["read_text_file"], 1)
        XCTAssertEqual(report.latencyMS.count, 3)
        XCTAssertEqual(Set(report.recent.map(\.session)).count, 1)
        try store.flush()
        let file = try Data(contentsOf: fixture.root.appendingPathComponent("analytics.json"))
        for data in [file, try report.json(), report.csv()] {
            for forbidden in ["secret.example", "password", fixture.root.path, "a.txt", "alpha"] {
                XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(forbidden))
            }
        }
        store.isEnabled = false
        await call(.appState, [:])
        XCTAssertEqual(store.report(.today)[.calls], 3)
    }

    func testStreamVerificationMoveDeleteAndSync() async throws {
        let fixture = try AutomationFixture(self)
        let store = AnalyticsStore(url: fixture.root.appendingPathComponent("analytics.json"))
        let queue = PaneOperationQueue(executor: .init(remote: .init(profiles: [])), analytics: store)
        let target = fixture.right.appendingPathComponent("a.txt")
        let copy = PaneOperation.copy([.local(fixture.file)], to: .local(fixture.right))
            .withSettings(.init(verifyCopiesWithChecksum: true, cloneEnabled: false))
        for operation in [copy, .move([.local(target)], to: .local(fixture.right), named: "moved.txt"),
                          .delete([.local(fixture.right.appendingPathComponent("moved.txt"))])] {
            let id = await queue.enqueue(operation)
            await queue.waitUntilFinished(id)
        }
        let sync = DirectorySync()
        let comparison = try sync.compare(left: fixture.left, right: fixture.right, includePattern: "a.txt")
        let plan = sync.plan(comparisons: comparison.comparisons, leftRoot: fixture.left, rightRoot: fixture.right,
                             direction: .leftToRight)
        let result = await sync.execute(plan, analytics: store)
        XCTAssertEqual(result.outcomes.map(\.outcome), [.completed])
        XCTAssertEqual(try Data(contentsOf: target), try Data(contentsOf: fixture.file))
        let report = store.report(.all)
        XCTAssertEqual(report[.checksums], 1)
        XCTAssertGreaterThanOrEqual(report.routes["stream"]?.bytes ?? 0, 11)
        for key in ["copy", "move", "delete", "sync"] {
            XCTAssertEqual(report.operations[key]?.bytes, 11, key)
        }
        XCTAssertEqual(report[.agentCopyBytes], 0)
    }

    func testAgentPackAndExtractUseLogicalBytes() async throws {
        let fixture = try AutomationFixture(self)
        let store = AnalyticsStore(url: fixture.root.appendingPathComponent("analytics.json"))
        let queue = PaneOperationQueue(executor: .init(remote: .init(profiles: [])), analytics: store)
        let archive = fixture.right.appendingPathComponent("sample.zip")
        let pack = PaneOperation.pack([.local(fixture.file)], named: "sample", into: .local(fixture.right))
        let extract = PaneOperation.extract([.archive(archiveURL: archive, path: "")], to: .local(fixture.right))
        for operation in [pack, extract] {
            let id = await queue.enqueue(operation, id: UUID(), mayStart: { true })
            await queue.waitUntilFinished(id)
        }
        let report = store.report(.all)
        XCTAssertEqual(report.operations["pack"]?.bytes, 11)
        XCTAssertEqual(report.operations["extract"]?.bytes, 11)
        XCTAssertEqual(report[.agentArchiveBytes], 22)
        XCTAssertEqual(report[.errors], 0)
    }

    func testQueueCompletionCountsActualResultsOnce() async throws {
        let fixture = try AutomationFixture(self)
        let store = AnalyticsStore(url: fixture.root.appendingPathComponent("analytics.json"))
        let queue = PaneOperationQueue(executor: .init(remote: .init(profiles: [])), analytics: store)
        let copy = PaneOperation.copy([.local(fixture.file)], to: .local(fixture.right))
        let id = await queue.enqueue(copy, id: UUID(), mayStart: { true })
        await queue.waitUntilFinished(id)
        let skipped = await queue.enqueue(PaneOperation.copy([.local(fixture.file)], to: .local(fixture.right)).withConflictPolicy(.skip))
        await queue.waitUntilFinished(skipped)
        _ = await queue.enqueue(copy, id: UUID(), mayStart: { false })
        _ = await queue.snapshot()
        _ = await queue.snapshot()
        let report = store.report(.today)
        XCTAssertEqual(report[.jobs], 3)
        XCTAssertEqual(report[.cancellations], 1)
        XCTAssertEqual(report[.skip], 1)
        XCTAssertEqual(report.operations["copy"]?.items, 1)
        XCTAssertEqual(report.operations["copy"]?.bytes, 11)
        XCTAssertEqual(report[.agentCopyBytes], 11)
    }
}

extension AnalyticsStoreTests {
    func testStorageRejectsUnrelatedRegularFile() throws {
        let other = try AutomationFixture(self).root.appendingPathComponent("other.json")
        let sentinel = Data("preserve".utf8)
        try sentinel.write(to: other)
        let file = AnalyticsFile(url: other)
        XCTAssertThrowsError(try file.read())
        XCTAssertThrowsError(try file.write(Data()))
        XCTAssertThrowsError(try file.reset())
        XCTAssertEqual(try Data(contentsOf: other), sentinel)
    }

    func testPersistenceRefusesSymlinkedDirectoryAndUnexpectedFileTypes() throws {
        let fixture = try AutomationFixture(self)
        let fm = FileManager.default
        let folder = fixture.root.appendingPathComponent("Analytics", isDirectory: true)
        let url = folder.appendingPathComponent("analytics.json")
        let unrelated = fixture.right.appendingPathComponent("analytics.json")
        let original = AnalyticsStore(url: unrelated)
        original.record(.launches)
        try original.flush()
        let sentinel = try Data(contentsOf: unrelated)
        try fm.createSymbolicLink(at: folder, withDestinationURL: fixture.right)
        let store = AnalyticsStore(url: url)
        XCTAssertEqual(store.report(.all)[.launches], 0)
        store.record(.launches, count: 2)
        XCTAssertThrowsError(try store.flush())
        XCTAssertThrowsError(try store.reset())
        XCTAssertEqual(try Data(contentsOf: unrelated), sentinel)

        try fm.removeItem(at: folder)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: url, withDestinationURL: unrelated)
        XCTAssertThrowsError(try store.flush())
        XCTAssertThrowsError(try store.reset())
        XCTAssertEqual(try Data(contentsOf: unrelated), sentinel)

        try fm.removeItem(at: url)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        let nested = url.appendingPathComponent("sentinel")
        try sentinel.write(to: nested)
        XCTAssertThrowsError(try store.flush())
        XCTAssertThrowsError(try store.reset())
        XCTAssertEqual(try Data(contentsOf: nested), sentinel)
    }

    func testTamperedHistoryCannotSupplyExportLabelsOrInvalidCounts() throws {
        let url = try AutomationFixture(self).root.appendingPathComponent("analytics.json")
        let store = AnalyticsStore(url: url)
        store.recordCommand(CommandID("file.edit"))
        store.recordCall(.init(time: Date(), session: UUID(), client: .codex, tool: "get_state",
                               outcome: .success, milliseconds: 2), method: .appState, inspected: 0)
        store.recordTransfer(.init(operation: .copy, route: .sftpWrite, endpoints: [.init(kind: "SFTP", name: "host")],
                                   items: 1, bytes: 42, seconds: 1))
        try store.flush()
        let original = try String(contentsOf: url, encoding: .utf8)
        let endpoint = try XCTUnwrap(store.report(.all).endpoints.keys.first)
        for key in ["file.edit", "get_state", "calls", "codex", "copy", "sftpWrite", endpoint] {
            let modified = original.replacingOccurrences(of: "\"" + key + "\"", with: "\"=private-marker\"")
            XCTAssertNotEqual(modified, original)
            try Data(modified.utf8).write(to: url)
            let report = AnalyticsStore(url: url).report(.all)
            for data in [try report.json(), report.csv()] {
                XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("private-marker"), key)
            }
        }
        let negative = original.replacingOccurrences(of: "\"bytes\":42", with: "\"bytes\":-42")
        XCTAssertNotEqual(original, negative)
        try Data(negative.utf8).write(to: url)
        XCTAssertTrue(AnalyticsStore(url: url).report(.all).operations.isEmpty)
    }

    func testRetentionCannotBeRelaxedAfterHistoryHasExpiredWhileDisabled() throws {
        final class Clock: @unchecked Sendable {
            private let lock = NSLock()
            private var date = Date()
            func now() -> Date { lock.withLock { date } }
            func advance() { lock.withLock { date.addTimeInterval(32 * 86400) } }
        }
        let clock = Clock()
        let url = try AutomationFixture(self).root.appendingPathComponent("analytics.json")
        let store = AnalyticsStore(url: url, retention: .month, now: { clock.now() })
        store.record(.launches)
        store.isEnabled = false
        XCTAssertEqual(store.report(.all)[.launches], 1)
        clock.advance()
        store.configure(enabled: false, retention: .forever)
        XCTAssertEqual(store.report(.all)[.launches], 0)
        try store.flush()
        XCTAssertEqual(AnalyticsStore(url: url, retention: .forever).report(.all)[.launches], 0)
    }

    func testSearchUsesRequestGenerationAcrossWorkspaceSuspension() async throws {
        for scenario in ["reset", "optOut", "initiallyDisabled", "unchanged"] {
            let fixture = try AutomationFixture(self)
            let store = AnalyticsStore(url: fixture.root.appendingPathComponent("analytics.json"),
                                       isEnabled: scenario != "initiallyDisabled")
            let host = FakeAutomationHost()
            let gate = DispatchSemaphore(value: 0)
            host.workspaceStateGate = gate
            host.paneLocation = .local(fixture.left)
            let dispatcher = AutomationDispatcher(host: host, permissions: { .init() }, analytics: store)
            defer { dispatcher.shutdown() }
            let session = AutomationSession(dispatcher: dispatcher, processID: 1)
            let task = Task {
                await dispatcher.perform(.init(id: .int(1), method: "search.start", params: ["pane": "left"]), session: session)
            }
            defer { gate.signal() }
            for _ in 0..<500 where !host.calls.contains("workspaceState") {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTAssertTrue(host.calls.contains("workspaceState"))
            if scenario == "reset" { try store.reset() }
            if scenario == "optOut" { store.isEnabled = false }
            store.isEnabled = true
            gate.signal()
            let result = try await task.value.get()
            let id = try XCTUnwrap(result["searchId"]?.stringValue.flatMap(UUID.init(uuidString:)))
            for _ in 0..<500 {
                let page = try dispatcher.searches.results(id, offset: 0, limit: 1)
                if page["state"] == "finished" { break }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            let completed = try dispatcher.searches.results(id, offset: 0, limit: 1)
            XCTAssertEqual(completed["state"], "finished")
            let visited = try XCTUnwrap(completed["visited"]?.intValue)
            XCTAssertGreaterThanOrEqual(visited, 2)
            let report = await store.reportAsync(.all)
            XCTAssertEqual(report[.calls], scenario == "unchanged" ? 1 : 0, scenario)
            XCTAssertEqual(report[.searched], scenario == "unchanged" ? visited : 0, scenario)
        }
    }

    @MainActor
    func testReportSuspendsWhilePersistenceQueueIsBusy() async throws {
        let store = AnalyticsStore(url: try AutomationFixture(self).root.appendingPathComponent("analytics.json"))
        let entered = expectation(description: "Analytics queue busy")
        let release = DispatchSemaphore(value: 0)
        store.recordTransfer(.init(operation: .copy, items: 1)) { _ in
            entered.fulfill()
            XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
        }
        await fulfillment(of: [entered], timeout: 2)
        let reader = Task { @MainActor in await store.reportAsync(.today) }
        await Task.yield()
        // The main actor can still service a UI event before the pending report finishes.
        release.signal()
        let result = await reader.value
        XCTAssertEqual(result.operations["copy"]?.items, 1)
    }
}
