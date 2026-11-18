import Darwin
import Foundation
import XCTest
@testable import WscommanderCore

/// Regression tests for the automation API review: rename collisions, protected locations
/// reached through aliases, request limits, MCP hints, and the audit log's permissions.
final class AutomationHardeningTests: XCTestCase {
    private var fixture: AutomationFixture!
    private var host: FakeAutomationHost!
    private var permissions: AutomationPermissionsBox!
    private var dispatcher: AutomationDispatcher!
    private var session: AutomationSession!
    /// The injected home folder: `<scratch>/real/item`.
    private var home: URL!

    override func setUpWithError() throws {
        fixture = try AutomationFixture(self)
        host = FakeAutomationHost()
        permissions = AutomationPermissionsBox(AutomationPermissions(mutations: true, unattendedDestructive: false))
        home = fixture.root.appendingPathComponent("real/item", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: home.appendingPathComponent("document.txt"))
        let permissions = permissions!
        dispatcher = AutomationDispatcher(host: host, permissions: { permissions.get() }, homeDirectory: home.path)
        session = AutomationSession(dispatcher: dispatcher, processID: 4242)
    }

    override func tearDown() {
        session?.closed()
        dispatcher?.shutdown()
    }

    private func call(_ method: AutomationMethod, _ params: JSONValue = [:]) async -> Result<JSONValue, AutomationError> {
        await dispatcher.perform(AutomationRequest(id: .int(1), method: method.rawValue, params: params), session: session)
    }

    private func local(_ url: URL) -> JSONValue { AutomationFixture.local(url) }
    private func local(_ path: String) -> JSONValue { ["type": "local", "path": .string(path)] }

    private func waitUntil(_ timeout: TimeInterval = 5, _ condition: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !condition() { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition())
    }

    private var paneOperations: PaneFileOperations { PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [])) }

    private func lastPaneOperation() throws -> PaneOperation {
        guard case .pane(let operation)? = host.submissions.last?.submission else {
            XCTFail("no pane operation was submitted")
            throw CocoaError(.featureUnsupported)
        }
        return operation
    }

    // MARK: Rename collisions

    func testLocalRenameOntoAnExistingNameAsksAndNeverReplacesByItself() async throws {
        let existing = fixture.left.appendingPathComponent("b.txt")
        try Data("existing".utf8).write(to: existing)
        let rename = PaneOperation.rename(.local(fixture.file), to: "b.txt")
        let asked = ConflictLog()

        let skipped = await paneOperations.perform(rename, resolveConflict: { conflict in
            asked.add(conflict)
            return .skip
        })
        XCTAssertEqual(skipped.items.map(\.outcome), [.skipped])
        XCTAssertEqual(asked.conflicts.map(\.destination), [.local(existing)])
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "existing")
        XCTAssertEqual(try String(contentsOf: fixture.file, encoding: .utf8), "alpha\nbeta\n")

        let kept = await paneOperations.perform(rename.withConflictPolicy(.keepBoth))
        XCTAssertEqual(kept.items.map(\.outcome), [.completed])
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "existing")
        XCTAssertEqual(try String(contentsOf: fixture.left.appendingPathComponent("b (2).txt"), encoding: .utf8), "alpha\nbeta\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.file.path))
    }

    func testRemoteRenameOntoAnExistingNameAsksAndNeverDeletesToMakeRoom() async throws {
        let remote = RenameStubFileSystem(files: ["old.txt", "kept.txt"], folders: ["folder"])
        let profile = RemoteConnectionProfile(id: "srv", host: "example.invalid", username: "u", protocolKind: .sftp)
        let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in remote }))
        let source = PaneEntryReference.remote(profileID: "srv", path: "/old.txt")
        let asked = ConflictLog()
        let resolver: @Sendable (ConflictResolution) -> PaneFileOperations.ConflictResolver = { answer in
            { conflict in asked.add(conflict); return answer }
        }

        let skipped = await operations.perform(.rename(source, to: "kept.txt"), resolveConflict: resolver(.skip))
        XCTAssertEqual(skipped.items.map(\.outcome), [.skipped])
        XCTAssertEqual(asked.conflicts.map(\.destination), [.remote(profileID: "srv", path: "/kept.txt")])
        var log = await remote.log
        XCTAssertEqual(log, [], "nothing was renamed or deleted")

        let unchanged = await operations.perform(.rename(source, to: "old.txt"), resolveConflict: resolver(.replace))
        XCTAssertEqual(unchanged.items.map(\.outcome), [.completed])
        XCTAssertEqual(asked.conflicts.count, 1, "renaming to the same name is not a conflict")
        log = await remote.log
        XCTAssertEqual(log, [])

        let overFolder = await operations.perform(.rename(source, to: "folder"), resolveConflict: resolver(.replace))
        guard case .failed? = overFolder.items.first?.outcome else { return XCTFail("\(overFolder.items)") }
        log = await remote.log
        XCTAssertEqual(log, [], "a folder is never removed to make room for a rename")

        // This provider cannot replace a file in one step, so Overwrite is not offered and not obeyed.
        XCTAssertEqual(asked.conflicts.map(\.canOverwrite), [false, false])
        let replaced = await operations.perform(.rename(source, to: "kept.txt"), resolveConflict: resolver(.replace))
        guard case .failed? = replaced.items.first?.outcome else { return XCTFail("\(replaced.items)") }
        log = await remote.log
        XCTAssertEqual(log, [], "the existing file is never deleted before a rename")
    }

    func testArchiveRenameOntoAnExistingEntryAsks() async throws {
        let first = fixture.right.appendingPathComponent("x.txt"), second = fixture.right.appendingPathComponent("y.txt")
        try Data("x".utf8).write(to: first)
        try Data("y".utf8).write(to: second)
        let archive = fixture.right.appendingPathComponent("pair.zip")
        _ = try ZipArchiveWriter.create(from: [first, second], at: archive)
        let asked = ConflictLog()
        let report = await paneOperations.perform(.rename(.archive(archiveURL: archive, path: "x.txt"), to: "y.txt"),
                                                  resolveConflict: { conflict in asked.add(conflict); return .skip })
        XCTAssertEqual(report.items.map(\.outcome), [.skipped])
        XCTAssertEqual(asked.conflicts.map(\.destination), [.archive(archiveURL: archive, path: "y.txt")])
        let entries = try unwrapped(try ArchiveBackendRegistry.shared.backend(at: archive)).entries.map(\.path).sorted()
        XCTAssertEqual(entries, ["x.txt", "y.txt"])
    }

    func testRenameTakesAConflictPolicyAndOverwriteNeedsTheUnattendedPermission() async throws {
        let refused = await call(.operationRename, ["path": local(fixture.file), "newName": "b.txt", "onConflict": "overwrite"])
        XCTAssertEqual(refused.errorCode, .destructiveNotAllowed)
        XCTAssertTrue(host.submissions.isEmpty)

        let plain = await call(.operationRename, ["path": local(fixture.file), "newName": "b.txt"])
        XCTAssertNotNil(plain.value)
        XCTAssertEqual(try lastPaneOperation().conflictPolicy, .ask, "a collision asks the user unless the client chose a policy")

        let skipping = await call(.operationRename, ["path": local(fixture.file), "newName": "b.txt", "onConflict": "skip"])
        XCTAssertNotNil(skipping.value)
        XCTAssertEqual(try lastPaneOperation().conflictPolicy, .skip)

        permissions.set(AutomationPermissions(mutations: true, unattendedDestructive: true))
        let allowed = await call(.operationRename, ["path": local(fixture.file), "newName": "b.txt", "onConflict": "overwrite"])
        XCTAssertNotNil(allowed.value)
        XCTAssertEqual(try lastPaneOperation().conflictPolicy, .overwrite)
    }

    // MARK: Protected locations

    func testProtectedLocationsAreRecognizedThroughAliases() async throws {
        // <scratch>/alias -> <scratch>/real, so <scratch>/alias/item is another name for Home.
        let alias = fixture.root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: fixture.root.appendingPathComponent("real"))
        let throughAlias = local(alias.appendingPathComponent("item"))
        // /tmp is itself a symbolic link: the same folder has a second spelling under /private.
        let privateSpelling = local("/private" + home.path)
        for target in [throughAlias, privateSpelling, local(home)] {
            let cases: [(AutomationMethod, JSONValue)] = [
                (.operationRename, ["path": target, "newName": "elsewhere"]),
                (.operationMove, ["sources": [target], "destination": local(fixture.right)]),
                (.operationTrash, ["paths": [target]]),
                (.operationDelete, ["paths": [target]])
            ]
            for (method, params) in cases {
                let result = await call(method, params)
                XCTAssertEqual(result.errorCode, .unsupportedLocation, "\(method.rawValue) \(params.serializedString)")
            }
        }
        // A top-level folder and a volume root reached through a symbolic link in the path.
        let toRoot = fixture.root.appendingPathComponent("to-root")
        XCTAssertTrue(AutomationFixture.isScratchPath(fixture.root.path))
        try FileManager.default.createSymbolicLink(at: toRoot, withDestinationURL: URL(fileURLWithPath: "/"))
        // unlink removes the link itself, whatever it points at.
        defer { unlink(fixture.root.path + "/to-root") }
        for name in ["Users", "Volumes", "private"] {
            let result = await call(.operationDelete, ["paths": [local(toRoot.appendingPathComponent(name))]])
            XCTAssertEqual(result.errorCode, .unsupportedLocation, name)
        }
        XCTAssertTrue(host.submissions.isEmpty, "no alias of a protected location may reach the queue")
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent("document.txt").path))
    }

    func testASymbolicLinkToAProtectedLocationIsItselfAnOrdinaryEntry() async throws {
        // The final component is the link: renaming or deleting it never touches Home.
        let link = fixture.left.appendingPathComponent("home-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: home)
        let renamed = await call(.operationRename, ["path": local(link), "newName": "renamed-link"])
        XCTAssertNotNil(renamed.value, String(describing: renamed.errorMessage))
        let report = await paneOperations.perform(try lastPaneOperation())
        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        let moved = fixture.left.appendingPathComponent("renamed-link")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: moved.path), home.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent("document.txt").path))

        permissions.set(AutomationPermissions(mutations: true, unattendedDestructive: true))
        let deleted = await call(.operationDelete, ["paths": [local(moved)]])
        XCTAssertNotNil(deleted.value, String(describing: deleted.errorMessage))
        let deletion = await paneOperations.perform(try lastPaneOperation())
        XCTAssertEqual(deletion.items.map(\.outcome), [.completed])
        XCTAssertNil(try? FileManager.default.destinationOfSymbolicLink(atPath: moved.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent("document.txt").path))
    }

    /// Replaces `<scratch>/work` (a real folder) with a link to `<scratch>/real`, so that the
    /// already validated `<scratch>/work/item` now names Home.
    private func redirectWorkFolderToHome() throws -> URL {
        let work = fixture.root.appendingPathComponent("work")
        try FileManager.default.moveItem(at: work, to: fixture.root.appendingPathComponent("work-before"))
        try FileManager.default.createSymbolicLink(at: work, withDestinationURL: fixture.root.appendingPathComponent("real"))
        return work
    }

    func testProtectedLocationsAreCheckedAgainWhenTheOperationRuns() async throws {
        let item = fixture.root.appendingPathComponent("work/item", isDirectory: true)
        try FileManager.default.createDirectory(at: item, withIntermediateDirectories: true)
        permissions.set(AutomationPermissions(mutations: true, unattendedDestructive: true))

        let rename = await call(.operationRename, ["path": local(item), "newName": "renamed"])
        XCTAssertNotNil(rename.value, String(describing: rename.errorMessage))
        let renameOperation = try lastPaneOperation()
        let delete = await call(.operationDelete, ["paths": [local(item)]])
        XCTAssertNotNil(delete.value, String(describing: delete.errorMessage))
        let deleteOperation = try lastPaneOperation()
        let move = await call(.operationMove, ["sources": [local(item)], "destination": local(fixture.right)])
        XCTAssertNotNil(move.value, String(describing: move.errorMessage))
        let moveOperation = try lastPaneOperation()

        _ = try redirectWorkFolderToHome()
        for operation in [renameOperation, deleteOperation, moveOperation] {
            let report = await paneOperations.perform(operation)
            guard case .failed(let reason)? = report.items.first?.outcome else {
                XCTFail("\(operation.kind) ran against Home: \(report.items)")
                continue
            }
            XCTAssertTrue(reason.contains("home folder"), reason)
        }
        XCTAssertEqual(try String(contentsOf: home.appendingPathComponent("document.txt"), encoding: .utf8), "keep")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("real/renamed").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.right.appendingPathComponent("item").path))
    }

    /// Queues `method` for `<scratch>/work/item`, then runs it with a resolver that turns
    /// `<scratch>/work` into a link to Home's parent before it answers Keep Both.
    private func runWhileThePathBecomesHome(_ method: AutomationMethod, _ params: (JSONValue) -> JSONValue) async throws {
        permissions.set(AutomationPermissions(mutations: true, unattendedDestructive: true))
        let work = fixture.root.appendingPathComponent("work", isDirectory: true)
        let item = work.appendingPathComponent("item", isDirectory: true)
        try FileManager.default.createDirectory(at: item, withIntermediateDirectories: true)
        try Data("occupied".utf8).write(to: work.appendingPathComponent("taken"))
        try Data("occupied".utf8).write(to: fixture.right.appendingPathComponent("item"))
        let queued = await call(method, params(local(item)))
        XCTAssertNotNil(queued.value, String(describing: queued.errorMessage))

        let asked = ConflictLog()
        let report = await paneOperations.perform(try lastPaneOperation(), resolveConflict: { [self] conflict in
            asked.add(conflict)
            _ = try? redirectWorkFolderToHome()
            return .keepBoth
        })
        XCTAssertEqual(asked.conflicts.count, 1, "the operation reached its conflict decision")
        guard case .failed(let reason)? = report.items.first?.outcome else {
            return XCTFail("\(method.rawValue) ran against Home: \(report.items)")
        }
        XCTAssertTrue(reason.contains("home folder"), reason)
        XCTAssertEqual(try String(contentsOf: home.appendingPathComponent("document.txt"), encoding: .utf8), "keep")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.root.appendingPathComponent("real").path), ["item"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.right.path), ["item"])
        XCTAssertEqual(try String(contentsOf: fixture.right.appendingPathComponent("item"), encoding: .utf8), "occupied")
    }

    /// The reviewed case: the source's parent became a link to Home's parent while the conflict
    /// sheet was open, and Keep Both then renamed Home.
    func testAPathThatBecomesHomeDuringAConflictWaitIsNotRenamed() async throws {
        try await runWhileThePathBecomesHome(.operationRename) { ["path": $0, "newName": "taken"] }
    }

    func testAPathThatBecomesHomeDuringAConflictWaitIsNotMoved() async throws {
        let destination = local(fixture.right)
        try await runWhileThePathBecomesHome(.operationMove) { ["sources": [$0], "destination": destination] }
    }

    func testACrossVolumeMoveChecksProtectedLocationsBeforeItRemovesTheSource() async throws {
        permissions.set(AutomationPermissions(mutations: true, unattendedDestructive: true))
        let item = fixture.root.appendingPathComponent("work/item", isDirectory: true)
        try FileManager.default.createDirectory(at: item, withIntermediateDirectories: true)
        let move = await call(.operationMove, ["sources": [local(item)], "destination": local(fixture.right)])
        XCTAssertNotNil(move.value, String(describing: move.errorMessage))
        let operation = try lastPaneOperation()

        // The first progress report comes after the pane layer's own check and before the copy.
        let redirected = ConflictLog()
        let crossVolume = PaneFileOperations(local: LocalFileOperations(capabilities: OtherVolumeCapabilities(prefix: fixture.right.path)),
                                             remote: RemotePaneLocationProvider(profiles: []))
        let report = await crossVolume.perform(operation, progress: { [self] _ in
            guard redirected.conflicts.isEmpty else { return }
            redirected.add(PaneFileConflict(source: nil, destination: .local(item)))
            _ = try? redirectWorkFolderToHome()
        })
        guard case .failed(let reason)? = report.items.first?.outcome else { return XCTFail("Home was moved away: \(report.items)") }
        XCTAssertTrue(reason.contains("home folder"), reason)
        XCTAssertEqual(try String(contentsOf: home.appendingPathComponent("document.txt"), encoding: .utf8), "keep")
    }

    func testAMoveToAnotherProviderChecksProtectedLocationsBeforeItDeletesTheSource() async throws {
        permissions.set(AutomationPermissions(mutations: true, unattendedDestructive: true))
        let item = fixture.root.appendingPathComponent("work/item", isDirectory: true)
        try FileManager.default.createDirectory(at: item, withIntermediateDirectories: true)
        host.profiles = [AutomationRemoteProfile(id: "srv", protocolName: "sftp", host: "example.invalid", port: 22,
                                                 username: "u", isConnected: true)]
        host.listings[FakeAutomationHost.key(.remote(profileID: "srv", path: "/"))] = []
        let move = await call(.operationMove, ["sources": [local(item)],
                                               "destination": ["type": "remote", "profile": "srv", "path": "/"]])
        XCTAssertNotNil(move.value, String(describing: move.errorMessage))
        let operation = try lastPaneOperation()

        // The upload finishes, and by then the source path names Home.
        let remote = UploadHookFileSystem { [self] in _ = try? redirectWorkFolderToHome() }
        let profile = RemoteConnectionProfile(id: "srv", host: "example.invalid", username: "u", protocolKind: .sftp)
        let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in remote }))
        let report = await operations.perform(operation)
        XCTAssertEqual(report.items.count, 1, "\(report.items)")
        guard case .failed(let reason)? = report.items.first?.outcome else { return XCTFail("Home was deleted: \(report.items)") }
        XCTAssertTrue(reason.contains("home folder"), reason)
        XCTAssertEqual(try String(contentsOf: home.appendingPathComponent("document.txt"), encoding: .utf8), "keep")
    }

    /// The reviewed case: during a merging move's conflict, the opened source folder was moved to
    /// the home folder's path and its old path was created again. The path still checked out, and
    /// the descriptor-relative steps took the entries out of what was now the home folder.
    func testAMergingMoveRefusesAHeldSourceFolderThatBecameHome() async throws {
        let source = fixture.root.appendingPathComponent("merge-src", isDirectory: true)
        let destination = fixture.root.appendingPathComponent("merge-dst", isDirectory: true)
        for folder in [source, destination] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) }
        try Data("SOURCE".utf8).write(to: source.appendingPathComponent("x"))
        try Data("only in source".utf8).write(to: source.appendingPathComponent("y"))
        try Data("DEST".utf8).write(to: destination.appendingPathComponent("x"))
        let home = home!, root = fixture.root
        let operation = PaneOperation.move([.local(source)], to: .local(root), named: "merge-dst")
            .protecting(ProtectedLocations(homeDirectory: home.path))

        let asked = ConflictLog()
        let report = await paneOperations.perform(operation, resolveConflict: { conflict in
            asked.add(conflict)
            try? FileManager.default.moveItem(at: home, to: root.appendingPathComponent("home-before"))
            try? FileManager.default.moveItem(at: source, to: home)
            try? FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
            return .replace
        })
        XCTAssertEqual(asked.conflicts.count, 1, "the merge reached its conflict decision")
        guard case .failed(let reason)? = report.items.first?.outcome else {
            return XCTFail("the entries of the folder that is now Home were moved away: \(report.items)")
        }
        XCTAssertTrue(reason.contains("home folder"), reason)
        XCTAssertEqual(try String(contentsOf: home.appendingPathComponent("x"), encoding: .utf8), "SOURCE")
        XCTAssertEqual(try String(contentsOf: home.appendingPathComponent("y"), encoding: .utf8), "only in source")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), ["x"])
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("x"), encoding: .utf8), "DEST")
    }

    /// The same swap one level down: the held folder is a subfolder being merged.
    func testAMergingMoveRefusesAHeldSubfolderThatBecameHome() async throws {
        let source = fixture.root.appendingPathComponent("merge-src", isDirectory: true)
        let destination = fixture.root.appendingPathComponent("merge-dst", isDirectory: true)
        for folder in [source, destination] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("sub"), withIntermediateDirectories: true)
        }
        try Data("SOURCE".utf8).write(to: source.appendingPathComponent("sub/x"))
        try Data("DEST".utf8).write(to: destination.appendingPathComponent("sub/x"))
        let home = home!, root = fixture.root
        let operation = PaneOperation.move([.local(source)], to: .local(root), named: "merge-dst")
            .protecting(ProtectedLocations(homeDirectory: home.path))

        let report = await paneOperations.perform(operation, resolveConflict: { _ in
            try? FileManager.default.moveItem(at: home, to: root.appendingPathComponent("home-before"))
            try? FileManager.default.moveItem(at: source.appendingPathComponent("sub"), to: home)
            return .replace
        })
        guard case .failed(let reason)? = report.items.first?.outcome else {
            return XCTFail("the entries of the folder that is now Home were moved away: \(report.items)")
        }
        XCTAssertTrue(reason.contains("home folder"), reason)
        XCTAssertEqual(try String(contentsOf: home.appendingPathComponent("x"), encoding: .utf8), "SOURCE")
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("sub/x"), encoding: .utf8), "DEST")
    }

    // MARK: Requests that were cancelled or lost their permission before the enqueue

    /// The reviewed case: a mutating request waited for the app (`remoteProfiles`), and meanwhile
    /// its connection closed, it was cancelled, or "Allow file changes" was turned off. It was
    /// queued anyway. Every mutating method that waits for the app before it acts is covered.
    func testAMutationIsNotStartedAfterItsRequestWasCancelledDisconnectedOrRevoked() async throws {
        let remote: JSONValue = ["type": "remote", "profile": "srv", "path": "/"]
        let remoteEntry: JSONValue = ["type": "remote", "profile": "srv", "path": "/source"]
        let operationID = UUID()
        let requests: [(method: AutomationMethod, params: JSONValue, heldAt: String)] = [
            (.operationRename, ["path": remoteEntry, "newName": "target"], "remoteProfiles"),
            (.operationCopy, ["sources": [local(fixture.file)], "destination": remote], "remoteProfiles"),
            (.operationMove, ["sources": [local(fixture.file)], "destination": remote], "remoteProfiles"),
            (.operationMkdir, ["parent": remote, "name": "new"], "remoteProfiles"),
            (.operationExtract, ["archives": [local(fixture.archive)], "destination": remote], "remoteProfiles"),
            (.operationDelete, ["paths": [remoteEntry]], "remoteProfiles"),
            (.operationControl, ["operationId": .string(operationID.uuidString), "action": "cancel"], "liveOperations")
        ]
        for request in requests {
            for mode in ["disconnect", "cancel", "revoke"] {
                let label = "\(request.method.rawValue) after \(mode)"
                let host = FakeAutomationHost(), gate = DispatchSemaphore(value: 0)
                host.profiles = [AutomationRemoteProfile(id: "srv", protocolName: "sftp", host: "loopback.invalid", port: 22,
                                                         username: "test", isConnected: true)]
                host.enqueue(operationID)
                host.gates[request.heldAt] = gate
                let permissions = AutomationPermissionsBox(AutomationPermissions(mutations: true, unattendedDestructive: true))
                let dispatcher = AutomationDispatcher(host: host, permissions: { permissions.get() }, homeDirectory: home.path)
                let session = AutomationSession(dispatcher: dispatcher, processID: 1)
                defer { session.closed(); dispatcher.shutdown() }
                let replies = ReplyCollector()
                session.receive(AutomationRequest(id: .int(1), method: request.method.rawValue, params: request.params).line,
                                reply: replies.add)
                try await waitUntil { host.calls.contains(request.heldAt) }

                switch mode {
                case "disconnect": session.closed()
                case "cancel": session.receive(AutomationRequest(id: nil, method: "api.cancel", params: ["id": 1]).line, reply: replies.add)
                default: permissions.set(AutomationPermissions(mutations: false, unattendedDestructive: false))
                }
                gate.signal()
                let reply = try await replies.next(timeout: 5)
                XCTAssertEqual(reply["error"]?["data"]?["code"]?.stringValue, mode == "revoke" ? "permissionDenied" : "cancelled",
                               "\(label): \(reply.serializedString)")
                XCTAssertEqual(host.submissions.count, 0, "\(label): the operation was queued")
                XCTAssertFalse(host.calls.contains { $0 == "submit" || $0.hasPrefix("control:") || $0.hasPrefix("runCommand:") },
                               "\(label): \(host.calls)")
            }
        }
    }

    /// The second check: the request is already inside the app's `submit` (waiting for the main
    /// actor) when it loses its standing. The app asks again in the turn that enqueues.
    func testAMutationIsCheckedAgainInTheTurnThatEnqueuesIt() async throws {
        for mode in ["disconnect", "cancel", "revoke", "revoke-unattended"] {
            let host = FakeAutomationHost(), gate = DispatchSemaphore(value: 0)
            host.gates["submit"] = gate
            let permissions = AutomationPermissionsBox(AutomationPermissions(mutations: true, unattendedDestructive: true))
            let dispatcher = AutomationDispatcher(host: host, permissions: { permissions.get() }, homeDirectory: home.path)
            let session = AutomationSession(dispatcher: dispatcher, processID: 1)
            defer { session.closed(); dispatcher.shutdown() }
            let replies = ReplyCollector()
            let params: JSONValue = ["sources": [local(fixture.file)], "destination": local(fixture.right), "onConflict": "overwrite"]
            session.receive(AutomationRequest(id: .int(1), method: "operation.copy", params: params).line, reply: replies.add)
            try await waitUntil { host.calls.contains("submit") }

            let expected: String
            switch mode {
            case "disconnect": session.closed(); expected = "cancelled"
            case "cancel":
                session.receive(AutomationRequest(id: nil, method: "api.cancel", params: ["id": 1]).line, reply: replies.add)
                expected = "cancelled"
            case "revoke": permissions.set(AutomationPermissions()); expected = "permissionDenied"
            default: permissions.set(AutomationPermissions(mutations: true, unattendedDestructive: false)); expected = "destructiveNotAllowed"
            }
            gate.signal()
            let reply = try await replies.next(timeout: 5)
            XCTAssertEqual(reply["error"]?["data"]?["code"]?.stringValue, expected, "\(mode): \(reply.serializedString)")
            XCTAssertEqual(host.submissions.count, 0, "\(mode): the operation was queued")
            XCTAssertEqual(host.live.count, 0, mode)
            XCTAssertEqual(dispatcher.ledger.statuses(live: []).count, 0, "\(mode): no operation is reported for the refused request")
        }
    }

    /// The reviewed case: `command.run` passed its authorization and the app invoked the command
    /// in a later turn of the main thread. What happened in between went unnoticed. The app now
    /// asks in the turn that invokes, where the request's task is not the current task: the
    /// authorization must answer there too. `command.run` invokes view commands only, which
    /// need no switch beyond the API being on; a command that changes files is refused before
    /// it reaches the app.
    func testACommandIsNotInvokedAfterItsRequestLostItsStandingBeforeTheInvokingTurn() async throws {
        for command in ["navigation.refresh"] {
            for mode in ["invoked", "disconnect", "cancel", "revoke"] {
                let label = "\(command) \(mode)"
                let host = FakeAutomationHost(), gate = DispatchSemaphore(value: 0)
                host.commandTurnGate = gate
                let permissions = AutomationPermissionsBox(AutomationPermissions(mutations: true, unattendedDestructive: true))
                let dispatcher = AutomationDispatcher(host: host, permissions: { permissions.get() }, homeDirectory: home.path)
                let session = AutomationSession(dispatcher: dispatcher, processID: 1)
                defer { session.closed(); dispatcher.shutdown() }
                let replies = ReplyCollector()
                session.receive(AutomationRequest(id: .int(1), method: "command.run", params: ["id": .string(command)]).line,
                                reply: replies.add)
                try await waitUntil { host.calls.contains("runCommand-waiting:\(command)") }

                var expected: String?
                switch mode {
                case "disconnect": session.closed(); expected = "cancelled"
                case "cancel":
                    session.receive(AutomationRequest(id: nil, method: "api.cancel", params: ["id": 1]).line, reply: replies.add)
                    expected = "cancelled"
                case "revoke":
                    permissions.set(AutomationPermissions())
                    // A view command needs no switch beyond the API being on.
                    expected = nil
                default: break
                }
                gate.signal()
                let reply = try await replies.next(timeout: 5)
                XCTAssertEqual(reply["error"]?["data"]?["code"]?.stringValue, expected, "\(label): \(reply.serializedString)")
                XCTAssertEqual(host.calls.contains("runCommand:\(command)"), expected == nil, "\(label): \(host.calls)")
            }
        }
    }

    /// The app's part: the check and the invocation are one turn of the main thread. A switch
    /// turned off in a turn that was already waiting is seen by the check, the command is not
    /// invoked, and the caller gets the refusal instead of "invoked".
    @MainActor
    func testACommandIsAuthorizedInTheMainThreadTurnThatInvokesIt() async throws {
        final class State: @unchecked Sendable { var allowed = true; var invoked = 0; var order: [String] = [] }
        func check(_ state: State) -> @MainActor @Sendable () throws -> Void {
            { state.order.append("check"); if !state.allowed { throw AutomationError(.permissionDenied, "revoked") } }
        }
        func act(_ state: State) -> @MainActor @Sendable () -> Void { { state.order.append("invoke"); state.invoked += 1 } }

        // Revoked in a turn that was already waiting when the request reached the app.
        let revoked = State()
        RunLoop.main.perform(inModes: [.common]) { revoked.allowed = false; revoked.order.append("revoke") }
        do {
            try await AutomationMainTurn.perform(check: check(revoked), act: act(revoked))
            XCTFail("the command was accepted after the permission was revoked")
        } catch let error as AutomationError {
            XCTAssertEqual(error.code, .permissionDenied)
        }
        XCTAssertEqual(revoked.invoked, 0)
        XCTAssertEqual(revoked.order, ["revoke", "check"])

        // Still allowed: the check and the invocation follow each other in one turn. Turns that
        // are queued once the check has run, on the main queue or the run loop, come after both.
        let allowed = State()
        try await AutomationMainTurn.perform(check: {
            try check(allowed)()
            DispatchQueue.main.async { allowed.allowed = false; allowed.order.append("revoke") }
            RunLoop.main.perform(inModes: [.common]) { allowed.allowed = false; allowed.order.append("revoke") }
        }, act: act(allowed))
        for _ in 0..<500 where allowed.order.count < 4 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(allowed.order, ["check", "invoke", "revoke", "revoke"])

        // The reviewed harness, many times: a revocation queued on the main queue just before
        // the request. Whichever turn runs first, the command is never invoked after it.
        for round in 0..<200 {
            let state = State()
            DispatchQueue.main.async { state.allowed = false; state.order.append("revoke") }
            let accepted = (try? await AutomationMainTurn.perform(check: check(state), act: act(state))) != nil
            for _ in 0..<500 where !state.order.contains("revoke") { try await Task.sleep(nanoseconds: 1_000_000) }
            XCTAssertEqual(state.invoked, accepted ? 1 : 0, "round \(round): \(state.order)")
            XCTAssertTrue(state.order == ["check", "invoke", "revoke"] || state.order == ["revoke", "check"], "round \(round): \(state.order)")
        }

        // A request cancelled before its turn is not invoked, although the check itself would pass.
        let cancelled = State()
        let task = Task { @MainActor in try await AutomationMainTurn.perform(check: check(cancelled), act: act(cancelled)) }
        task.cancel()
        do {
            try await task.value
            XCTFail("a cancelled request invoked its command")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertEqual(cancelled.invoked, 0)

        // The caller does not wait for the command: here it "opens a dialog" that never closes
        // until the caller has returned.
        let dialog = State(), closed = DispatchSemaphore(value: 0)
        try await AutomationMainTurn.perform(check: check(dialog), act: {
            dialog.order.append("dialog")
            while closed.wait(timeout: .now()) == .timedOut { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
            dialog.order.append("closed")
        })
        XCTAssertEqual(dialog.order, ["check", "dialog"], "the caller returned while the dialog was open")
        closed.signal()
    }

    /// The app's controller is not part of this bundle, so its three mutating entry points are
    /// read as source: between asking the authorization and acting there must be no hop to a
    /// later turn. `runCommand` had `DispatchQueue.main.async` there.
    func testTheAppsMutatingEntryPointsDoNotHopBetweenAuthorizationAndEffect() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Sources/WscommanderApp/AutomationController.swift").standardizedFileURL
        let source = try String(contentsOf: url, encoding: .utf8)
        func body(of signature: String) throws -> String {
            let start = try XCTUnwrap(source.range(of: signature), signature)
            let rest = source[start.upperBound...]
            return String(rest[..<(rest.range(of: "\n    func ")?.lowerBound ?? rest.endIndex)])
        }
        for signature in ["func submit(", "func control(", "func runCommand("] {
            let text = try body(of: signature)
            XCTAssertTrue(text.contains("authorize"), signature)
            for hop in ["DispatchQueue", "Task {", "Task.detached", "asyncAfter", "performSelector", "Timer"] {
                XCTAssertFalse(text.contains(hop), "\(signature) hops with \(hop) between its authorization and its effect")
            }
        }
        // The one deferred step is the command invocation, and its check travels with it.
        XCTAssertTrue(try body(of: "func runCommand(").contains("AutomationMainTurn.perform(check:"))
        XCTAssertFalse(try body(of: "func submit(").contains("await "), "submit authorizes and enqueues without suspending")
        // A row control reaches its queue in a later turn, so the authorization goes with it.
        XCTAssertTrue(try body(of: "func control(").contains("permitted: { (try? authorize()) != nil }"))
    }

    // MARK: Queued operations and switches turned off

    /// The reviewed case: an authorized operation has its queue row and waits behind other work,
    /// the user turns its permission off, and the operation started anyway.
    func testAQueuedOperationDoesNotStartAfterItsPermissionWasTurnedOff() async throws {
        let all = AutomationPermissions(mutations: true, unattendedDestructive: true)
        let cases: [(label: String, onConflict: String, after: AutomationPermissions, starts: Bool)] = [
            ("nothing turned off", "ask", all, true),
            ("file changes off", "ask", AutomationPermissions(), false),
            ("the API off", "overwrite", AutomationPermissions(), false),
            ("destructive off, relied on", "overwrite", AutomationPermissions(mutations: true), false),
            ("destructive off, not relied on", "skip", AutomationPermissions(mutations: true), true)
        ]
        for (index, test) in cases.enumerated() {
            permissions.set(all)
            let destination = fixture.right.appendingPathComponent("case-\(index)", isDirectory: true)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
            let copy = await call(.operationCopy, ["sources": [local(fixture.file)], "destination": local(destination),
                                                   "onConflict": .string(test.onConflict)])
            XCTAssertNotNil(copy.value, String(describing: copy.errorMessage))
            let operation = try lastPaneOperation()
            let events = try XCTUnwrap(host.submissions.last?.events)

            // The operation waits in a paused queue, as it would behind other work.
            let queue = PaneOperationQueue(executor: paneOperations)
            await queue.pause()
            let id = await queue.enqueue(operation, id: operation.id, mayStart: events.mayStart)
            permissions.set(test.after)
            await queue.resume()
            await queue.waitUntilFinished(id)

            let row = await queue.snapshot().operations.first { $0.id == id }
            let copied = FileManager.default.fileExists(atPath: destination.appendingPathComponent("a.txt").path)
            XCTAssertEqual(copied, test.starts, test.label)
            XCTAssertEqual(row?.state, test.starts ? .completed : .cancelled, test.label)
            XCTAssertEqual(row?.report?.wasCancelled, !test.starts, test.label)
        }

        // Withdrawn when the switch is turned off, the operation stays ended when it is turned on again.
        permissions.set(all)
        let destination = fixture.right.appendingPathComponent("withdrawn", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        _ = await call(.operationCopy, ["sources": [local(fixture.file)], "destination": local(destination)])
        let operation = try lastPaneOperation()
        let queue = PaneOperationQueue(executor: paneOperations)
        await queue.pause()
        let id = await queue.enqueue(operation, id: operation.id, mayStart: try XCTUnwrap(host.submissions.last?.events.mayStart))
        permissions.set(AutomationPermissions())
        let withdrawn = await queue.withdrawQueued(id)
        XCTAssertTrue(withdrawn)
        permissions.set(all)
        await queue.resume()
        await queue.waitUntilFinished(id)
        let state = await queue.snapshot().operations.first { $0.id == id }?.state
        XCTAssertEqual(state, .cancelled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("a.txt").path))
        let finished = await queue.withdrawQueued(id)
        XCTAssertFalse(finished)
    }

    /// Trash and delete: an unattended one relies on the third switch, a confirmed one only on
    /// "Allow file changes".
    func testAQueuedTrashOrDeleteMayStartOnlyWhileItsSwitchesAreOn() async throws {
        for method in [AutomationMethod.operationTrash, .operationDelete] {
            permissions.set(AutomationPermissions(mutations: true, unattendedDestructive: true))
            let unattended = await call(method, ["paths": [local(fixture.file)]])
            XCTAssertEqual(unattended.value?["state"], "queued", method.rawValue)
            let unattendedMayStart = try XCTUnwrap(host.submissions.last?.events.mayStart)
            XCTAssertTrue(unattendedMayStart())
            permissions.set(AutomationPermissions(mutations: true))
            XCTAssertFalse(unattendedMayStart(), "\(method.rawValue) relied on the switch that is now off")

            let confirmed = await call(method, ["paths": [local(fixture.file)]])
            XCTAssertEqual(confirmed.value?["state"], "awaitingConfirmation", method.rawValue)
            let confirmedMayStart = try XCTUnwrap(host.submissions.last?.events.mayStart)
            XCTAssertTrue(confirmedMayStart(), "the user confirmed it, so it does not need the third switch")
            permissions.set(AutomationPermissions())
            XCTAssertFalse(confirmedMayStart(), method.rawValue)
        }
    }

    /// The app is not part of this bundle, so its part is read as source: the turn that turns a
    /// switch off withdraws the queued operations, every API operation is queued with its
    /// check, and a withdrawal never cancels work that already runs.
    func testTheAppWithdrawsQueuedOperationsInTheTurnThatTurnsASwitchOff() throws {
        func source(_ name: String) throws -> String {
            try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("../../Sources/WscommanderApp/\(name)").standardizedFileURL, encoding: .utf8)
        }
        func body(of signature: String, in source: String) throws -> String {
            let start = try XCTUnwrap(source.range(of: signature), signature)
            let rest = source[start.upperBound...]
            return String(rest[..<(rest.range(of: "\n    func ")?.lowerBound ?? rest.endIndex)])
        }
        let controller = try source("AutomationController.swift")
        let apply = try body(of: "func applySettings(", in: controller)
        let set = try XCTUnwrap(apply.range(of: "permissions.set("))
        let withdraw = try XCTUnwrap(apply.range(of: "operationPresenter.withdrawUnpermittedOperations()"))
        XCTAssertLessThan(set.lowerBound, withdraw.lowerBound)
        for hop in ["DispatchQueue", "Task {", "Task.detached", "await "] {
            XCTAssertFalse(apply[..<withdraw.upperBound].contains(hop), "applySettings hops with \(hop) before it withdraws")
        }
        let submit = try body(of: "func submit(", in: controller)
        XCTAssertEqual(submit.components(separatedBy: "mayStart: events.mayStart").count - 1, 2, "both kinds of submission carry the check")
        XCTAssertEqual(submit.components(separatedBy: "app.run(").count - 1, 2)

        let presenter = try source("FileOperationPresenter.swift")
        let withdrawal = try body(of: "func withdrawUnpermittedOperations(", in: presenter)
        XCTAssertTrue(withdrawal.contains("stillHolds()"))
        XCTAssertEqual(withdrawal.components(separatedBy: "withdrawQueued(queueID)").count - 1, 2)
        XCTAssertFalse(withdrawal.contains("cancel("), "a withdrawal never cancels an operation that runs")
        XCTAssertEqual(presenter.components(separatedBy: "mayStart: permission.map").count - 1, 2, "both queues are handed the check")
    }

    /// A Trash or delete confirmation can stay open for a long time. When the user finally
    /// confirms, the request must still stand: its connection open and the switches still on.
    func testAConfirmationAnsweredAfterTheRequestLostItsStandingQueuesNothing() async throws {
        for method in [AutomationMethod.operationTrash, .operationDelete] {
            for mode in ["confirmed", "disconnect", "revoke"] {
                let label = "\(method.rawValue) \(mode)"
                let host = FakeAutomationHost()
                let permissions = AutomationPermissionsBox(AutomationPermissions(mutations: true, unattendedDestructive: false))
                let dispatcher = AutomationDispatcher(host: host, permissions: { permissions.get() }, homeDirectory: home.path)
                let session = AutomationSession(dispatcher: dispatcher, processID: 1)
                defer { session.closed(); dispatcher.shutdown() }
                let request = AutomationRequest(id: .int(1), method: method.rawValue, params: ["paths": [local(fixture.file)]])
                let waiting = try unwrapped(await dispatcher.perform(request, session: session).value)
                XCTAssertEqual(waiting["state"], "awaitingConfirmation", label)
                let id = try unwrapped(waiting["operationId"]?.stringValue.flatMap(UUID.init(uuidString:)))

                if mode == "disconnect" { session.closed() }
                if mode == "revoke" { permissions.set(AutomationPermissions()) }
                host.confirmLatestSubmission()
                let state = dispatcher.ledger.status(of: id, live: host.live)?["state"]?.stringValue
                XCTAssertEqual(host.live.count, mode == "confirmed" ? 1 : 0, label)
                XCTAssertEqual(state, mode == "confirmed" ? "queued" : "declined", label)
            }
        }
    }

    // MARK: Searches and disconnects

    func testASearchIsNotStartedForAConnectionThatClosedWhileTheRequestWaited() async throws {
        host.paneLocation = .local(fixture.left)
        let gate = DispatchSemaphore(value: 0)
        host.workspaceStateGate = gate
        let replies = ReplyCollector()
        session.receive(Data(#"{"jsonrpc":"2.0","id":1,"method":"search.start","params":{"pane":"left"}}"#.utf8), reply: replies.add)
        try await waitUntil { self.host.calls.contains("workspaceState") }

        session.closed()
        gate.signal()
        let reply = try await replies.next(timeout: 5)
        XCTAssertEqual(reply["error"]?["data"]?["code"], "cancelled", reply.serializedString)
        XCTAssertNil(reply["result"]?["searchId"], "a search created after the connection's cleanup has no owner to stop it")
        XCTAssertEqual(dispatcher.searches.activeCount, 0)

        // A request cancelled while it waited starts nothing either; the connection stays usable.
        let open = AutomationSession(dispatcher: dispatcher, processID: 7)
        defer { open.closed() }
        let before = host.calls.filter { $0 == "workspaceState" }.count
        open.receive(Data(#"{"jsonrpc":"2.0","id":2,"method":"search.start","params":{"pane":"left"}}"#.utf8), reply: replies.add)
        try await waitUntil { self.host.calls.filter { $0 == "workspaceState" }.count == before + 1 }
        open.receive(Data(#"{"jsonrpc":"2.0","method":"api.cancel","params":{"id":2}}"#.utf8), reply: replies.add)
        try await Task.sleep(nanoseconds: 50_000_000)
        gate.signal()
        let cancelled = try await replies.next(timeout: 5)
        XCTAssertEqual(cancelled["error"]?["data"]?["code"], "cancelled", cancelled.serializedString)
        XCTAssertEqual(dispatcher.searches.activeCount, 0)

        host.workspaceStateGate = nil
        open.receive(Data(#"{"jsonrpc":"2.0","id":3,"method":"search.start","params":{"pane":"left"}}"#.utf8), reply: replies.add)
        let started = try await replies.next(timeout: 5)
        XCTAssertNotNil(started["result"]?["searchId"]?.stringValue, started.serializedString)
    }

    func testTrashChecksProtectedLocationsAgainWhenItRuns() async throws {
        let item = fixture.root.appendingPathComponent("work/item", isDirectory: true)
        try FileManager.default.createDirectory(at: item, withIntermediateDirectories: true)
        let trash = await call(.operationTrash, ["paths": [local(item)]])
        XCTAssertNotNil(trash.value, String(describing: trash.errorMessage))
        guard case .trash(_, let urls, let protecting)? = host.submissions.last?.submission else {
            return XCTFail("expected a trash submission")
        }
        _ = try redirectWorkFolderToHome()
        let report = await LocalFileOperations().perform(.trash(sources: urls, protecting: protecting),
                                                         resolveConflict: { _ in .cancelRemaining }, progress: { _ in })
        guard case .failed(let reason)? = report.items.first?.outcome else { return XCTFail("Home was trashed: \(report.items)") }
        XCTAssertTrue(reason.contains("home folder"), reason)
        XCTAssertEqual(try String(contentsOf: home.appendingPathComponent("document.txt"), encoding: .utf8), "keep")
    }

    func testProtectedLocationsCoverTheSystemsOwnAliases() throws {
        let protected = ProtectedLocations()
        var refused = ["/", "/Users", "/tmp", "/private/tmp", "/private", "/Volumes", NSHomeDirectory(),
                       (NSHomeDirectory() as NSString).deletingLastPathComponent]
        // The data volume shows the same folders under a second path.
        let dataVolume = "/System/Volumes/Data"
        if FileManager.default.fileExists(atPath: dataVolume + NSHomeDirectory()) {
            refused += [dataVolume, dataVolume + "/Users", dataVolume + NSHomeDirectory()]
        }
        for path in refused { XCTAssertNotNil(protected.refusal(for: path), path) }
        for path in [fixture.file.path, fixture.left.path, fixture.root.path, "/usr/bin/true", "/no-such-folder/x",
                     fixture.root.path + "/missing/child"] {
            XCTAssertNil(protected.refusal(for: path), path)
        }
        XCTAssertEqual(protected.refusals(for: [fixture.file.path, "/Users", fixture.left.path]).map { $0 == nil }, [true, false, true])
        XCTAssertNotNil(ProtectedLocations(homeDirectory: home.path).refusal(for: fixture.root.appendingPathComponent("real").path),
                        "a folder that contains Home is protected with it")
    }

    // MARK: Request limits

    private func slowListing(id: Int) -> Data {
        Data(#"{"jsonrpc":"2.0","id":\#(id),"method":"pane.list","params":{"location":{"type":"local","path":"\#(fixture.left.path)"}}}"#.utf8)
    }

    private func prepareSlowListing() {
        host.listings[FakeAutomationHost.key(.local(URL(fileURLWithPath: fixture.left.path, isDirectory: true)))] = []
        host.listDelay = 60
    }

    private var listCalls: Int { host.calls.filter { $0.hasPrefix("list:") }.count }

    func testADuplicateOutstandingRequestIDIsRejectedAndEveryTaskIsCancelledOnClose() async throws {
        prepareSlowListing()
        let replies = ReplyCollector()
        session.receive(slowListing(id: 7), reply: replies.add)
        try await waitUntil { self.listCalls == 1 }
        for _ in 0..<8 { session.receive(slowListing(id: 7), reply: replies.add) }
        for _ in 0..<8 {
            let duplicate = try await replies.next(timeout: 3)
            XCTAssertEqual(duplicate["id"], 7)
            XCTAssertEqual(duplicate["error"]?["data"]?["code"], "invalidRequest")
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(listCalls, 1, "a duplicate id never starts more work")

        session.closed()
        let cancelled = try await replies.next(timeout: 3)
        XCTAssertEqual(cancelled["error"]?["data"]?["code"], "cancelled")
        XCTAssertEqual(replies.count, 9)

        // The id is free again once its request has been answered.
        host.listDelay = 0
        let fresh = AutomationSession(dispatcher: dispatcher, processID: 1)
        for _ in 0..<2 {
            fresh.receive(slowListing(id: 7), reply: replies.add)
            let answer = try await replies.next(timeout: 3)
            XCTAssertNotNil(answer["result"])
        }
    }

    func testRequestsBeyondTheConnectionAndGlobalLimitsAreAnsweredBusy() async throws {
        prepareSlowListing()
        let perConnection = 16, runningPerConnection = 4, global = 32, runningGlobally = 8
        let first = ReplyCollector(), second = ReplyCollector(), third = ReplyCollector()
        let other = AutomationSession(dispatcher: dispatcher, processID: 2)
        let last = AutomationSession(dispatcher: dispatcher, processID: 3)
        defer { other.closed(); last.closed() }

        for id in 0..<(perConnection + 3) { session.receive(slowListing(id: id), reply: first.add) }
        for _ in 0..<3 {
            let busy = try await first.next(timeout: 3)
            XCTAssertEqual(busy["error"]?["data"]?["code"], "busy")
            XCTAssertEqual(busy["error"]?["code"], .int(Int64(AutomationErrorCode.busy.rpcCode)))
        }
        try await waitUntil { self.listCalls == runningPerConnection }
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(listCalls, runningPerConnection, "the rest of the connection's requests wait their turn")

        for id in 0..<perConnection { other.receive(slowListing(id: id), reply: second.add) }
        try await waitUntil { self.listCalls == runningGlobally }
        XCTAssertEqual(second.count, 0)
        XCTAssertEqual(perConnection * 2, global)
        last.receive(slowListing(id: 1), reply: third.add)
        let busy = try await third.next(timeout: 3)
        XCTAssertEqual(busy["error"]?["data"]?["code"], "busy")
        XCTAssertEqual(listCalls, runningGlobally)

        // Disconnecting ends everything the connection asked for and frees its places.
        session.closed()
        for _ in 0..<perConnection {
            let cancelled = try await first.next(timeout: 5)
            XCTAssertEqual(cancelled["error"]?["data"]?["code"], "cancelled")
        }
        XCTAssertEqual(first.count, perConnection + 3)
        last.receive(slowListing(id: 2), reply: third.add)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(third.count, 1, "a place freed by the disconnect is given to a new request")
    }

    func testCompareStopsAtItsLimitInsteadOfComparingEverything() async throws {
        let many = fixture.left.appendingPathComponent("many", isDirectory: true)
        try FileManager.default.createDirectory(at: many, withIntermediateDirectories: false)
        for index in 0..<60 { try Data("x".utf8).write(to: many.appendingPathComponent(String(format: "f%03d.txt", index))) }
        let result = try unwrapped(await call(.compareDirectories, ["left": local(fixture.left), "right": local(fixture.right),
                                                                   "limit": 5]).value)
        XCTAssertEqual(result["comparisons"]?.arrayValue?.count, 5)
        XCTAssertEqual(result["truncated"], true)
        XCTAssertEqual(result["total"], 5, "the comparison stops once the limit is known to be exceeded")
        let complete = try unwrapped(await call(.compareDirectories, ["left": local(fixture.left), "right": local(fixture.right)]).value)
        XCTAssertEqual(complete["truncated"], false)
        XCTAssertEqual(complete["total"], 63)

        // A tree beyond the entry budget is refused instead of being read into memory.
        var options = AutomationFileService.CompareOptions()
        options.maximumEntries = 10
        XCTAssertThrowsError(try AutomationFileService.compare(left: fixture.left.path, right: fixture.right.path, options: options)) {
            XCTAssertEqual(($0 as? AutomationError)?.code, .unsupportedLocation)
        }
        options.recursive = false
        XCTAssertNoThrow(try AutomationFileService.compare(left: fixture.left.path, right: fixture.right.path, options: options))
    }

    func testCompareObservesCancellationWhileItWalks() async throws {
        let task = Task.detached { try AutomationFileService.compare(left: "/System/Library", right: "/usr", options: .init()) }
        try await Task.sleep(nanoseconds: 50_000_000)
        task.cancel()
        let started = Date()
        do {
            _ = try await task.value
            XCTFail("the comparison was not cancelled")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    func testASearchEndsWithItsMatchesWhenItHasVisitedItsShareOfEntries() throws {
        let many = fixture.left.appendingPathComponent("many", isDirectory: true)
        try FileManager.default.createDirectory(at: many, withIntermediateDirectories: false)
        for index in 0..<40 { try Data("x".utf8).write(to: many.appendingPathComponent(String(format: "f%03d.txt", index))) }
        let sessions = AutomationSearchSessions(maximumVisitedEntries: 10)
        let id = try sessions.start(roots: [fixture.left], criteria: SearchCriteria(namePatterns: "f*.txt"), maximumResults: 1000)
        var result = try sessions.results(id, offset: 0, limit: 100)
        let deadline = Date().addingTimeInterval(10)
        while result["state"] == "running", Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
            result = try sessions.results(id, offset: 0, limit: 100)
        }
        XCTAssertEqual(result["state"], "finished")
        XCTAssertEqual(result["visited"], 10)
        XCTAssertLessThan(result["matches"]?.arrayValue?.count ?? 100, 40)
        XCTAssertTrue(result["issues"]?.arrayValue?.first?.stringValue?.contains("10 entries") == true)
    }

    func testSearchesStartedByAConnectionStopWhenItDisconnects() async throws {
        let replies = ReplyCollector()
        let start = #"{"jsonrpc":"2.0","id":1,"method":"search.start","params":{"roots":[{"type":"local","path":"/System/Library"}],"name":"wsc-no-such-name-*"}}"#
        session.receive(Data(start.utf8), reply: replies.add)
        let searchID = try unwrapped(try await replies.next()["result"]?["searchId"])
        let observer = AutomationSession(dispatcher: dispatcher, processID: 9)
        func state() async -> JSONValue? {
            await dispatcher.perform(AutomationRequest(id: .int(1), method: "search.results", params: ["searchId": searchID]),
                                     session: observer).value?["state"]
        }
        let running = await state()
        XCTAssertEqual(running, "running")
        session.closed()
        var final = await state()
        let deadline = Date().addingTimeInterval(5)
        while final == "running", Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
            final = await state()
        }
        XCTAssertEqual(final, "cancelled", "a search does not outlive the connection that started it")
    }

    // MARK: MCP hints

    func testToolsThatCanReplaceDataAreAnnotatedDestructive() throws {
        let hints = Dictionary(uniqueKeysWithValues: AutomationMethod.toolMethods.compactMap { method -> (String, JSONValue)? in
            guard let tool = MCPProtocol.tool(for: method, version: "2025-11-25"),
                  let name = tool["name"]?.stringValue, let annotations = tool["annotations"] else { return nil }
            return (name, annotations)
        })
        for name in ["copy", "move", "rename", "pack", "extract", "trash", "delete"] {
            XCTAssertEqual(hints[name]?["destructiveHint"], true, "\(name) can replace or remove existing data")
            XCTAssertEqual(hints[name]?["readOnlyHint"], false, name)
        }
        // A new folder only adds: a taken name fails and nothing is replaced, also inside an archive.
        // run_command invokes only commands that cannot change files.
        for name in ["get_state", "list_directory", "navigate_pane", "select_entries", "control_operation", "create_directory", "run_command"] {
            XCTAssertEqual(hints[name]?["destructiveHint"], false, name)
        }
        XCTAssertEqual(hints["create_directory"]?["readOnlyHint"], false)
    }

    // MARK: Audit log

    private func mode(_ url: URL) throws -> Int {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw CocoaError(.fileNoSuchFile) }
        return Int(info.st_mode & 0o7777)
    }

    private func record(_ log: AutomationAuditLog, _ method: String) {
        log.record(client: "c", processID: 1, method: method, tier: "read", target: "", outcome: "ok")
    }

    func testAuditLogMakesAnExistingReadableFileOwnerOnlyBeforeWritingOrRotating() throws {
        let url = fixture.root.appendingPathComponent("audit.jsonl")
        let earlierRotation = url.appendingPathExtension("1")
        try Data("{\"method\":\"earlier\"}\n".utf8).write(to: url)
        try Data("{\"method\":\"older\"}\n".utf8).write(to: earlierRotation)
        XCTAssertEqual(chmod(url.path, 0o644), 0)
        XCTAssertEqual(chmod(earlierRotation.path, 0o644), 0)
        let log = AutomationAuditLog(fileURL: url)
        record(log, "first")
        XCTAssertEqual(try mode(url), 0o600, "a log left readable by others is closed before it is written")
        XCTAssertEqual(try mode(earlierRotation), 0o600, "so is the rotated log from an earlier version")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8).split(separator: "\n").count, 2)

        try Data(count: AutomationAuditLog.maximumFileBytes).write(to: url)
        XCTAssertEqual(chmod(url.path, 0o666), 0)
        record(log, "second")
        let rotated = url.appendingPathExtension("1")
        XCTAssertEqual(try mode(rotated), 0o600, "the rotated file is not left readable either")
        XCTAssertEqual(try mode(url), 0o600)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8).split(separator: "\n").count, 1)
    }

    func testAuditLogWritesOnlyToARegularFileItOwns() throws {
        // A folder where the log should be: nothing is written and nothing is removed.
        let folder = fixture.root.appendingPathComponent("folder.jsonl", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let inFolder = AutomationAuditLog(fileURL: folder)
        record(inFolder, "m")
        XCTAssertEqual(inFolder.entries.count, 1, "the in-memory log keeps working")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])

        // A FIFO must neither block the caller nor receive the log.
        let fifo = fixture.root.appendingPathComponent("fifo.jsonl")
        XCTAssertEqual(mkfifo(fifo.path, 0o644), 0)
        let piped = AutomationAuditLog(fileURL: fifo)
        let done = expectation(description: "record returns")
        Thread.detachNewThread {
            piped.record(client: "c", processID: 1, method: "m", tier: "", target: "", outcome: "ok")
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(try mode(fifo), 0o644, "a file that is not the log is left as it was")

        // An oversized log reached through a symbolic link is neither rotated nor written.
        let target = fixture.root.appendingPathComponent("target.bin")
        try Data(count: AutomationAuditLog.maximumFileBytes).write(to: target)
        XCTAssertEqual(chmod(target.path, 0o644), 0)
        let link = fixture.root.appendingPathComponent("link.jsonl")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        record(AutomationAuditLog(fileURL: link), "m")
        XCTAssertEqual(try mode(target), 0o644)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), target.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: link.appendingPathExtension("1").path))
    }
}

/// Reports the folder `prefix` as a different volume, so a move into it copies and then removes.
private struct OtherVolumeCapabilities: FileSystemCapabilities {
    let prefix: String
    func volumeIdentifier(for url: URL) throws -> UInt64 { url.path == prefix || url.path.hasPrefix(prefix + "/") ? 2 : 1 }
    func cloneFile(from source: URL, to destination: URL) throws -> Bool { false }
}

/// A remote that accepts every upload and runs a hook when one has finished.
private actor UploadHookFileSystem: RemoteFileSystem {
    private let afterUpload: @Sendable () -> Void
    init(afterUpload: @escaping @Sendable () -> Void) { self.afterUpload = afterUpload }
    func list(path: String) async throws -> [RemoteEntry] { [] }
    func download(from remotePath: String, to localURL: URL, conflict: RemoteConflictPolicy,
                  progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome { .completed }
    func upload(from localURL: URL, to remotePath: String, conflict: RemoteConflictPolicy,
                progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
        afterUpload()
        return .completed
    }
    func makeDirectory(path: String) async throws {}
    func delete(path: String, isDirectory: Bool) async throws {}
    func rename(from sourcePath: String, to destinationPath: String) async throws {}
    func disconnect() async {}
}

/// A remote file system whose rename refuses an occupied name, as SFTP's does.
private actor RenameStubFileSystem: RemoteFileSystem {
    private var files: Set<String>
    private let folders: Set<String>
    private(set) var log: [String] = []

    init(files: Set<String>, folders: Set<String>) {
        self.files = files
        self.folders = folders
    }

    private func name(_ path: String) -> String { (path as NSString).lastPathComponent }

    func list(path: String) async throws -> [RemoteEntry] {
        (files.map { ($0, false) } + folders.map { ($0, true) }).map {
            RemoteEntry(name: $0.0, isDirectory: $0.1, isSymlink: false, size: nil, modified: nil, permissions: nil)
        }
    }
    func download(from remotePath: String, to localURL: URL, conflict: RemoteConflictPolicy,
                  progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome { .completed }
    func upload(from localURL: URL, to remotePath: String, conflict: RemoteConflictPolicy,
                progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome { .completed }
    func makeDirectory(path: String) async throws {}
    func delete(path: String, isDirectory: Bool) async throws {
        log.append("delete \(path)")
        files.remove(name(path))
    }
    func rename(from sourcePath: String, to destinationPath: String) async throws {
        guard !files.contains(name(destinationPath)), !folders.contains(name(destinationPath)) else {
            throw RemoteFileSystemError.conflict(destinationPath)
        }
        log.append("rename \(sourcePath) \(destinationPath)")
        files.remove(name(sourcePath))
        files.insert(name(destinationPath))
    }
    func disconnect() async {}
}

/// Records conflicts a resolver was asked about, from any thread.
final class ConflictLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [PaneFileConflict] = []
    func add(_ conflict: PaneFileConflict) { lock.lock(); stored.append(conflict); lock.unlock() }
    var conflicts: [PaneFileConflict] { lock.lock(); defer { lock.unlock() }; return stored }
}
