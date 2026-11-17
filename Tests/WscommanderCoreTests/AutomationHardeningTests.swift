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
