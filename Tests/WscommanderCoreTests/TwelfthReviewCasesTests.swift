import Darwin
import Foundation
import XCTest
@testable import WscommanderCore

/// The reviewed cases of the twelfth review (QA-A: authority and the allow-list, and the lead
/// about metadata written by path), and the cases of the merge with the remote-session work.
/// What each test did before its fix is said at the test.
final class TwelfthReviewCasesTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: "/tmp/wsc-r12-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDown() {
        guard root.path.hasPrefix("/tmp/wsc-r12-") else { return }
        try? FileManager.default.removeItem(at: root)
    }

    private func dispatcher(commands: [String] = []) -> (AutomationDispatcher, FakeAutomationHost, AutomationSession) {
        let host = FakeAutomationHost()
        host.commandIDs = commands
        let dispatcher = AutomationDispatcher(host: host, permissions: { AutomationPermissions(mutations: true, unattendedDestructive: true) },
                                              auditLog: AutomationAuditLog(fileURL: nil), homeDirectory: root.path)
        return (dispatcher, host, AutomationSession(dispatcher: dispatcher, processID: 4242))
    }

    private func call(_ method: String, _ params: JSONValue, _ dispatcher: AutomationDispatcher,
                      _ session: AutomationSession) async -> Result<JSONValue, AutomationError> {
        await dispatcher.perform(AutomationRequest(id: .int(1), method: method, params: params), session: session)
    }

    private func failures(_ report: PaneOperationReport?) -> [String] {
        (report?.items ?? []).compactMap { if case .failed(let message) = $0.outcome { message } else { nil } }
    }

    // MARK: Finding 1. No command of run_command hands a file to WebKit or Quick Look

    /// The Lister's Web mode loads the file into WebKit, which runs its scripts and requests
    /// what it refers to; Quick Look (the Lister's Preview mode, the Quick Look panel, the Quick
    /// View pane) runs no scripts but requests an HTML file's stylesheets and images, also from
    /// the network. Before the fix all four were on the allow-list and were invoked.
    func testFinding1TheCommandsThatShowAFileWithWebKitOrQuickLookAreRefused() async throws {
        let rendering = ["lister.modeWeb", "lister.modePreview", "view.quickLook", "view.quickViewPane"]
        let registered = Set(BuiltInCommands.definitions.map(\.id.rawValue))
        let (dispatcher, host, session) = dispatcher(commands: rendering + ["lister.modeText"])
        defer { dispatcher.shutdown() }

        for id in rendering {
            XCTAssertTrue(registered.contains(id), "\(id) is not a command any more")
            let reply = await call("command.run", ["id": .string(id)], dispatcher, session)
            XCTAssertEqual(reply.errorCode, .commandUnavailable, id)
            XCTAssertTrue(reply.errorMessage?.contains("network") == true, "\(id): \(reply.errorMessage ?? "invoked")")
        }
        XCTAssertEqual(host.calls.filter { $0.hasPrefix("runCommand") }, [], "a command that renders with network access was invoked")
        // The modes this process draws itself stay available.
        let text = await call("command.run", ["id": "lister.modeText"], dispatcher, session)
        XCTAssertNotNil(text.value, "\(text)")
        let commands = await call("command.list", [:], dispatcher, session)
        let listed = try XCTUnwrap(commands.value?["commands"]?.arrayValue)
        for id in rendering {
            XCTAssertEqual(listed.first { $0["id"]?.stringValue == id }?["automation"], "denied", id)
        }
    }

    /// Next File, Previous File, and Reload stay on the allow-list, and the Lister picks a mode
    /// for the file by itself. For a file a client chose it picks only a mode this process
    /// draws from the file's bytes. Before the fix there was no such rule: an HTML sibling
    /// opened in Web mode and a PDF in Quick Look (`inertMode` did not exist).
    func testFinding1AFileAClientChoseIsShownAsTextHexOrImageOnly() {
        func shown(_ name: String, prefix: Data? = nil) -> ListerFormat {
            ListerFormatClassifier.inertMode(for: ListerFormatClassifier.mode(for: URL(fileURLWithPath: "/tmp/" + name), prefix: prefix))
        }
        for name in ["page.html", "page.htm", "page.xhtml", "PAGE.HTML"] {
            XCTAssertEqual(ListerFormatClassifier.mode(for: URL(fileURLWithPath: "/tmp/" + name)), .web, name)
            XCTAssertEqual(shown(name), .text, name)
        }
        for name in ["document.pdf", "movie.mp4", "letter.docx", "notes.rtf", "slides.key"] {
            XCTAssertEqual(ListerFormatClassifier.mode(for: URL(fileURLWithPath: "/tmp/" + name)), .preview, name)
            XCTAssertEqual(shown(name), .hex, name)
        }
        XCTAssertEqual(shown("unknown", prefix: Data("%PDF-1.7".utf8)), .hex)
        XCTAssertEqual(shown("picture.png"), .image)
        XCTAssertEqual(shown("notes.txt"), .text)
        XCTAssertEqual(shown("binary.bin", prefix: Data([0, 1, 2])), .hex)
        for mode in [ListerFormat.text, .image, .preview, .web, .hex] {
            let inert = ListerFormatClassifier.inertMode(for: mode)
            XCTAssertTrue(inert != .web && inert != .preview, "\(mode) is shown as \(inert)")
        }
    }

    // MARK: Finding 2. A client controls only operations that were queued through the API

    /// The reviewed case: the user paused an operation of their own, and a client resumed it
    /// with `control_operation`. The operation then ran as the user's, with no permission that
    /// a switch withdraws and no authority that stops it. Before the fix every action on a
    /// user's row was accepted and reached the app.
    func testFinding2AClientCannotResumePauseCancelOrRemoveAnOperationTheUserStarted() async throws {
        let (dispatcher, host, session) = dispatcher()
        defer { dispatcher.shutdown() }
        let userID = UUID()
        host.enqueue(userID, state: .paused)

        for action in AutomationOperationAction.allCases {
            let reply = await call("operation.control", ["operationId": .string(userID.uuidString), "action": .string(action.rawValue)],
                                   dispatcher, session)
            XCTAssertEqual(reply.errorCode, .permissionDenied, "\(action.rawValue): \(reply)")
            XCTAssertTrue(reply.errorMessage?.contains("not started through automation") == true,
                          "\(action.rawValue): \(reply.errorMessage ?? "accepted")")
        }
        XCTAssertEqual(host.calls.filter { $0.hasPrefix("control") }, [], "a control of the user's operation reached the app")

        // The row stays readable, as the user's.
        let operations = await call("operation.list", [:], dispatcher, session)
        let listed = try XCTUnwrap(operations.value?["operations"]?.arrayValue)
        XCTAssertEqual(listed.map { $0["origin"]?.stringValue }, ["user"])
        XCTAssertEqual(listed.first?["state"], "paused")
        let status = await call("operation.status", ["operationId": .string(userID.uuidString)], dispatcher, session)
        XCTAssertEqual(status.value?["origin"], "user")
    }

    /// An operation a client queued is controlled as before, by that client or another one.
    func testFinding2AnOperationQueuedThroughTheAPIIsStillControlled() async throws {
        let (dispatcher, host, session) = dispatcher()
        defer { dispatcher.shutdown() }
        let source = root.appendingPathComponent("a.txt"), target = root.appendingPathComponent("target", isDirectory: true)
        try Data("a".utf8).write(to: source)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        let copy = await call("operation.copy", ["sources": [["type": "local", "path": .string(source.path)]],
                                                 "destination": ["type": "local", "path": .string(target.path)]], dispatcher, session)
        let id = try XCTUnwrap(copy.value?["operationId"]?.stringValue, "\(copy)")

        let other = AutomationSession(dispatcher: dispatcher, processID: 4343)
        for (action, client) in [("pause", session), ("resume", other), ("cancel", session)] {
            let reply = await call("operation.control", ["operationId": .string(id), "action": .string(action)], dispatcher, client)
            XCTAssertEqual(reply.value?["accepted"], true, "\(action): \(reply)")
            XCTAssertEqual(reply.value?["operation"]?["origin"], "api")
        }
        XCTAssertEqual(host.calls.filter { $0.hasPrefix("control") }, ["control:pause", "control:resume", "control:cancel"])
    }

    // MARK: Finding 3. Nothing reconnects a profile the user disconnected

    /// A server that records every request it gets, and which of them arrived after the user
    /// disconnected. `refusesListing` is a server that does not let the client in.
    private actor RecordingServer: RemoteFileSystem {
        private(set) var requests: [String] = []
        private(set) var disconnects = 0
        private var refusesListing = false
        private var files: Set<String> = ["/dest/old.txt"]

        func refuseListing() { refusesListing = true }

        func list(path: String) async throws -> [RemoteEntry] {
            requests.append("list \(path)")
            if refusesListing { throw RemoteFileSystemError.authenticationFailed }
            return files.filter { ($0 as NSString).deletingLastPathComponent == path }.sorted().map {
                RemoteEntry(name: ($0 as NSString).lastPathComponent, isDirectory: false, isSymlink: false, size: 3, modified: nil, permissions: nil)
            }
        }
        func download(from remotePath: String, to localURL: URL, conflict: RemoteConflictPolicy,
                      progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
            requests.append("download \(remotePath)")
            return .completed
        }
        func upload(from localURL: URL, to remotePath: String, conflict: RemoteConflictPolicy,
                    progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
            requests.append("upload \(remotePath)")
            files.insert(remotePath)
            return .completed
        }
        func makeDirectory(path: String) async throws { requests.append("mkdir \(path)") }
        func delete(path: String, isDirectory: Bool) async throws { requests.append("delete \(path)"); files.remove(path) }
        func rename(from sourcePath: String, to destinationPath: String) async throws { requests.append("rename \(sourcePath)") }
        func renameAcceptingUnconfirmedName(from sourcePath: String, to destinationPath: String) async throws {
            requests.append("renameAccepting \(sourcePath)")
        }
        func canReplaceUploadedFile() async -> Bool { requests.append("canReplaceUploadedFile"); return false }
        func canRenameReplacingFile() async -> Bool { requests.append("canRenameReplacingFile"); return true }
        func renameReplacingFile(from sourcePath: String, to destinationPath: String) async throws {
            requests.append("renameReplacing \(sourcePath)")
        }
        func contentDigest(of path: String) async throws -> RemoteContentDigest? {
            requests.append("digest \(path)")
            return RemoteContentDigest(algorithm: .sha256, hexadecimal: String(repeating: "ab", count: 32))
        }
        func content(of path: String, equals localURL: URL) async throws -> Bool { requests.append("compare \(path)"); return true }
        func disconnect() async { disconnects += 1 }
    }

    private actor Factory {
        private(set) var made = 0
        private var next: [any RemoteFileSystem]
        init(_ servers: [any RemoteFileSystem]) { next = servers }
        func make() -> any RemoteFileSystem {
            made += 1
            return next.count > 1 ? next.removeFirst() : next[0]
        }
    }

    private let profile = RemoteConnectionProfile(id: "r12", host: "example.test", username: "user", protocolKind: .sftp)

    /// Every mutation a client can queue on a server, each as an operation of its own.
    private func remoteMutations() throws -> [(name: String, operation: PaneOperation)] {
        let upload = root.appendingPathComponent("upload.txt")
        try Data("new".utf8).write(to: upload)
        let old = PaneEntryReference.remote(profileID: profile.id, path: "/dest/old.txt")
        let destination = PaneLocation.remote(profileID: profile.id, path: "/dest")
        return [("copy", .copy([.local(upload)], to: destination)),
                ("mkdir", .createDirectory(named: "new", in: destination)),
                ("rename", .rename(old, to: "renamed.txt")),
                ("delete", .delete([old]))]
    }

    /// Queues the mutations as an automation API client's while the queue is paused, runs
    /// `whileQueued`, resumes, and returns each operation's report.
    private func runQueuedAfter(_ provider: RemotePaneLocationProvider,
                                _ whileQueued: () async -> Void) async throws -> [(name: String, row: QueuedPaneOperationSnapshot?)] {
        let queue = PaneOperationQueue(executor: PaneFileOperations(remote: provider), resolveConflict: { _ in .replace })
        let authority = OperationAuthority(permissions: { AutomationPermissions(mutations: true, unattendedDestructive: true) },
                                           removesUnattended: true)
        await queue.pause()
        var ids: [(String, UUID)] = []
        for mutation in try remoteMutations() {
            ids.append((mutation.name, await queue.enqueue(mutation.operation, id: mutation.operation.id, mayStart: { true }, authority: authority)))
        }
        await whileQueued()
        await queue.resume()
        for (_, id) in ids { await queue.waitUntilFinished(id) }
        let rows = await queue.snapshot().operations
        return ids.map { name, id in (name, rows.first { $0.id == id }) }
    }

    /// The reviewed case: a client queued changes on a connected server, the user disconnected
    /// while they waited, and they were resumed. Before the merge the first of them looked the
    /// profile up, got a new session, and changed the server. Now none of them opens a
    /// connection and each fails with a message that says why.
    func testFinding3QueuedAPIMutationsDoNotReconnectAfterTheUserDisconnected() async throws {
        let server = RecordingServer()
        let factory = Factory([server])
        let provider = RemotePaneLocationProvider(profiles: [profile]) { _ in await factory.make() }
        try await provider.connect(profileID: profile.id)
        let before = await server.requests

        let results = try await runQueuedAfter(provider) { await provider.disconnect(profileID: profile.id) }

        for (name, row) in results {
            XCTAssertEqual(row?.state, .failed(String(localized: "Operation failed", bundle: .main, comment: "Queued operation state.")), name)
            XCTAssertTrue(failures(row?.report).contains { $0.contains("Remote location disconnected.") },
                          "\(name): \(String(describing: row?.report))")
        }
        let made = await factory.made, after = await server.requests
        XCTAssertEqual(made, 1, "a queued operation opened a new session after Disconnect")
        XCTAssertEqual(after, before, "a request reached the server after Disconnect")
        let state = await provider.connectionState(profileID: profile.id)
        XCTAssertEqual(state, .disconnected)
    }

    /// Disconnect, then a Connect that does not get in: the clients open their transport on
    /// their first request, so the session the Connect made had connected to nothing. Before
    /// the fix it stayed the profile's session, the profile counted as connected, and the
    /// queued operations, resumed, sent their requests through it: each of them would have
    /// opened the connection the user did not get.
    func testFinding3AFailedConnectLeavesTheProfileDisconnectedForQueuedOperations() async throws {
        let server = RecordingServer(), refusing = RecordingServer()
        await refusing.refuseListing()
        let factory = Factory([server, refusing])
        let provider = RemotePaneLocationProvider(profiles: [profile]) { _ in await factory.make() }
        try await provider.connect(profileID: profile.id)

        let results = try await runQueuedAfter(provider) {
            await provider.disconnect(profileID: self.profile.id)
            do {
                try await provider.connect(profileID: self.profile.id)
                XCTFail("the server that refuses the client was connected")
            } catch {}
        }

        for (name, row) in results {
            XCTAssertTrue(failures(row?.report).contains { $0.contains("Remote location disconnected.") },
                          "\(name): \(String(describing: row?.report))")
        }
        let sent = await refusing.requests, closed = await refusing.disconnects
        XCTAssertEqual(sent, ["list /"], "requests were sent through the session of a Connect that failed")
        XCTAssertEqual(closed, 1, "the session of the failed Connect was not closed")
        let state = await provider.connectionState(profileID: profile.id)
        XCTAssertNotEqual(state, .connected, "a profile whose Connect failed counts as connected")
        do {
            _ = try await provider.list(.remote(profileID: profile.id, path: "/"))
            XCTFail("a listing opened a session after the failed Connect")
        } catch {}
        let made = await factory.made
        XCTAssertEqual(made, 2, "one session for the first Connect and one for the failed one")
    }

    /// A Connect that succeeds after a Disconnect is the user's decision: operations run again.
    func testFinding3AnExplicitConnectLetsQueuedOperationsRunAgain() async throws {
        let first = RecordingServer(), second = RecordingServer()
        let factory = Factory([first, second])
        let provider = RemotePaneLocationProvider(profiles: [profile]) { _ in await factory.make() }
        try await provider.connect(profileID: profile.id)

        let results = try await runQueuedAfter(provider) {
            await provider.disconnect(profileID: self.profile.id)
            try? await provider.connect(profileID: self.profile.id)
        }

        let mkdir = results.first { $0.name == "mkdir" }?.row
        XCTAssertEqual(mkdir?.state, .completed, "\(String(describing: mkdir?.report))")
        let old = await first.requests, new = await second.requests
        XCTAssertEqual(old, ["list /"], "the session that was disconnected was used again")
        XCTAssertTrue(new.contains("mkdir /dest/new"), "\(new)")
    }

    // MARK: The merge. The authority and the Disconnect both apply to an operation's session

    /// An operation's session is `AuthorizedRemoteFileSystem(base: RemotePaneSession(client))`.
    /// Every request reaches the client itself: the merged `RemotePaneSession` forwarded six
    /// requirements and left the five this branch added to the protocol's defaults, which
    /// answer "no atomic replacement" and "no digest" for every server and compare by
    /// downloading. After Disconnect every one of them is refused without reaching the client.
    func testTheMergeEveryRequestGoesThroughTheSessionAndIsRefusedAfterDisconnect() async throws {
        let server = RecordingServer()
        let provider = RemotePaneLocationProvider(profiles: [profile]) { _ in server }
        let session = try await provider.sessionForOperation(profileID: profile.id, profile: profile)
        let local = root.appendingPathComponent("local.txt")
        try Data("x".utf8).write(to: local)

        let canReplace = await session.canRenameReplacingFile()
        XCTAssertTrue(canReplace, "the session answered for the client that it cannot replace")
        let digest = try await session.contentDigest(of: "/dest/old.txt")
        XCTAssertNotNil(digest, "the session answered for the client that it has no digest")
        let equal = try await session.content(of: "/dest/old.txt", equals: local)
        XCTAssertTrue(equal)
        try await session.renameReplacingFile(from: "/dest/a", to: "/dest/old.txt")
        try await session.renameAcceptingUnconfirmedName(from: "/dest/a", to: "/dest/b")
        let replacesUploads = await session.canReplaceUploadedFile()
        XCTAssertFalse(replacesUploads, "the session answered for the client that an upload can replace a file")
        let forwarded = await server.requests
        XCTAssertEqual(forwarded, ["canRenameReplacingFile", "digest /dest/old.txt", "compare /dest/old.txt",
                                   "renameReplacing /dest/a", "renameAccepting /dest/a", "canReplaceUploadedFile"])

        await provider.disconnect(profileID: profile.id)
        func refused(_ name: String, _ request: () async throws -> Void) async {
            do {
                try await request()
                XCTFail("\(name) was carried out after Disconnect")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("Remote location disconnected."), "\(name): \(error)")
            }
        }
        await refused("list") { _ = try await session.list(path: "/dest") }
        await refused("upload") { _ = try await session.upload(from: local, to: "/dest/local.txt", conflict: .fail, progress: { _ in }) }
        await refused("download") { _ = try await session.download(from: "/dest/old.txt", to: local, conflict: .fail, progress: { _ in }) }
        await refused("makeDirectory") { try await session.makeDirectory(path: "/dest/new") }
        await refused("delete") { try await session.delete(path: "/dest/old.txt", isDirectory: false) }
        await refused("rename") { try await session.rename(from: "/dest/old.txt", to: "/dest/b") }
        await refused("renameAcceptingUnconfirmedName") { try await session.renameAcceptingUnconfirmedName(from: "/dest/old.txt", to: "/dest/b") }
        await refused("renameReplacingFile") { try await session.renameReplacingFile(from: "/dest/a", to: "/dest/old.txt") }
        await refused("contentDigest") { _ = try await session.contentDigest(of: "/dest/old.txt") }
        await refused("content") { _ = try await session.content(of: "/dest/old.txt", equals: local) }
        let canReplaceAfter = await session.canRenameReplacingFile()
        XCTAssertFalse(canReplaceAfter)
        _ = await session.canReplaceUploadedFile()
        let after = await server.requests
        XCTAssertEqual(after, forwarded, "a request reached the client after Disconnect")
    }

    /// The authority is asked before the session: a change is refused when its permission is
    /// gone although the session is open, and when the session was disconnected although the
    /// permission holds. Neither reaches the client.
    func testTheMergeTheAuthorityAndTheDisconnectBothRefuseAChange() async throws {
        let server = RecordingServer()
        let provider = RemotePaneLocationProvider(profiles: [profile]) { _ in server }
        let session = try await provider.sessionForOperation(profileID: profile.id, profile: profile)
        let permissions = AutomationPermissionsBox(AutomationPermissions(mutations: true, unattendedDestructive: true))
        let authorized = AuthorizedRemoteFileSystem(base: session, authority: OperationAuthority(permissions: { permissions.get() }))

        try await authorized.makeDirectory(path: "/dest/allowed")
        permissions.set(AutomationPermissions(mutations: false, unattendedDestructive: false))
        do {
            try await authorized.makeDirectory(path: "/dest/revoked")
            XCTFail("a change was made after its permission was turned off")
        } catch { XCTAssertTrue(error is OperationAuthority.Revoked, "\(error)") }

        // A new operation, with its permission, on the session the user then disconnects.
        let holding = AuthorizedRemoteFileSystem(base: session, authority: OperationAuthority(permissions: {
            AutomationPermissions(mutations: true, unattendedDestructive: true)
        }))
        await provider.disconnect(profileID: profile.id)
        do {
            try await holding.makeDirectory(path: "/dest/disconnected")
            XCTFail("a change was made after Disconnect")
        } catch { XCTAssertTrue(error.localizedDescription.contains("Remote location disconnected."), "\(error)") }
        // The undo a stopped operation still makes goes through the session as well.
        do {
            try await holding.base.rename(from: "/dest/.ws-abc123", to: "/dest/old.txt")
            XCTFail("an undo was sent after Disconnect")
        } catch { XCTAssertTrue(error.localizedDescription.contains("Remote location disconnected."), "\(error)") }
        let requests = await server.requests
        XCTAssertEqual(requests, ["mkdir /dest/allowed"])
    }

    // MARK: Finding 4 (lead, confirmed). A time is set through the descriptor that created the file

    private func modified(_ url: URL) -> Int {
        var info = stat()
        return lstat(url.path, &info) == 0 ? info.st_mtimespec.tv_sec : -1
    }

    private func setModified(_ url: URL, _ seconds: Int) throws {
        var times = [timespec(tv_sec: seconds, tv_nsec: 0), timespec(tv_sec: seconds, tv_nsec: 0)]
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        defer { _ = close(descriptor) }
        XCTAssertEqual(futimens(descriptor, &times), 0)
    }

    private static let packed = 978_307_200   // 2001-01-01
    private static let theirs = 1_577_836_800   // 2020-01-01

    /// A TAR (or, with a `z` flag, a compressed TAR) with one file from 2001.
    private func tarArchive(_ name: String, flags: String) throws -> URL {
        let packed = root.appendingPathComponent("packed", isDirectory: true)
        try FileManager.default.createDirectory(at: packed, withIntermediateDirectories: true)
        let entry = packed.appendingPathComponent("entry.bin")
        try Data(repeating: 0x41, count: 300_000).write(to: entry)
        try setModified(entry, Self.packed)
        let archive = root.appendingPathComponent(name)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = [flags, archive.path, "--disable-copyfile", "-C", packed.path, "entry.bin"]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return archive
    }

    /// Another program's part: while the entry's data arrives, it renames the extractor's file
    /// away and puts its own entry under the name. `link` makes that a symbolic link to its file.
    private final class Swap: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        let output: URL, saved: URL, victim: URL, link: Bool
        init(output: URL, saved: URL, victim: URL, link: Bool) {
            self.output = output; self.saved = saved; self.victim = victim; self.link = link
        }
        var happened: Bool { lock.lock(); defer { lock.unlock() }; return done }
        func once() {
            lock.lock(); defer { lock.unlock() }
            guard !done, rename(output.path, saved.path) == 0 else { return }
            done = link ? symlink(victim.path, output.path) == 0 : rename(victim.path, output.path) == 0
        }
    }

    /// The time the reader gives the entry, which is what its extraction sets.
    private func time(of entry: TarEntry?) throws -> Int {
        Int(try XCTUnwrap(entry?.modificationDate).timeIntervalSince1970.rounded(.down))
    }

    private func extractWhileSwapped(link: Bool, expecting archived: Int,
                                     _ extract: (URL, @escaping @Sendable (String, UInt64, UInt64) -> Void) throws -> Void) throws {
        let destination = root.appendingPathComponent("out-\(link)", isDirectory: true)
        let victim = root.appendingPathComponent("victim-\(link).txt"), saved = root.appendingPathComponent("saved-\(link).bin")
        try Data("another program's file".utf8).write(to: victim)
        try setModified(victim, Self.theirs)
        let output = destination.appendingPathComponent("entry.bin")
        let swap = Swap(output: output, saved: saved, victim: victim, link: link)

        try extract(destination) { _, _, _ in swap.once() }

        XCTAssertTrue(swap.happened, "the output was never swapped")
        // What took the output's name keeps its time: the file itself, or the file a link names.
        let theirs = link ? victim : output
        XCTAssertEqual(modified(theirs), Self.theirs, "the time of another program's file was changed by its path")
        if link { XCTAssertNotEqual(modified(output), archived, "the symbolic link's own time was changed") }
        // The file the extractor created has the entry's time, wherever it is now.
        XCTAssertEqual(modified(saved), archived, "the extracted file did not get its time")
        XCTAssertEqual(try Data(contentsOf: saved).count, 300_000)
    }

    /// The lead, confirmed: after writing an entry, the TAR reader set its time with
    /// `FileManager.setAttributes(ofItemAtPath:)`. A different file put under the output's name
    /// while the data arrived got the archive's time, before any identity check noticed the
    /// swap. Before the fix this test failed for a file and for a symbolic link, whose target
    /// anywhere on the disk was changed.
    func testFinding4TarExtractionSetsTheTimeOfTheFileItCreatedNotOfWhatTookItsName() throws {
        let archive = try TarArchive(url: tarArchive("a.tar", flags: "-cf"))
        let archived = try time(of: archive.entries.first)
        for link in [false, true] {
            try extractWhileSwapped(link: link, expecting: archived) { destination, progress in
                _ = try archive.extract(nil, to: destination, conflict: .fail, progress: progress)
            }
        }
    }

    /// The same for a compressed TAR, which an automation API operation reads through
    /// `CompressedTarReader`: it ends in the same code.
    func testFinding4CompressedTarExtractionSetsTheTimeOfTheFileItCreated() throws {
        let reader = try CompressedTarReader(url: tarArchive("a.tar.gz", flags: "-czf"), format: .tarGzip)
        let archived = try time(of: reader.archive.entries.first)
        for link in [false, true] {
            try extractWhileSwapped(link: link, expecting: archived) { destination, progress in
                _ = try reader.extract(nil, to: destination, progress: progress)
            }
        }
    }

    /// Without interference the extracted file has the time the reader gives the entry, as before.
    func testFinding4AnExtractedTarEntryGetsTheTimeTheReaderReports() throws {
        let archive = try TarArchive(url: tarArchive("plain.tar", flags: "-cf"))
        let destination = root.appendingPathComponent("plain-out", isDirectory: true)
        _ = try archive.extract(nil, to: destination, conflict: .fail, progress: nil)
        XCTAssertEqual(modified(destination.appendingPathComponent("entry.bin")), try time(of: archive.entries.first))
    }
}
