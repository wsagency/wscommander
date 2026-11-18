import Darwin
import Foundation
import XCTest
@testable import WscommanderCore

/// An automation API operation that is already running when the user turns a switch off. It may
/// finish the file it is copying. After that it asks before it overwrites anything (the
/// destructive switch), or stops before its next change (file changes, or the API itself).
/// Operations the user started are not affected.
final class RunningRevocationTests: XCTestCase {
    private var fixture: AutomationFixture!
    private var permissions: AutomationPermissionsBox!
    private let everything = AutomationPermissions(mutations: true, unattendedDestructive: true)
    private let noDestructive = AutomationPermissions(mutations: true, unattendedDestructive: false)
    private let nothing = AutomationPermissions()
    private let profile = RemoteConnectionProfile(id: "srv", host: "example.invalid", username: "u", protocolKind: .sftp)
    private var destination: URL { fixture.right }

    override func setUpWithError() throws {
        fixture = try AutomationFixture(self)
        permissions = AutomationPermissionsBox(everything)
    }

    private func authority(removesUnattended: Bool = false) -> OperationAuthority {
        let permissions = permissions!
        return OperationAuthority(permissions: { permissions.get() }, removesUnattended: removesUnattended)
    }

    private func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    private func stopped(_ outcome: PaneOperationOutcome?) -> Bool {
        if case .failed(let reason)? = outcome { return reason.contains("Stopped: permission revoked") }
        return false
    }

    private func remoteOperations(_ remote: HeldRemote) -> PaneFileOperations {
        PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in remote }))
    }

    private var localOperations: PaneFileOperations { PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [])) }

    /// Two downloads; the second one's local name is taken.
    private func twoDownloads(policy: PaneConflictPolicy) throws -> PaneOperation {
        try Data("OLD IRREPLACEABLE B".utf8).write(to: destination.appendingPathComponent("b"))
        return PaneOperation.copy([.remote(profileID: "srv", path: "/a"), .remote(profileID: "srv", path: "/b")],
                                  to: .local(destination)).withConflictPolicy(policy)
    }

    /// Runs `operation` in a queue until the first download is being transferred, then `revoke`,
    /// then lets the download go on. Returns the operation's row.
    private func runHoldingTheFirstTransfer(_ operation: PaneOperation, remote: HeldRemote, mayStart: (@Sendable () -> Bool)? = nil,
                                            authority: OperationAuthority?, asked: PaneQuestions, answer: ConflictResolution,
                                            revoke: () -> Void) async throws -> QueuedPaneOperationSnapshot {
        let queue = PaneOperationQueue(executor: remoteOperations(remote), resolveConflict: { asked.answer($0, answer) })
        let id = await queue.enqueue(operation, id: operation.id, mayStart: mayStart, authority: authority)
        while await !remote.isHolding { try await Task.sleep(nanoseconds: 1_000_000) }
        revoke()
        let withdrawn = await queue.withdrawQueued(id)
        XCTAssertFalse(withdrawn, "a running operation is not withdrawn")
        await remote.release()
        await queue.waitUntilFinished(id)
        let row = await queue.snapshot().operations.first { $0.id == id }
        return try XCTUnwrap(row)
    }

    // MARK: The destructive switch

    /// The reviewed case: a batch with `onConflict: overwrite` is held in its first download,
    /// "Allow destructive operations without confirmation" is turned off, and the download is
    /// released. The second destination was overwritten without a question.
    func testARunningOverwritePolicyAsksOnceTheDestructiveSwitchIsOff() async throws {
        let asked = PaneQuestions()
        let row = try await runHoldingTheFirstTransfer(try twoDownloads(policy: .overwrite), remote: HeldRemote(), authority: authority(),
                                                       asked: asked, answer: .skip) { permissions.set(noDestructive) }

        XCTAssertEqual(read(destination.appendingPathComponent("b")), "OLD IRREPLACEABLE B", "overwritten without the permission to")
        XCTAssertEqual(asked.destinations, ["b"], "the conflict did not fall back to the sheet")
        XCTAssertEqual(read(destination.appendingPathComponent("a")), "NEW A", "the transfer that was in flight did not finish")
        XCTAssertEqual(row.report?.items.map(\.outcome), [.completed, .skipped])
        XCTAssertEqual(row.state, .completed)
    }

    /// The user's own answer in that sheet is carried out, also Overwrite.
    func testTheUsersAnswerAfterTheDestructiveSwitchWasTurnedOffIsCarriedOut() async throws {
        let asked = PaneQuestions()
        let row = try await runHoldingTheFirstTransfer(try twoDownloads(policy: .overwrite), remote: HeldRemote(), authority: authority(),
                                                       asked: asked, answer: .replace) { permissions.set(noDestructive) }

        XCTAssertEqual(asked.destinations, ["b"])
        XCTAssertEqual(read(destination.appendingPathComponent("b")), "NEW B")
        XCTAssertEqual(row.state, .completed)
    }

    /// Turning the switch on again does not give a running operation its unattended answers
    /// back, like it does not bring a withdrawn one back. The app asks every unfinished
    /// operation's authority in the turn that turns a switch off.
    func testTurningTheDestructiveSwitchOnAgainDoesNotRestoreUnattendedOverwrites() async throws {
        let asked = PaneQuestions()
        let authority = authority()
        let row = try await runHoldingTheFirstTransfer(try twoDownloads(policy: .overwrite), remote: HeldRemote(), authority: authority,
                                                       asked: asked, answer: .skip) {
            permissions.set(noDestructive)
            _ = authority.mayActUnattended()
            permissions.set(everything)
        }

        XCTAssertEqual(read(destination.appendingPathComponent("b")), "OLD IRREPLACEABLE B")
        XCTAssertEqual(asked.destinations, ["b"])
        XCTAssertEqual(row.state, .completed)
    }

    /// The file whose transfer was in flight is itself an overwrite the policy answered: the
    /// answer is asked for again before the existing file is replaced, for a download, a copy
    /// between local folders, a file inside a merged folder, Pack, and an upload.
    func testAnOverwriteThePolicyAnsweredBeforeTheTransferIsAskedAgainBeforeItReplaces() async throws {
        // A download.
        try Data("OLD A".utf8).write(to: destination.appendingPathComponent("a"))
        let asked = PaneQuestions()
        var row = try await runHoldingTheFirstTransfer(
            PaneOperation.copy([.remote(profileID: "srv", path: "/a")], to: .local(destination)).withConflictPolicy(.overwrite),
            remote: HeldRemote(), authority: authority(), asked: asked, answer: .skip) { permissions.set(noDestructive) }
        XCTAssertEqual(read(destination.appendingPathComponent("a")), "OLD A", "download")
        XCTAssertEqual(asked.destinations, ["a"], "download")
        XCTAssertEqual(row.report?.items.map(\.outcome), [.skipped], "download")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path).filter { $0.hasPrefix(".wscommander-") }, [])

        // An upload: the server's file is asked about before the staged upload takes its name.
        permissions.set(everything)
        let remote = HeldRemote(files: ["/up/a.txt": Data("OLD REMOTE".utf8)], holdsUploads: true)
        let uploadQuestions = PaneQuestions()
        row = try await runHoldingTheFirstTransfer(
            PaneOperation.copy([.local(fixture.file)], to: .remote(profileID: "srv", path: "/up")).withConflictPolicy(.overwrite),
            remote: remote, authority: authority(), asked: uploadQuestions, answer: .skip) { permissions.set(noDestructive) }
        let remoteFiles = await remote.files
        XCTAssertEqual(remoteFiles["/up/a.txt"], Data("OLD REMOTE".utf8), "upload")
        XCTAssertEqual(uploadQuestions.destinations, ["a.txt"], "upload")
        XCTAssertEqual(row.report?.items.map(\.outcome), [.skipped], "upload")

        // Local: the switch is turned off while the bytes are copied (the progress callback).
        for kind in ["copy", "merge", "pack"] {
            permissions.set(everything)
            let folder = fixture.left.appendingPathComponent(kind, isDirectory: true), out = destination.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("docs"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: out.appendingPathComponent("docs"), withIntermediateDirectories: true)
            try Data(repeating: 65, count: 2 * 1_048_576).write(to: folder.appendingPathComponent("docs/big.bin"))
            try Data("OLD".utf8).write(to: out.appendingPathComponent("docs/big.bin"))
            try Data("OLD ARCHIVE".utf8).write(to: out.appendingPathComponent("docs.zip"))
            let operation: PaneOperation = switch kind {
            case "copy": .copy([.local(folder.appendingPathComponent("docs/big.bin"))], to: .local(out.appendingPathComponent("docs")))
            case "merge": .copy([.local(folder.appendingPathComponent("docs"))], to: .local(out))
            default: .pack([.local(folder.appendingPathComponent("docs"))], named: "docs", into: .local(out))
            }
            let questions = PaneQuestions(), permissions = permissions!, noDestructive = noDestructive
            let report = await OperationAuthority.$current.withValue(authority()) {
                await localOperations.perform(operation.withConflictPolicy(.overwrite),
                                              resolveConflict: { questions.answer($0, .skip) },
                                              progress: { if $0.bytesCopied > 0 { permissions.set(noDestructive) } })
            }
            let kept = kind == "pack" ? "docs.zip" : "docs/big.bin"
            XCTAssertEqual(read(out.appendingPathComponent(kept)), kind == "pack" ? "OLD ARCHIVE" : "OLD", "\(kind): \(report.items)")
            XCTAssertEqual(questions.destinations, [(kept as NSString).lastPathComponent], kind)
            XCTAssertEqual(report.items.map(\.outcome), [.skipped], kind)
            for staged in [out, out.appendingPathComponent("docs")] {
                XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: staged.path).filter { $0.hasPrefix(".wscommander-") }, [], kind)
            }
        }
    }

    /// The same through the real SFTP and FTP clients: the upload's data has arrived under a
    /// staged name when the switch is turned off, and the file on the server is asked about
    /// before the staged upload takes its name. Skip keeps it and leaves nothing staged.
    func testARealUploadAsksBeforeItReplacesOnceTheDestructiveSwitchIsOff() async throws {
        let server = URL(fileURLWithPath: "/usr/libexec/sftp-server")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: server.path), "\(server.path) is unavailable")
        let served = fixture.root.appendingPathComponent("served", isDirectory: true)
        try FileManager.default.createDirectory(at: served, withIntermediateDirectories: false)
        let source = fixture.left.appendingPathComponent("big.bin")
        try Data(repeating: 65, count: 2 * 1_048_576).write(to: source)
        try Data("OLD REMOTE".utf8).write(to: served.appendingPathComponent("big.bin"))
        let profile = RemoteConnectionProfile(id: "srv", host: "127.0.0.1", username: "fixture", protocolKind: .sftp, initialPath: served.path)
        let client = SFTPClient(profile: profile, transport: SFTPProcessTransport(executableURL: server, arguments: ["-d", served.path]))
        let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in client }))
        let upload = PaneOperation.copy([.local(source)], to: .remote(profileID: "srv", path: served.path)).withConflictPolicy(.overwrite)

        for answer in [ConflictResolution.skip, .replace] {
            permissions.set(everything)
            let questions = PaneQuestions(), permissions = permissions!, noDestructive = noDestructive
            let report = await OperationAuthority.$current.withValue(authority()) {
                await operations.perform(upload, resolveConflict: { questions.answer($0, answer) },
                                         progress: { if $0.bytesCopied > 0 { permissions.set(noDestructive) } })
            }
            XCTAssertEqual(questions.destinations, ["big.bin"], "\(answer)")
            XCTAssertEqual(report.items.map(\.outcome), [answer == .skip ? .skipped : .completed], "\(answer): \(report.items)")
            XCTAssertEqual(try Data(contentsOf: served.appendingPathComponent("big.bin")).count, answer == .skip ? 10 : 2 * 1_048_576, "\(answer)")
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: served.path), ["big.bin"], "a staged upload stayed on the server")
        }
        await client.disconnect()
    }

    /// "Apply to all" the user chose while unattended overwriting was allowed does not outlast it.
    func testAnApplyToAllOverwriteIsAskedAgainOnceTheDestructiveSwitchIsOff() async throws {
        for name in ["a", "b", "c"] {
            try Data("incoming \(name)".utf8).write(to: fixture.left.appendingPathComponent(name))
            try Data("old \(name)".utf8).write(to: destination.appendingPathComponent(name))
        }
        let sources = ["a", "b", "c"].map { PaneEntryReference.local(fixture.left.appendingPathComponent($0)) }
        let questions = PaneQuestions(), permissions = permissions!, noDestructive = noDestructive
        // The progress counts the whole operation: b's own bytes have been copied, under the
        // answer remembered from a, once it is past what a alone accounts for.
        let copiedWithA = Int64("incoming a".utf8.count), revoked = Flag()

        let report = await OperationAuthority.$current.withValue(authority()) {
            await localOperations.perform(.copy(sources, to: .local(destination)), resolveConflict: { conflict in
                // Overwrite All for a; then the switch is turned off, and b and c are answered with Skip.
                let answer = questions.answer(conflict, conflict.destination == .local(self.destination.appendingPathComponent("a")) ? .replaceAll : .skip)
                return answer
            }, progress: { progress in
                guard progress.currentPath == self.fixture.left.appendingPathComponent("b").path, progress.bytesCopied > copiedWithA,
                      revoked.set() else { return }
                XCTAssertEqual(questions.destinations, ["a"], "b was asked about before its copy: the switch was not turned off during its transfer")
                permissions.set(noDestructive)
            })
        }

        XCTAssertTrue(revoked.isSet, "the switch was never turned off: b's copy reported no bytes of its own")
        XCTAssertEqual(questions.destinations, ["a", "b", "c"], "b's copy was in flight and is asked for again; c is asked about")
        XCTAssertEqual(["a", "b", "c"].map { read(destination.appendingPathComponent($0)) }, ["incoming a", "old b", "old c"])
        XCTAssertEqual(report.items.map(\.outcome), [.completed, .skipped, .skipped])
    }

    /// Without an automation authority nothing changes: the policy, and Overwrite All, apply as before.
    func testAnOperationTheUserStartedIsNotAffected() async throws {
        let asked = PaneQuestions()
        let row = try await runHoldingTheFirstTransfer(try twoDownloads(policy: .overwrite), remote: HeldRemote(), authority: nil,
                                                       asked: asked, answer: .skip) { permissions.set(nothing) }

        XCTAssertEqual(read(destination.appendingPathComponent("b")), "NEW B")
        XCTAssertEqual(asked.destinations, [])
        XCTAssertEqual(row.state, .completed)
    }

    // MARK: "Allow file changes" and the API

    /// The download that was in flight arrived under a staged name. Publishing it is a change
    /// to the folder like any other, after a wait: it is not published, and nothing staged stays.
    func testARunningBatchStopsBeforeItsNextItemOnceFileChangesAreOff() async throws {
        for policy in [PaneConflictPolicy.overwrite, .ask] {
            permissions.set(everything)
            let asked = PaneQuestions()
            let row = try await runHoldingTheFirstTransfer(try twoDownloads(policy: policy), remote: HeldRemote(), authority: authority(),
                                                           asked: asked, answer: .replace) { permissions.set(nothing) }

            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), ["b"],
                           "the download that was in flight was published, or its staged file stayed")
            XCTAssertEqual(read(destination.appendingPathComponent("b")), "OLD IRREPLACEABLE B", policy.rawValue)
            XCTAssertEqual(asked.destinations, [], "a stopped operation asks nothing")
            XCTAssertTrue(stopped(row.report?.items.first?.outcome), "\(String(describing: row.report?.items))")
            XCTAssertTrue(stopped(row.report?.items.last?.outcome), "\(String(describing: row.report?.items))")
            XCTAssertEqual(row.report?.items.count, 2)
            XCTAssertEqual(row.report?.wasCancelled, false)
            if case .failed = row.state {} else { XCTFail("\(row.state)") }
        }
    }

    /// The reviewer's probe as it was written: the queue is given only the start permission.
    /// The operation then stops when that permission no longer holds.
    func testAnOperationQueuedWithOnlyAStartPermissionStopsWhenItNoLongerHolds() async throws {
        let asked = PaneQuestions(), allowed = AutomationPermissionsBox(everything)
        let row = try await runHoldingTheFirstTransfer(try twoDownloads(policy: .overwrite), remote: HeldRemote(),
                                                       mayStart: { allowed.get().mutations }, authority: nil,
                                                       asked: asked, answer: .replace) { allowed.set(nothing) }

        XCTAssertEqual(read(destination.appendingPathComponent("b")), "OLD IRREPLACEABLE B")
        XCTAssertTrue(stopped(row.report?.items.last?.outcome), "\(String(describing: row.report?.items))")
    }

    /// File changes are turned off while the conflict sheet is open: the user's answer is not carried out.
    func testAnAnswerGivenAfterFileChangesWereTurnedOffIsNotCarriedOut() async throws {
        for (kind, operation) in try localConflicts() {
            permissions.set(everything)
            let permissions = permissions!, nothing = nothing
            let report = await OperationAuthority.$current.withValue(authority()) {
                await localOperations.perform(operation, resolveConflict: { _ in permissions.set(nothing); return .replace })
            }
            XCTAssertTrue(stopped(report.items.last?.outcome), "\(kind): \(report.items)")
            XCTAssertEqual(read(destination.appendingPathComponent("\(kind)/target")), "OLD", kind)
            XCTAssertEqual(read(fixture.left.appendingPathComponent("\(kind)/target")), "NEW", "\(kind): the source was moved or removed")
        }
    }

    /// A copy, a move, and a rename, each onto a file named `target`.
    private func localConflicts() throws -> [(String, PaneOperation)] {
        try ["copy", "move", "rename"].map { kind in
            let from = fixture.left.appendingPathComponent(kind, isDirectory: true), to = destination.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: from, withIntermediateDirectories: false)
            try FileManager.default.createDirectory(at: to, withIntermediateDirectories: false)
            try Data("NEW".utf8).write(to: from.appendingPathComponent("target"))
            try Data("OLD".utf8).write(to: to.appendingPathComponent("target"))
            switch kind {
            case "copy": return (kind, .copy([.local(from.appendingPathComponent("target"))], to: .local(to)))
            case "move": return (kind, .move([.local(from.appendingPathComponent("target"))], to: .local(to)))
            default:
                // A rename stays in its folder: the taken name is next to the source.
                try Data("OLD".utf8).write(to: from.appendingPathComponent("taken"))
                try FileManager.default.removeItem(at: to.appendingPathComponent("target"))
                try FileManager.default.linkItem(at: from.appendingPathComponent("taken"), to: to.appendingPathComponent("target"))
                return (kind, .rename(.local(from.appendingPathComponent("target")), to: "taken"))
            }
        }
    }

    /// A move copies and then removes its source. A copy that is written under its final name
    /// may finish, and the source stays. A download arrives under a staged name and is not
    /// published once the permission is gone.
    func testAMoveKeepsItsSourceOnceFileChangesAreOff() async throws {
        // From a remote: the source was set aside and gets its name back.
        let remote = HeldRemote()
        let asked = PaneQuestions()
        let row = try await runHoldingTheFirstTransfer(
            PaneOperation.move([.remote(profileID: "srv", path: "/a")], to: .local(destination)),
            remote: remote, authority: authority(), asked: asked, answer: .replace) { permissions.set(nothing) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), [],
                       "the download was published after the permission was turned off, or its staged file stayed")
        let files = await remote.files
        XCTAssertEqual(files.keys.sorted(), ["/a", "/b"], "the remote source was deleted, or left under its staged name")
        XCTAssertTrue(stopped(row.report?.items.last?.outcome), "\(String(describing: row.report?.items))")

        // Between volumes, into an archive, and Pack with "move to archive".
        for kind in ["cross-volume", "archive", "pack"] {
            permissions.set(everything)
            let source = fixture.left.appendingPathComponent("\(kind).bin")
            try Data(repeating: 66, count: 2 * 1_048_576).write(to: source)
            let seed = fixture.root.appendingPathComponent("seed-\(kind).txt")
            try Data("seed".utf8).write(to: seed)
            let archive = fixture.root.appendingPathComponent("\(kind).zip")
            _ = try ZipArchiveWriter.create(from: [seed], at: archive)
            let operations = kind == "cross-volume"
                ? PaneFileOperations(local: LocalFileOperations(capabilities: OtherVolume(prefix: destination.path)),
                                     remote: RemotePaneLocationProvider(profiles: []))
                : localOperations
            let operation: PaneOperation = switch kind {
            case "cross-volume": .move([.local(source)], to: .local(destination))
            case "archive": .move([.local(source)], to: .archive(archiveURL: archive, innerPath: ""))
            default: .pack([.local(source)], named: kind, into: .local(destination), options: ArchivePackOptions(moveSources: true))
            }
            let permissions = permissions!, nothing = nothing
            let report = await OperationAuthority.$current.withValue(authority()) {
                await operations.perform(operation, progress: { if $0.bytesCopied > 0 { permissions.set(nothing) } })
            }
            XCTAssertTrue(FileManager.default.fileExists(atPath: source.path), "\(kind): the source was removed after the permission was turned off")
            XCTAssertTrue(stopped(report.items.last?.outcome) || report.items.contains { if case .failed(let reason) = $0.outcome { reason.contains("Stopped: permission revoked") } else { false } },
                          "\(kind): \(report.items)")
        }
    }

    /// A delete stops between two entries of the folder it is emptying.
    func testADeleteStopsBetweenTwoEntriesOnceItsPermissionIsOff() async throws {
        for (label, after, removesUnattended, stops) in [("file changes off", nothing, false, true),
                                                         ("destructive off, unattended delete", noDestructive, true, true),
                                                         ("destructive off, confirmed delete", noDestructive, false, false)] {
            permissions.set(everything)
            let tree = fixture.left.appendingPathComponent("tree-\(removesUnattended)-\(stops)-\(after.mutations)", isDirectory: true)
            try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: false)
            for index in 0..<200 { try Data().write(to: tree.appendingPathComponent("f\(index)")) }
            // The switch is turned off when the removal has asked a hundred times.
            let asked = Counter(), permissions = permissions!
            let authority = OperationAuthority(permissions: {
                if asked.increment() == 100 { permissions.set(after) }
                return permissions.get()
            }, removesUnattended: removesUnattended)

            let report = await OperationAuthority.$current.withValue(authority) {
                await localOperations.perform(PaneOperation.delete([.local(tree)]).protecting(ProtectedLocations(homeDirectory: fixture.root.appendingPathComponent("home").path)))
            }

            let left = (try? FileManager.default.contentsOfDirectory(atPath: tree.path).count) ?? 0
            if stops {
                XCTAssertTrue(stopped(report.items.last?.outcome), "\(label): \(report.items)")
                XCTAssertTrue((100...110).contains(left), "\(label): \(left) entries left; the removal did not stop where the switch was turned off")
            } else {
                XCTAssertEqual(report.items.map(\.outcome), [.completed], label)
                XCTAssertEqual(left, 0, label)
            }
        }
    }

    /// Trash requests run in the other queue, with the start permission as their authority.
    func testATrashRequestDoesNotBeginAnItemOnceItsPermissionIsOff() async throws {
        let allowed = AutomationPermissionsBox(nothing)
        let report = await OperationAuthority.$current.withValue(OperationAuthority(holds: { allowed.get().mutations })) {
            await LocalFileOperations().perform(.trash(sources: [fixture.file]), resolveConflict: { _ in .cancelRemaining }, progress: { _ in })
        }
        guard case .failed(let reason)? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
        XCTAssertTrue(reason.contains("Stopped: permission revoked"), reason)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.file.path))

        // And through the queue: the start permission is what the running operation is asked.
        let queue = FileOperationQueue(operations: StoppedProbe())
        let id = await queue.enqueue(.createDirectory(at: fixture.left.appendingPathComponent("probe")), id: UUID(), mayStart: { true })
        await queue.waitUntilFinished(id)
        let outcome = await queue.snapshot().operations.first { $0.id == id }?.report?.items.first?.outcome
        XCTAssertEqual(outcome, .completed, "the queue did not give the running operation an authority")
    }

    // MARK: The dispatcher

    func testEveryQueuedRequestCarriesAnAuthorityThatFollowsTheSwitches() async throws {
        let host = FakeAutomationHost()
        let permissions = permissions!
        let dispatcher = AutomationDispatcher(host: host, permissions: { permissions.get() },
                                              homeDirectory: fixture.root.appendingPathComponent("home").path)
        let session = AutomationSession(dispatcher: dispatcher, processID: 4242)
        defer { session.closed(); dispatcher.shutdown() }
        func call(_ method: AutomationMethod, _ params: JSONValue) async throws -> OperationAuthority {
            _ = await dispatcher.perform(AutomationRequest(id: .int(1), method: method.rawValue, params: params), session: session)
            return try XCTUnwrap(host.submissions.last?.events.authority)
        }
        let file = AutomationFixture.local(fixture.file), folder = AutomationFixture.local(destination)

        permissions.set(everything)
        let copy = try await call(.operationCopy, ["sources": [file], "destination": folder, "onConflict": "overwrite"])
        let unattendedDelete = try await call(.operationDelete, ["paths": [file]])
        permissions.set(noDestructive)
        let confirmedDelete = try await call(.operationDelete, ["paths": [file]])
        XCTAssertEqual(host.submissions.last?.confirmation, .delete)

        XCTAssertTrue(copy.mayChangeFiles())
        XCTAssertFalse(copy.mayActUnattended())
        XCTAssertNoThrow(try copy.requireRemoval(), "a move's or copy's own steps need file changes only")
        XCTAssertThrowsError(try unattendedDelete.requireRemoval(), "each unconfirmed removal needs the third switch")
        XCTAssertTrue(unattendedDelete.isStopped)
        XCTAssertNoThrow(try confirmedDelete.requireRemoval(), "the user confirmed this delete")
        permissions.set(nothing)
        XCTAssertThrowsError(try confirmedDelete.requireRemoval())
        XCTAssertThrowsError(try copy.requireFileChanges())
        permissions.set(everything)
        XCTAssertThrowsError(try copy.requireFileChanges(), "a permission that was off once stays withdrawn")
    }

    /// The app is not part of this bundle, so its part is read as source: both kinds of
    /// submission are queued with the authority, and the turn that turns a switch off asks it.
    func testTheAppQueuesEveryAPIOperationWithItsAuthority() throws {
        func source(_ name: String) throws -> String {
            try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("../../Sources/WscommanderApp/\(name)").standardizedFileURL, encoding: .utf8)
        }
        let controller = try source("AutomationController.swift"), presenter = try source("FileOperationPresenter.swift")
        XCTAssertEqual(controller.components(separatedBy: "authority: events.authority").count - 1, 2)
        XCTAssertEqual(presenter.components(separatedBy: "authority: authority)").count - 1, 2, "both queues are handed the authority")
        XCTAssertTrue(presenter.contains("_ = row.authority?.mayActUnattended()"), "the turn that turns a switch off settles what a running operation lost")
    }
}

/// Records the conflicts that reached the user and answers them.
private final class PaneQuestions: @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String] = []
    /// The names of the destinations asked about, in order.
    var destinations: [String] { lock.lock(); defer { lock.unlock() }; return names }
    func answer(_ conflict: PaneFileConflict, _ resolution: ConflictResolution) -> ConflictResolution {
        let name: String = switch conflict.destination {
        case .local(let url): url.lastPathComponent
        case .archive(_, let path), .remote(_, let path): (path as NSString).lastPathComponent
        }
        lock.lock()
        names.append(name)
        lock.unlock()
        return resolution
    }
}

/// Set once; `set()` tells whether this call was the one that set it.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() -> Bool { lock.lock(); defer { lock.unlock() }; let first = !value; value = true; return first }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    @discardableResult func increment() -> Int { lock.lock(); defer { lock.unlock() }; count += 1; return count }
}

/// A remote folder in memory whose first transfer waits, with its data already written, until
/// `release()`; that is where a test turns a switch off.
private actor HeldRemote: RemoteFileSystem {
    private(set) var files: [String: Data]
    private let holdsUploads: Bool
    private var held = false
    private var releasedOnce = false
    private var gate: CheckedContinuation<Void, Never>?
    var isHolding: Bool { held }

    init(files: [String: Data] = ["/a": Data("NEW A".utf8), "/b": Data("NEW B".utf8)], holdsUploads: Bool = false) {
        self.files = files
        self.holdsUploads = holdsUploads
    }

    func release() {
        releasedOnce = true
        gate?.resume()
        gate = nil
    }

    private func holdOnce() async {
        guard !held, !releasedOnce else { return }
        held = true
        await withCheckedContinuation { gate = $0 }
    }

    func list(path: String) async throws -> [RemoteEntry] {
        files.keys.filter { ($0 as NSString).deletingLastPathComponent == path }.map {
            RemoteEntry(name: ($0 as NSString).lastPathComponent, isDirectory: false, isSymlink: false,
                        size: UInt64(files[$0]?.count ?? 0), modified: nil, permissions: nil)
        }
    }

    func download(from remotePath: String, to localURL: URL, conflict: RemoteConflictPolicy,
                  progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
        guard let data = files[remotePath] else { throw RemoteFileSystemError.notFound(remotePath) }
        try data.write(to: localURL)
        if !holdsUploads { await holdOnce() }
        return .completed
    }

    func upload(from localURL: URL, to remotePath: String, conflict: RemoteConflictPolicy,
                progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
        let data = try Data(contentsOf: localURL)
        if files[remotePath] != nil {
            if conflict == .fail { throw RemoteFileSystemError.conflict(remotePath) }
            if conflict == .skip { return .skipped }
        }
        await holdOnce()
        // As the real clients do once the data has arrived, before the existing file goes.
        if files[remotePath] != nil { try OperationAuthority.confirmReplacement(of: remotePath) }
        files[remotePath] = data
        return .completed
    }

    func makeDirectory(path: String) async throws {}
    func delete(path: String, isDirectory: Bool) async throws {
        guard files.removeValue(forKey: path) != nil else { throw RemoteFileSystemError.notFound(path) }
    }
    func rename(from sourcePath: String, to destinationPath: String) async throws {
        guard files[destinationPath] == nil else { throw RemoteFileSystemError.conflict(destinationPath) }
        guard let data = files.removeValue(forKey: sourcePath) else { throw RemoteFileSystemError.notFound(sourcePath) }
        files[destinationPath] = data
    }
    func disconnect() async {}
}

/// Completes when it runs with an authority, as a queue gives every operation that was
/// enqueued with a start permission.
private struct StoppedProbe: FileOperations {
    func perform(_ operation: FileOperation, resolveConflict: @escaping @Sendable (FileConflict) async -> ConflictResolution,
                 progress: @escaping @Sendable (FileOperationProgress) -> Void) async -> FileOperationReport {
        FileOperationReport(items: [.init(source: nil, destination: nil,
                                          outcome: OperationAuthority.current == nil ? .failed("no authority") : .completed)],
                            wasCancelled: false)
    }
}

/// Reports everything under `prefix` as another volume, so a move there copies and removes.
private struct OtherVolume: FileSystemCapabilities {
    let prefix: String
    func volumeIdentifier(for url: URL) throws -> UInt64 { url.path.hasPrefix(prefix) ? 2 : 1 }
    func cloneFile(from source: URL, to destination: URL) throws -> Bool { false }
}
