import Darwin
import Foundation
import XCTest
@testable import WscommanderCore

/// A scripted app for automation dispatcher, socket, and bridge tests.
final class FakeAutomationHost: AutomationHost, @unchecked Sendable {
    struct Submission {
        let submission: AutomationSubmission
        let confirmation: AutomationConfirmation?
        let client: String
        let events: AutomationOperationEvents
    }

    private let lock = NSLock()
    private var storedSubmissions: [Submission] = []
    private var storedCalls: [String] = []
    var paneLocation = PaneLocation.local(URL(fileURLWithPath: "/tmp/left", isDirectory: true))
    var entries: [PaneEntry] = []
    var selection: [PaneEntry] = []
    var listings: [String: [PaneEntry]] = [:]
    var profiles: [AutomationRemoteProfile] = []
    var live: [AutomationLiveOperation] = []
    var commandIDs: [String] = ["navigation.refresh", "file.copy", "file.trash", "pane.open"]
    /// Thrown by every call into the app while set.
    var failure: Error?
    /// How long `list` takes, to exercise cancellation.
    var listDelay: TimeInterval = 0
    /// While set, `workspaceState` does not return until the semaphore is signalled.
    var workspaceStateGate: DispatchSemaphore?
    /// A call named here (`remoteProfiles`, `liveOperations`, `commands`, `submit`) does not
    /// return until its semaphore is signalled.
    var gates: [String: DispatchSemaphore] = [:]
    /// While set, `runCommand` works like the app: it asks `authorize` in a later turn, outside
    /// the request's task, after this semaphore was signalled, and only then counts as invoked.
    var commandTurnGate: DispatchSemaphore?

    var submissions: [Submission] { lock.lock(); defer { lock.unlock() }; return storedSubmissions }
    var calls: [String] { lock.lock(); defer { lock.unlock() }; return storedCalls }

    private func record(_ call: String) throws {
        lock.lock()
        storedCalls.append(call)
        lock.unlock()
        if let failure { throw failure }
    }

    /// Holds the call like the app's main actor would: it does not notice a cancelled caller.
    private func hold(_ call: String) async {
        guard let gate = gates[call] else { return }
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async { gate.wait(); continuation.resume() }
        }
    }

    private func store(_ submission: Submission) {
        lock.lock()
        storedSubmissions.append(submission)
        lock.unlock()
    }

    static func entry(_ name: String, in folder: String = "/tmp/left", kind: PaneEntryKind = .file, size: UInt64? = 3) -> PaneEntry {
        let url = URL(fileURLWithPath: folder).appendingPathComponent(name)
        return PaneEntry(id: .local(url.path), reference: .local(url), name: name, kind: kind, size: size,
                         modifiedAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    static func key(_ location: PaneLocation) -> String { AutomationPath.json(location).serializedString }

    private func paneState(_ side: AutomationPaneSide) -> AutomationPaneState {
        AutomationPaneState(side: side, isActive: side == .left, location: paneLocation, displayPath: "/tmp/left",
                            tabs: [AutomationTabState(location: paneLocation, displayPath: "/tmp/left", isActive: true)],
                            viewMode: .full, sort: .nameAscending, showsHiddenFiles: false, listingGeneration: 3,
                            isLoading: false, entryCount: entries.count, cursor: entries.first,
                            selectionCount: selection.count, capabilities: .localWritable, connection: .notApplicable,
                            status: "ready")
    }

    func appInfo() async -> AutomationAppInfo { AutomationAppInfo(name: "WS Commander", version: "9.9", build: "7") }

    func workspaceState() async throws -> AutomationWorkspaceState {
        try record("workspaceState")
        if let gate = workspaceStateGate {
            // The app answers on the main actor and does not notice a cancelled caller.
            await withCheckedContinuation { continuation in
                DispatchQueue.global().async { gate.wait(); continuation.resume() }
            }
        }
        return AutomationWorkspaceState(active: .left, left: paneState(.left), right: paneState(.right))
    }

    func paneEntries(_ pane: AutomationPaneSelector) async throws -> (location: PaneLocation, entries: [PaneEntry]) {
        try record("paneEntries:\(pane.rawValue)")
        return (paneLocation, entries)
    }

    func paneSelection(_ pane: AutomationPaneSelector) async throws -> (cursor: PaneEntry?, entries: [PaneEntry]) {
        try record("paneSelection:\(pane.rawValue)")
        return (entries.first, selection)
    }

    func list(_ location: PaneLocation) async throws -> [PaneEntry] {
        try record("list:\(Self.key(location))")
        if listDelay > 0 { try await Task.sleep(nanoseconds: UInt64(listDelay * 1_000_000_000)) }
        guard let listing = listings[Self.key(location)] else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoSuchFileError)
        }
        return listing
    }

    func navigate(_ pane: AutomationPaneSelector, to target: AutomationNavigationTarget, selecting name: String?,
                  timeout: TimeInterval) async throws -> (state: AutomationPaneState, changed: Bool) {
        let description: String
        switch target {
        case .location(let location): description = "location:\(Self.key(location))"
        case .action(let action): description = "action:\(action.rawValue)"
        }
        try record("navigate:\(pane.rawValue):\(description):\(name ?? "-"):\(timeout)")
        if case .location(let location) = target { paneLocation = location }
        return (paneState(.left), true)
    }

    func activate(_ pane: AutomationPaneSelector) async throws -> AutomationPaneSide {
        try record("activate:\(pane.rawValue)")
        return .right
    }

    func select(_ pane: AutomationPaneSelector, mode: AutomationSelectionMode, names: [String],
                pattern: String?) async throws -> AutomationSelectionResult {
        try record("select:\(pane.rawValue):\(mode.rawValue):\(names.joined(separator: ",")):\(pattern ?? "-")")
        return AutomationSelectionResult(selected: names, missing: [], cursor: entries.first)
    }

    func openTab(_ pane: AutomationPaneSelector, at location: PaneLocation?, timeout: TimeInterval) async throws -> AutomationPaneState {
        try record("openTab:\(pane.rawValue)")
        return paneState(.left)
    }

    func closeTab(_ pane: AutomationPaneSelector, index: Int?) async throws -> AutomationPaneState {
        try record("closeTab:\(pane.rawValue):\(index.map(String.init) ?? "-")")
        return paneState(.left)
    }

    func selectTab(_ pane: AutomationPaneSelector, index: Int, timeout: TimeInterval) async throws -> AutomationPaneState {
        try record("selectTab:\(pane.rawValue):\(index)")
        return paneState(.left)
    }

    func submit(_ submission: AutomationSubmission, confirmation: AutomationConfirmation?, client: String,
                events: AutomationOperationEvents) async throws {
        try record("submit")
        await hold("submit")
        // Like the app: an unconfirmed submission is checked once more and gets its queue row at once.
        if confirmation == nil { try events.authorize() }
        store(Submission(submission: submission, confirmation: confirmation, client: client, events: events))
        if confirmation == nil { enqueue(submission.id) }
    }

    /// The user answers the confirmation sheet of the latest submission with Trash or Delete.
    /// Like the app, a request that may no longer run is reported as declined and gets no queue row.
    func confirmLatestSubmission() {
        guard let latest = submissions.last else { return }
        do {
            try latest.events.authorize()
            latest.events.confirmed()
            enqueue(latest.submission.id)
        } catch {
            latest.events.declined()
        }
    }

    func enqueue(_ id: UUID, state: FileOperationQueueState = .queued) {
        live.append(AutomationLiveOperation(
            id: id, title: "row \(live.count)", state: state,
            progress: FileOperationProgress(completedItems: 0, totalItems: 1, currentPath: nil, bytesCopied: 0),
            bytesPerSecond: nil
        ))
    }

    func liveOperations() async throws -> [AutomationLiveOperation] {
        try record("liveOperations")
        await hold("liveOperations")
        return live
    }

    func control(_ id: UUID, action: AutomationOperationAction, authorize: @escaping AutomationAuthorization) async throws -> Bool {
        try authorize()
        try record("control:\(action.rawValue)")
        return true
    }

    func commands() async throws -> [AutomationCommandInfo] {
        try record("commands")
        await hold("commands")
        return commandIDs.map { AutomationCommandInfo(id: CommandID($0), title: $0, category: .file, isAvailable: true) }
    }

    func runCommand(_ id: CommandID, authorize: @escaping AutomationAuthorization) async throws {
        if let gate = commandTurnGate {
            try record("runCommand-waiting:\(id.rawValue)")
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                DispatchQueue.global().async {
                    gate.wait()
                    continuation.resume(with: Result { try authorize() })
                }
            }
        } else {
            try authorize()
        }
        try record("runCommand:\(id.rawValue)")
    }

    func remoteProfiles() async throws -> [AutomationRemoteProfile] {
        try record("remoteProfiles")
        await hold("remoteProfiles")
        return profiles
    }
}

final class AutomationPermissionsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: AutomationPermissions
    init(_ value: AutomationPermissions) { self.value = value }
    func get() -> AutomationPermissions { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ newValue: AutomationPermissions) { lock.lock(); value = newValue; lock.unlock() }
}

/// A scratch folder with two folders and a few files, removed when the test ends.
///
/// The folder is always `/tmp/wsc-auto.<8 hex digits>`, built from a string this type composes
/// itself, and removal refuses any other path. An earlier version derived the path from a C
/// pointer; when that produced an empty string the "scratch folder" was the current directory
/// and teardown deleted it. Do not derive this path from the environment, the current directory,
/// or a C buffer.
struct AutomationFixture {
    let root: URL
    var left: URL { root.appendingPathComponent("left", isDirectory: true) }
    var right: URL { root.appendingPathComponent("right", isDirectory: true) }
    var file: URL { left.appendingPathComponent("a.txt") }
    var archive: URL { left.appendingPathComponent("a.zip") }

    static func isScratchPath(_ path: String) -> Bool {
        path.range(of: "^/tmp/wsc-auto\\.[0-9a-f]{8}$", options: .regularExpression) != nil
    }

    /// Removes a scratch folder; does nothing unless the path is one this type creates and is
    /// a real directory owned by the current user.
    static func remove(_ path: String) {
        guard isScratchPath(path) else { return }
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid() else { return }
        try? FileManager.default.removeItem(atPath: path)
    }

    init(_ testCase: XCTestCase) throws {
        // A short path keeps the Unix socket inside the sun_path limit.
        let path = "/tmp/wsc-auto." + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased()
        guard Self.isScratchPath(path), mkdir(path, 0o700) == 0 else { throw CocoaError(.fileWriteUnknown) }
        testCase.addTeardownBlock { AutomationFixture.remove(path) }
        root = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(atPath: path + "/left", withIntermediateDirectories: false)
        try FileManager.default.createDirectory(atPath: path + "/right", withIntermediateDirectories: false)
        try Data("alpha\nbeta\n".utf8).write(to: URL(fileURLWithPath: path + "/left/a.txt"))
        try Data("PK\u{05}\u{06}".utf8 + [UInt8](repeating: 0, count: 18)).write(to: URL(fileURLWithPath: path + "/left/a.zip"))
    }

    static func local(_ url: URL) -> JSONValue { ["type": "local", "path": .string(url.path)] }
    var socketURL: URL { root.appendingPathComponent("ipc", isDirectory: true).appendingPathComponent("api.sock") }

    /// Parameters each method accepts against this fixture and a `FakeAutomationHost`.
    func validParameters(for method: AutomationMethod, searchID: UUID, operationID: UUID) -> JSONValue {
        let file = Self.local(self.file), left = Self.local(self.left), right = Self.local(self.right)
        switch method {
        case .hello: return ["client": ["name": "Tester", "version": "1"], "apiVersion": 1]
        case .methods, .appState, .operationList, .commandList, .remoteProfiles: return [:]
        case .paneList: return ["pane": "left"]
        case .paneSelection: return ["pane": "active"]
        case .fileInfo, .fileReadText, .checksumCompute: return ["path": file]
        case .searchStart: return ["roots": [left], "name": "*.txt"]
        case .searchResults, .searchStop: return ["searchId": .string(searchID.uuidString)]
        case .compareDirectories: return ["left": left, "right": right]
        case .operationStatus: return ["operationId": .string(operationID.uuidString)]
        case .paneNavigate: return ["pane": "left", "location": right]
        case .paneActivate: return ["pane": "right"]
        case .paneSelect: return ["pane": "left", "mode": "replace", "names": ["a.txt"]]
        case .tabOpen, .tabClose: return ["pane": "left"]
        case .tabSelect: return ["pane": "left", "index": 0]
        case .operationCopy, .operationMove: return ["sources": [file], "destination": right]
        case .operationRename: return ["path": file, "newName": "b.txt"]
        case .operationMkdir: return ["parent": left, "name": "new"]
        case .operationPack: return ["sources": [file], "destination": right, "name": "out"]
        case .operationExtract: return ["archives": [Self.local(archive)], "destination": right]
        case .operationTrash, .operationDelete: return ["paths": [file]]
        case .operationControl: return ["operationId": .string(operationID.uuidString), "action": "pause"]
        case .commandRun: return ["id": "navigation.refresh"]
        }
    }
}

final class AutomationFixtureSafetyTests: XCTestCase {
    func testOnlyAComposedScratchPathIsEverRemoved() throws {
        for path in ["", ".", "..", "/", "/tmp", "/tmp/", "/tmp/wsc-auto.", "/tmp/wsc-auto.12345678/", "/tmp/wsc-auto.1234567",
                     "/tmp/wsc-auto.123456789", "/tmp/wsc-auto.ABCDEF12", "/tmp/wsc-auto.12345678/left", "tmp/wsc-auto.12345678",
                     "/private/tmp/wsc-auto.12345678", "/tmp/../tmp/wsc-auto.12345678", FileManager.default.currentDirectoryPath,
                     NSHomeDirectory()] {
            XCTAssertFalse(AutomationFixture.isScratchPath(path), path)
        }
        XCTAssertTrue(AutomationFixture.isScratchPath("/tmp/wsc-auto.0a1b2c3d"))

        let workingDirectory = FileManager.default.currentDirectoryPath
        AutomationFixture.remove("")
        AutomationFixture.remove(".")
        AutomationFixture.remove(workingDirectory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: workingDirectory), "the current directory is never a scratch folder")

        let fixture = try AutomationFixture(self)
        XCTAssertTrue(AutomationFixture.isScratchPath(fixture.root.path))
        XCTAssertNotEqual(fixture.root.path, workingDirectory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.file.path))
        XCTAssertEqual(fixture.file.path, fixture.root.path + "/left/a.txt")
        // A symbolic link with a scratch-shaped name is left alone.
        let link = "/tmp/wsc-auto.ffffffff"
        if symlink(fixture.left.path, link) == 0 {
            AutomationFixture.remove(link)
            XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.file.path))
            XCTAssertEqual(unlink(link), 0)
        }
        AutomationFixture.remove(fixture.root.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.root.path))
    }
}

/// `XCTUnwrap` takes an autoclosure, which cannot contain `await`.
func unwrapped<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) throws -> T {
    try XCTUnwrap(value, file: file, line: line)
}

extension Result where Success == JSONValue, Failure == AutomationError {
    var value: JSONValue? { try? get() }
    var errorCode: AutomationErrorCode? {
        if case .failure(let error) = self { return error.code }
        return nil
    }
    var errorMessage: String? {
        if case .failure(let error) = self { return error.message }
        return nil
    }
}
