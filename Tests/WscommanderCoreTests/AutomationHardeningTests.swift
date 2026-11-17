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

    func testRemoteRenameOntoAnExistingNameAsksAndReplacesOnlyAFileTheUserApproved() async throws {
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

        let replaced = await operations.perform(.rename(source, to: "kept.txt"), resolveConflict: resolver(.replace))
        XCTAssertEqual(replaced.items.map(\.outcome), [.completed])
        log = await remote.log
        XCTAssertEqual(log, ["delete /kept.txt", "rename /old.txt /kept.txt"])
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
