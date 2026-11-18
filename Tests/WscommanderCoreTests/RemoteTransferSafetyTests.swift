import Darwin
import Foundation
import XCTest
@testable import WscommanderCore

/// A download replaces only the local file the user approved replacing, and a move from a
/// remote deletes only the file it set aside under a name of its own before it downloaded it.
final class RemoteTransferSafetyTests: XCTestCase {
    private var fixture: AutomationFixture!
    private let profile = RemoteConnectionProfile(id: "srv", host: "example.invalid", username: "u", protocolKind: .sftp)
    private var destination: URL { fixture.right }
    private var local: URL { destination.appendingPathComponent("remote.bin") }

    override func setUpWithError() throws {
        fixture = try AutomationFixture(self)
    }

    private func operations(_ remote: MemoryRemote) -> PaneFileOperations {
        PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in remote }))
    }

    private func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    private func text(_ files: [String: Data]) -> [String: String] { files.mapValues { String(decoding: $0, as: UTF8.self) } }

    private func failure(_ report: PaneOperationReport, file: StaticString = #filePath, line: UInt = #line) -> String? {
        guard case .failed(let reason)? = report.items.first?.outcome else {
            XCTFail("the item did not fail: \(report)", file: file, line: line)
            return nil
        }
        return reason
    }

    private func assertNoStagedFiles(in folder: URL, file: StaticString = #filePath, line: UInt = #line) throws {
        let staged = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(".wscommander-") }
        XCTAssertEqual(staged, [], "a staged file was left behind", file: file, line: line)
    }

    private var move: PaneOperation { .move([.remote(profileID: "srv", path: "/remote.bin")], to: .local(destination)) }
    private var copy: PaneOperation { .copy([.remote(profileID: "srv", path: "/remote.bin")], to: .local(destination)) }

    // MARK: Approved overwrite of a local destination

    /// The reviewed case: the user approves replacing a local file, and while the download runs
    /// that file is moved aside and another one is created under its name. The answer was not
    /// about that file: it is asked about, and kept when the answer is not Replace.
    func testADownloadDoesNotReplaceADestinationThatWasReplacedDuringTheTransfer() async throws {
        try Data("APPROVED OLD".utf8).write(to: local)
        let local = local, aside = destination.appendingPathComponent("approved-aside")
        let remote = MemoryRemote(files: ["/remote.bin": Data("REMOTE".utf8)], duringDownload: {
            precondition(rename(local.path, aside.path) == 0)
            try! Data("NEW IRREPLACEABLE LOCAL DATA".utf8).write(to: local)
        })
        let answers = ReplaceUnlessAskedAgain()

        let report = await operations(remote).perform(copy, resolveConflict: { answers.answer($0) })

        XCTAssertEqual(read(local), "NEW IRREPLACEABLE LOCAL DATA", "a file the user never saw was overwritten")
        XCTAssertEqual(read(aside), "APPROVED OLD")
        XCTAssertEqual(answers.askedAgain, [false, true], "the file that took the name was not asked about")
        XCTAssertEqual(report.items.map(\.outcome), [.skipped], "\(report.items)")
        try assertNoStagedFiles(in: destination)
    }

    /// The same replacement while the conflict question is still open.
    func testADownloadDoesNotReplaceADestinationThatWasReplacedWhileTheQuestionWasOpen() async throws {
        try Data("APPROVED OLD".utf8).write(to: local)
        let local = local, aside = destination.appendingPathComponent("approved-aside")
        let remote = MemoryRemote(files: ["/remote.bin": Data("REMOTE".utf8)])
        let answers = ReplaceUnlessAskedAgain()

        let report = await operations(remote).perform(copy, resolveConflict: { conflict in
            if !conflict.isAskedAgain {
                precondition(rename(local.path, aside.path) == 0)
                try! Data("NEW IRREPLACEABLE LOCAL DATA".utf8).write(to: local)
            }
            return answers.answer(conflict)
        })

        XCTAssertEqual(read(local), "NEW IRREPLACEABLE LOCAL DATA")
        XCTAssertEqual(read(aside), "APPROVED OLD")
        XCTAssertEqual(answers.askedAgain, [false, true])
        XCTAssertEqual(report.items.map(\.outcome), [.skipped], "\(report.items)")
        try assertNoStagedFiles(in: destination)
    }

    /// A destination that changes after every answer is not asked about for ever, and is not replaced.
    func testADownloadGivesUpOnADestinationThatChangesAfterEveryAnswer() async throws {
        try Data("OLD".utf8).write(to: local)
        let local = local
        let remote = MemoryRemote(files: ["/remote.bin": Data("REMOTE".utf8)])
        let asked = Counter()

        let report = await operations(remote).perform(copy, resolveConflict: { _ in
            try! Data("WRITTEN AFTER QUESTION \(asked.increment())".utf8).write(to: local)
            return .replace
        })

        XCTAssertEqual(asked.value, 1 + LocalFileOperations.repeatedQuestions)
        XCTAssertEqual(read(local), "WRITTEN AFTER QUESTION \(asked.value)")
        let reason = failure(report)
        XCTAssertTrue(reason?.contains("remote.bin") == true, reason ?? "")
        try assertNoStagedFiles(in: destination)
    }

    /// The reviewed case: only the destination's permissions, or an extended attribute such as a
    /// Finder tag, change while the download runs. The change time cannot tell that from
    /// rewritten content, so the answer no longer holds; the item used to fail. It is asked
    /// again, and Replace then replaces the file.
    func testADownloadAsksAgainWhenOnlyTheDestinationsMetadataChangedAndReplaceThenReplaces() async throws {
        for change in ["chmod", "xattr"] {
            try? FileManager.default.removeItem(at: local)
            try Data("APPROVED OLD".utf8).write(to: local)
            let local = local
            let remote = MemoryRemote(files: ["/remote.bin": Data("REMOTE".utf8)], duringDownload: {
                if change == "chmod" { precondition(chmod(local.path, 0o640) == 0) }
                else { precondition(setxattr(local.path, "com.apple.metadata:wsc-test", "tag", 3, 0, 0) == 0) }
            })
            let questions = AskedConflicts()

            let report = await operations(remote).perform(copy, resolveConflict: { await questions.add($0); return .replace })

            let asked = await questions.conflicts
            XCTAssertEqual(asked.map(\.isAskedAgain), [false, true], change)
            XCTAssertEqual(report.items.map(\.outcome), [.completed], "\(change): \(report.items)")
            XCTAssertEqual(read(local), "REMOTE", change)
            try assertNoStagedFiles(in: destination)
        }
    }

    func testADownloadStillReplacesTheDestinationThatWasApproved() async throws {
        try Data("APPROVED OLD".utf8).write(to: local)
        let remote = MemoryRemote(files: ["/remote.bin": Data("REMOTE".utf8)])
        let asked = Counter()

        let report = await operations(remote).perform(copy, resolveConflict: { _ in asked.increment(); return .replace })

        XCTAssertEqual(report.items.map(\.outcome), [.completed], "\(report.items)")
        XCTAssertEqual(asked.value, 1)
        XCTAssertEqual(read(local), "REMOTE")
        try assertNoStagedFiles(in: destination)
    }

    /// A file that takes a free destination name during the download is a conflict to ask about.
    func testAFileThatAppearsAtAFreeDestinationDuringADownloadIsAskedAbout() async throws {
        let local = local
        let remote = MemoryRemote(files: ["/remote.bin": Data("REMOTE".utf8)], duringDownload: {
            try! Data("ARRIVED DURING THE DOWNLOAD".utf8).write(to: local)
        })
        let asked = Counter()

        let report = await operations(remote).perform(copy, resolveConflict: { _ in asked.increment(); return .skip })

        XCTAssertEqual(asked.value, 1)
        XCTAssertEqual(report.items.map(\.outcome), [.skipped], "\(report.items)")
        XCTAssertEqual(read(local), "ARRIVED DURING THE DOWNLOAD")
        try assertNoStagedFiles(in: destination)
    }

    /// The destination keeps its inode but is written to while the download runs: the user
    /// approved replacing the file as it was.
    func testADownloadDoesNotReplaceADestinationThatWasModifiedDuringTheTransfer() async throws {
        try Data("APPROVED OLD".utf8).write(to: local)
        let local = local
        let remote = MemoryRemote(files: ["/remote.bin": Data("REMOTE".utf8)], duringDownload: {
            let handle = try! FileHandle(forWritingTo: local)
            try! handle.write(contentsOf: Data("NEWER WORK!!".utf8))
            try! handle.close()
        })

        let answers = ReplaceUnlessAskedAgain()

        let report = await operations(remote).perform(copy, resolveConflict: { answers.answer($0) })

        XCTAssertEqual(read(local), "NEWER WORK!!", "content written after the approval was overwritten")
        XCTAssertEqual(answers.askedAgain, [false, true])
        XCTAssertEqual(report.items.map(\.outcome), [.skipped], "\(report.items)")
        try assertNoStagedFiles(in: destination)
    }

    /// The same through the real SFTP client and `/usr/libexec/sftp-server`.
    func testAnSFTPDownloadDoesNotReplaceADestinationThatWasReplacedDuringTheTransfer() async throws {
        let server = URL(fileURLWithPath: "/usr/libexec/sftp-server")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: server.path), "\(server.path) is unavailable")
        let remoteRoot = fixture.left
        let source = remoteRoot.appendingPathComponent("remote.bin")
        try Data(repeating: 65, count: 1_048_576).write(to: source)
        try Data("APPROVED OLD".utf8).write(to: local)
        let profile = RemoteConnectionProfile(id: "srv", host: "127.0.0.1", username: "fixture", protocolKind: .sftp,
                                              initialPath: remoteRoot.path)
        let local = local, aside = destination.appendingPathComponent("approved-aside")
        let swapped = Counter()
        let swap: @Sendable () -> Void = {
            guard swapped.increment() == 1 else { return }
            precondition(rename(local.path, aside.path) == 0)
            try! Data("NEW IRREPLACEABLE LOCAL DATA".utf8).write(to: local)
        }

        // Through the pane layer, which records what the user approved.
        let client = SFTPClient(profile: profile, transport: SFTPProcessTransport(executableURL: server, arguments: ["-d", remoteRoot.path]))
        let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in client }))
        let answers = ReplaceUnlessAskedAgain()
        let report = await operations.perform(.copy([.remote(profileID: "srv", path: source.path)], to: .local(destination)),
                                              resolveConflict: { answers.answer($0) },
                                              progress: { if $0.bytesCopied > 0 { swap() } })
        await client.disconnect()
        XCTAssertEqual(swapped.value > 0, true, "the download reported no progress")
        XCTAssertEqual(read(local), "NEW IRREPLACEABLE LOCAL DATA", "a file the user never saw was overwritten")
        XCTAssertEqual(answers.askedAgain, [false, true])
        XCTAssertEqual(report.items.map(\.outcome), [.skipped], "\(report.items)")
        try assertNoStagedFiles(in: destination)

        // And the client by itself, told to replace what is there when the download begins.
        try FileManager.default.removeItem(at: aside)
        try Data("APPROVED OLD".utf8).write(to: local)
        let direct = SFTPClient(profile: profile, transport: SFTPProcessTransport(executableURL: server, arguments: ["-d", remoteRoot.path]))
        let again = Counter()
        do {
            _ = try await direct.download(from: source.path, to: local, conflict: .replace) { progress in
                guard progress.bytesTransferred > 0, again.increment() == 1 else { return }
                precondition(rename(local.path, aside.path) == 0)
                try! Data("NEW IRREPLACEABLE LOCAL DATA".utf8).write(to: local)
            }
            XCTFail("the download replaced a file it was not told about")
        } catch {}
        await direct.disconnect()
        XCTAssertEqual(read(local), "NEW IRREPLACEABLE LOCAL DATA")
        try assertNoStagedFiles(in: destination)
    }

    /// Pack onto an existing archive the user agreed to replace, which is replaced while the new
    /// archive is being written.
    func testPackDoesNotReplaceAnArchiveThatWasReplacedWhileItWasWritten() async throws {
        let archive = destination.appendingPathComponent("packed.zip"), aside = destination.appendingPathComponent("approved-aside.zip")
        try Data("APPROVED OLD ARCHIVE".utf8).write(to: archive)
        let source = fixture.left.appendingPathComponent("big.bin")
        try Data(repeating: 7, count: 2 * 1024 * 1024).write(to: source)
        let once = Counter()
        let answers = ReplaceUnlessAskedAgain()

        let report = await PaneFileOperations(remote: RemotePaneLocationProvider(profiles: []))
            .perform(.pack([.local(source)], named: "packed", into: .local(destination)),
                     resolveConflict: { answers.answer($0) },
                     progress: { _ in
                         guard once.increment() == 1 else { return }
                         precondition(rename(archive.path, aside.path) == 0)
                         try! Data("NEW IRREPLACEABLE ARCHIVE".utf8).write(to: archive)
                     })

        XCTAssertGreaterThan(once.value, 0, "the archive writer reported no progress")
        XCTAssertEqual(read(archive), "NEW IRREPLACEABLE ARCHIVE", "a file the user never saw was overwritten")
        XCTAssertEqual(read(aside), "APPROVED OLD ARCHIVE")
        XCTAssertEqual(answers.askedAgain, [false, true], "the file that took the archive's name was not asked about")
        XCTAssertEqual(report.items.map(\.outcome), [.skipped], "\(report.items)")
        try assertNoStagedFiles(in: destination)
    }

    /// An automation client's `overwrite` policy answers conflicts without the sheet. It does
    /// not answer for a destination that changed after it did: that question goes to the user.
    func testAnOverwritePolicyDoesNotAnswerForADestinationThatChangedDuringTheTransfer() async throws {
        try Data("OLD".utf8).write(to: local)
        let local = local
        let remote = MemoryRemote(files: ["/remote.bin": Data("REMOTE".utf8)], duringDownload: {
            try! Data("WRITTEN DURING THE DOWNLOAD".utf8).write(to: local)
        })
        let questions = AskedConflicts()

        let report = await operations(remote).perform(copy.withConflictPolicy(.overwrite),
                                                      resolveConflict: { await questions.add($0); return .skip })

        let asked = await questions.conflicts
        XCTAssertEqual(asked.map(\.isAskedAgain), [true], "the policy answered for a file nobody decided about")
        XCTAssertEqual(read(local), "WRITTEN DURING THE DOWNLOAD")
        XCTAssertEqual(report.items.map(\.outcome), [.skipped], "\(report.items)")
        try assertNoStagedFiles(in: destination)
    }

    // MARK: A download that cannot be published

    /// The reviewed case: the name is free, and the destination folder stops being writable
    /// while the download runs. The staged file cannot be published, and cannot be removed
    /// either. It stayed behind, hidden, and the failure did not mention it.
    func testADownloadThatCannotBePublishedOrRemovedNamesTheStagedFile() async throws {
        let folder = destination.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { chmod(folder.path, 0o700) }
        let remote = MemoryRemote(files: ["/remote.bin": Data("REMOTE".utf8)], afterDownload: {
            precondition(chmod(folder.path, 0o500) == 0)
        })

        let report = await operations(remote).perform(.copy([.remote(profileID: "srv", path: "/remote.bin")], to: .local(folder)))

        chmod(folder.path, 0o700)
        let staged = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertEqual(staged.count, 1, "\(staged)")
        let reason = try XCTUnwrap(failure(report))
        XCTAssertTrue(reason.contains(folder.appendingPathComponent(staged.first ?? "?").path),
                      "the failure does not say where the downloaded data remains: \(reason)")
    }

    /// The same through the real SFTP client, called directly: its own staged file is named when
    /// the folder stops being writable while the data arrives.
    func testAnSFTPDownloadThatCannotBePublishedOrRemovedNamesItsStagedFile() async throws {
        let server = URL(fileURLWithPath: "/usr/libexec/sftp-server")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: server.path), "\(server.path) is unavailable")
        let source = fixture.left.appendingPathComponent("remote.bin")
        try Data(repeating: 65, count: 1_048_576).write(to: source)
        let folder = destination.appendingPathComponent("locked-sftp", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { chmod(folder.path, 0o700) }
        let profile = RemoteConnectionProfile(id: "srv", host: "127.0.0.1", username: "fixture", protocolKind: .sftp,
                                              initialPath: fixture.left.path)
        let client = SFTPClient(profile: profile, transport: SFTPProcessTransport(executableURL: server, arguments: ["-d", fixture.left.path]))
        let locked = Counter()

        var failure: Error?
        do {
            _ = try await client.download(from: source.path, to: folder.appendingPathComponent("remote.bin")) { progress in
                guard progress.bytesTransferred > 0, locked.increment() == 1 else { return }
                precondition(chmod(folder.path, 0o500) == 0)
            }
        } catch { failure = error }
        await client.disconnect()

        chmod(folder.path, 0o700)
        let staged = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertEqual(staged.count, 1, "\(staged)")
        let reason = try XCTUnwrap(failure).localizedDescription
        XCTAssertTrue(reason.contains(folder.appendingPathComponent(staged.first ?? "?").path),
                      "the failure does not say where the downloaded data remains: \(reason)")
    }

    /// The same failure with the folder writable again by the time of the cleanup: nothing stays.
    func testADownloadThatCannotBePublishedIsRemovedWhenItCanBe() async throws {
        let folder = destination.appendingPathComponent("blocked", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        // A folder under the name refuses the exclusive rename with something else than "exists".
        let remote = MemoryRemote(files: ["/remote.bin": Data("REMOTE".utf8)], afterDownload: {
            try! FileManager.default.createDirectory(at: folder.appendingPathComponent("remote.bin/inner"), withIntermediateDirectories: true)
        })

        let report = await operations(remote).perform(.copy([.remote(profileID: "srv", path: "/remote.bin")], to: .local(folder)),
                                                      resolveConflict: { _ in .skip })

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["remote.bin"], "a staged file was left behind")
        XCTAssertEqual(report.items.map(\.outcome), [.skipped], "\(report.items)")
    }

    /// A conflict that is skipped after the data arrived, in a folder that no longer lets the
    /// staged file be removed, used to end as "skipped" with the file left behind.
    func testASkippedLateConflictNamesAStagedFileItCannotRemove() async throws {
        let folder = destination.appendingPathComponent("locked-late", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { chmod(folder.path, 0o700) }
        let remote = MemoryRemote(files: ["/remote.bin": Data("REMOTE".utf8)], afterDownload: {
            try! Data("ARRIVED DURING THE DOWNLOAD".utf8).write(to: folder.appendingPathComponent("remote.bin"))
            precondition(chmod(folder.path, 0o500) == 0)
        })

        let report = await operations(remote).perform(.copy([.remote(profileID: "srv", path: "/remote.bin")], to: .local(folder)),
                                                      resolveConflict: { _ in .skip })

        chmod(folder.path, 0o700)
        let staged = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(".wscommander-") }
        XCTAssertEqual(staged.count, 1)
        let reason = try XCTUnwrap(failure(report))
        XCTAssertTrue(reason.contains(folder.appendingPathComponent(staged.first ?? "?").path), reason)
        XCTAssertEqual(read(folder.appendingPathComponent("remote.bin")), "ARRIVED DURING THE DOWNLOAD")
    }

    // MARK: Move from a remote

    /// The reviewed case: after the download another client writes a file under the source's
    /// name, with the same size and listed time. That file was deleted as "the unchanged source".
    func testAMoveFromARemoteDoesNotDeleteAFileWrittenToTheSourceNameAfterTheDownload() async throws {
        let remote = MemoryRemote(files: ["/remote.bin": Data("AAAA".utf8)],
                                  writtenByOthersAfterDownload: ["/remote.bin": Data("BBBB".utf8)])

        let report = await operations(remote).perform(move)

        XCTAssertEqual(read(local), "AAAA")
        let files = await remote.files
        XCTAssertEqual(text(files), ["/remote.bin": "BBBB"], "the file written after the download was deleted, or a staged file stayed")
        XCTAssertEqual(report.items.map(\.outcome), [.completed], "\(report.items)")
    }

    func testAnUndisturbedMoveFromARemoteRemovesTheSourceAndLeavesNothingStaged() async throws {
        let remote = MemoryRemote(files: ["/remote.bin": Data("AAAA".utf8), "/other.bin": Data("other".utf8)])

        let report = await operations(remote).perform(move.withSettings(OperationSettings(verifyCopiesWithChecksum: true)))

        XCTAssertEqual(report.items.map(\.outcome), [.completed], "\(report.items)")
        XCTAssertEqual(read(local), "AAAA")
        let files = await remote.files
        XCTAssertEqual(text(files), ["/other.bin": "other"])
        try assertNoStagedFiles(in: destination)
    }

    /// Without a rename there is no evidence that the file under the name is the one that was
    /// downloaded, so the move copies and keeps the source.
    func testAMoveFromAServerThatCannotSetTheSourceAsideCopiesAndKeepsIt() async throws {
        for refusal in [RemoteFileSystemError.unsupported("RNFR"), .absenceUnconfirmed("/x"), .permissionDenied("/remote.bin")] {
            let remote = MemoryRemote(files: ["/remote.bin": Data("AAAA".utf8)], renameFailure: refusal)
            let folder = destination.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)

            let report = await operations(remote).perform(.move([.remote(profileID: "srv", path: "/remote.bin")], to: .local(folder)))

            XCTAssertEqual(read(folder.appendingPathComponent("remote.bin")), "AAAA", "\(refusal)")
            let files = await remote.files
            XCTAssertEqual(text(files), ["/remote.bin": "AAAA"], "the source was deleted without evidence: \(refusal)")
            let reason = failure(report)
            XCTAssertTrue(reason?.contains("kept") == true, reason ?? "")
        }
    }

    func testAFailedDownloadPutsTheRemoteSourceBackUnderItsName() async throws {
        let remote = MemoryRemote(files: ["/remote.bin": Data("AAAA".utf8)], downloadFailure: .io("the connection dropped"))

        let report = await operations(remote).perform(move)

        let reason = failure(report)
        XCTAssertTrue(reason?.contains("the connection dropped") == true, reason ?? "")
        let files = await remote.files
        XCTAssertEqual(text(files), ["/remote.bin": "AAAA"])
        XCTAssertNil(read(local))
        try assertNoStagedFiles(in: destination)
    }

    /// The source's name was taken while it was set aside: nothing is renamed over the new
    /// file, the source stays under its staged name, and the report says where.
    func testAFailedDownloadLeavesTheSourceStagedWhenItsNameWasTakenMeanwhile() async throws {
        let remote = MemoryRemote(files: ["/remote.bin": Data("AAAA".utf8)],
                                  writtenByOthersAfterDownload: ["/remote.bin": Data("BBBB".utf8)],
                                  downloadFailure: .io("the connection dropped"))

        let report = await operations(remote).perform(move)

        let files = await remote.files
        XCTAssertEqual(files["/remote.bin"], Data("BBBB".utf8), "the file that took the name was replaced")
        let staged = files.keys.filter { $0 != "/remote.bin" }
        XCTAssertEqual(staged.count, 1, "\(files.keys)")
        XCTAssertEqual(staged.first.flatMap { files[$0] }, Data("AAAA".utf8))
        let reason = failure(report)
        XCTAssertTrue(staged.first.map { reason?.contains(($0 as NSString).lastPathComponent) == true } == true, reason ?? "")
    }

    func testACancelledMoveFromARemotePutsTheSourceBackUnderItsName() async throws {
        let remote = MemoryRemote(files: ["/remote.bin": Data("AAAA".utf8)], downloadWaitsForCancellation: true)
        let operations = operations(remote), move = move

        let task = Task { await operations.perform(move) }
        while await remote.downloadsStarted == 0 { try await Task.sleep(nanoseconds: 2_000_000) }
        task.cancel()
        let report = await task.value

        XCTAssertTrue(report.wasCancelled, "\(report)")
        let files = await remote.files
        XCTAssertEqual(text(files), ["/remote.bin": "AAAA"])
        try assertNoStagedFiles(in: destination)
    }

    /// The file that was set aside is still compared with what the listing showed before: one
    /// that grew while it was downloaded is put back, not deleted.
    func testAMoveFromARemoteKeepsASourceTheListingShowsChangedAfterTheDownload() async throws {
        let remote = MemoryRemote(files: ["/remote.bin": Data("AAAA".utf8)], appendedToSourceAfterDownload: Data("-MORE".utf8))

        let report = await operations(remote).perform(move)

        XCTAssertEqual(read(local), "AAAA")
        let files = await remote.files
        XCTAssertEqual(text(files), ["/remote.bin": "AAAA-MORE"], "the changed source was deleted or left under its staged name")
        let reason = failure(report)
        XCTAssertTrue(reason?.contains("/remote.bin") == true, reason ?? "")
    }

    /// The same through the real SFTP client and `/usr/libexec/sftp-server`: a file written to
    /// the source's name during the move stays, and a cancelled move gives the name back, for
    /// which the client has to connect again.
    func testAMoveThroughSFTPDeletesOnlyTheFileItSetAsideAndGivesTheNameBackWhenCancelled() async throws {
        let server = URL(fileURLWithPath: "/usr/libexec/sftp-server")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: server.path), "\(server.path) is unavailable")
        let remoteRoot = fixture.left.appendingPathComponent("served", isDirectory: true)
        try FileManager.default.createDirectory(at: remoteRoot, withIntermediateDirectories: false)
        let source = remoteRoot.appendingPathComponent("remote.bin")
        let bytes = Data(repeating: 65, count: 4 * 1_048_576)
        try bytes.write(to: source)
        let profile = RemoteConnectionProfile(id: "srv", host: "127.0.0.1", username: "fixture", protocolKind: .sftp,
                                              initialPath: remoteRoot.path)
        let client = SFTPClient(profile: profile, transport: SFTPProcessTransport(executableURL: server, arguments: ["-d", remoteRoot.path]))
        let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in client }))
        let move = PaneOperation.move([.remote(profileID: "srv", path: source.path)], to: .local(destination))

        let written = Counter()
        let report = await operations.perform(move, progress: { progress in
            guard progress.bytesCopied > 0, written.increment() == 1 else { return }
            try! Data("WRITTEN BY SOMEONE ELSE".utf8).write(to: source)
        })
        XCTAssertEqual(report.items.map(\.outcome), [.completed], "\(report.items)")
        XCTAssertEqual(try Data(contentsOf: local), bytes)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: remoteRoot.path), ["remote.bin"], "a staged file stayed on the server")
        XCTAssertEqual(read(source), "WRITTEN BY SOMEONE ELSE", "the file written during the move was deleted")
        try assertNoStagedFiles(in: destination)

        // Cancelled while the data arrives.
        try FileManager.default.removeItem(at: local)
        try Data(repeating: 66, count: 16 * 1_048_576).write(to: source)
        let started = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let reached = Counter()
        let task = Task {
            await operations.perform(move, progress: { progress in
                guard progress.bytesCopied > 0, reached.increment() == 1 else { return }
                started.signal()
                release.wait()
            })
        }
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async { started.wait(); continuation.resume() }
        }
        task.cancel()
        release.signal()
        let cancelled = await task.value
        await client.disconnect()
        XCTAssertTrue(cancelled.wasCancelled, "\(cancelled)")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: remoteRoot.path), ["remote.bin"], "the source did not get its name back")
        XCTAssertEqual(try Data(contentsOf: source).count, 16 * 1_048_576)
        XCTAssertNil(read(local))
        try assertNoStagedFiles(in: destination)
    }

    // MARK: Staged names

    func testStagedNamesFitWhereverTheNameItselfFits() {
        let long = String(repeating: "x", count: 230), accented = String(repeating: "ž", count: 110), short = "report.txt"
        for name in [long, accented, short, String(repeating: "y", count: 255), String(repeating: "界", count: 85), ""] {
            let moved = StagingName.prefixed(".wscommander-move-", name: name)
            let uploaded = StagingName.suffixed(name, ".wscommander-upload-\(UUID().uuidString)")
            for staged in [moved, uploaded] {
                XCTAssertLessThanOrEqual(staged.utf8.count, max(name.utf8.count, 143), staged)
                XCTAssertLessThanOrEqual(staged.utf8.count, StagingName.longestComponent, staged)
                XCTAssertFalse(staged.contains("\u{FFFD}"), "a character was cut in two: \(staged)")
            }
            XCTAssertTrue(moved.hasPrefix(".wscommander-move-"), moved)
            XCTAssertNotEqual(moved, StagingName.prefixed(".wscommander-move-", name: name), "two staged names for one file are the same")
        }
        // A short name is kept whole, in the form it always had.
        XCTAssertTrue(StagingName.prefixed(".wscommander-move-", name: short).hasSuffix("-report.txt"))
        XCTAssertTrue(StagingName.suffixed(short, ".wscommander-upload-ID").hasPrefix("report.txt.wscommander-upload-"))
        XCTAssertEqual(StagingName.suffixed(remotePath: "/dir with space/\u{301}a.bin", ".tmp"), "/dir with space/\u{301}a.bin.tmp")
    }

    /// The reviewed case: a 230-byte name is valid on the server, and the staged name, with its
    /// prefix added, was not. The move copied the file, kept the source and reported a failure.
    func testAMoveAndAnUploadOfALongNameWorkOnAServerWithA255ByteLimit() async throws {
        let server = URL(fileURLWithPath: "/usr/libexec/sftp-server")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: server.path), "\(server.path) is unavailable")
        let remoteRoot = fixture.left.appendingPathComponent("served", isDirectory: true)
        try FileManager.default.createDirectory(at: remoteRoot, withIntermediateDirectories: false)
        let name = String(repeating: "x", count: 230)
        let source = remoteRoot.appendingPathComponent(name)
        try Data("LONG".utf8).write(to: source)
        let profile = RemoteConnectionProfile(id: "srv", host: "127.0.0.1", username: "fixture", protocolKind: .sftp,
                                              initialPath: remoteRoot.path)
        let client = SFTPClient(profile: profile, transport: SFTPProcessTransport(executableURL: server, arguments: ["-d", remoteRoot.path]))
        let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in client }))

        let moved = await operations.perform(.move([.remote(profileID: "srv", path: source.path)], to: .local(destination)))
        XCTAssertEqual(moved.items.map(\.outcome), [.completed], "\(moved.items)")
        XCTAssertEqual(read(destination.appendingPathComponent(name)), "LONG")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: remoteRoot.path), [], "the source or a staged file stayed on the server")

        // Back again: the upload stages the file under a name of its own, and replaces through one.
        for expected in ["LONG", "LONGER"] {
            try Data(expected.utf8).write(to: destination.appendingPathComponent(name))
            let uploaded = await operations.perform(.copy([.local(destination.appendingPathComponent(name))],
                                                          to: .remote(profileID: "srv", path: remoteRoot.path)),
                                                    resolveConflict: { _ in .replace })
            XCTAssertEqual(uploaded.items.map(\.outcome), [.completed], "\(uploaded.items)")
            XCTAssertEqual(read(source), expected)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: remoteRoot.path), [name], "a staged file stayed on the server")
        }
        await client.disconnect()
    }

    func testACopyFromARemoteNeverRenamesTheSource() async throws {
        let remote = MemoryRemote(files: ["/remote.bin": Data("AAAA".utf8)])
        let report = await operations(remote).perform(copy)
        XCTAssertEqual(report.items.map(\.outcome), [.completed], "\(report.items)")
        let renames = await remote.renames
        XCTAssertEqual(renames, 0)
    }
}

/// Answers Replace, and Skip when the conflict comes back because its destination changed.
private final class ReplaceUnlessAskedAgain: @unchecked Sendable {
    private let lock = NSLock()
    private var flags: [Bool] = []
    /// `isAskedAgain` of every question, in order.
    var askedAgain: [Bool] { lock.lock(); defer { lock.unlock() }; return flags }
    func answer(_ conflict: PaneFileConflict) -> ConflictResolution {
        lock.lock()
        flags.append(conflict.isAskedAgain)
        lock.unlock()
        return conflict.isAskedAgain ? .skip : .replace
    }
}

private actor AskedConflicts {
    private(set) var conflicts: [PaneFileConflict] = []
    func add(_ conflict: PaneFileConflict) { conflicts.append(conflict) }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    @discardableResult func increment() -> Int { lock.lock(); defer { lock.unlock() }; count += 1; return count }
}

/// A remote folder kept in memory. Its rename refuses an occupied name, as SFTP's does, and its
/// download obeys the conflict policy for the local file like the real clients.
private actor MemoryRemote: RemoteFileSystem {
    private(set) var files: [String: Data]
    private(set) var renames = 0
    private(set) var downloadsStarted = 0
    private let duringDownload: @Sendable () -> Void
    /// Runs when the downloaded file is in place under the name the caller gave.
    private let afterDownload: @Sendable () -> Void
    /// Files another client writes once a download's data has been sent.
    private let writtenByOthersAfterDownload: [String: Data]
    /// Bytes another client appends, through a handle it holds, to the file that was downloaded.
    private let appendedToSourceAfterDownload: Data?
    private let downloadFailure: RemoteFileSystemError?
    private let downloadWaitsForCancellation: Bool
    private let renameFailure: RemoteFileSystemError?

    init(files: [String: Data], duringDownload: @escaping @Sendable () -> Void = {},
         afterDownload: @escaping @Sendable () -> Void = {},
         writtenByOthersAfterDownload: [String: Data] = [:], appendedToSourceAfterDownload: Data? = nil,
         downloadFailure: RemoteFileSystemError? = nil, downloadWaitsForCancellation: Bool = false,
         renameFailure: RemoteFileSystemError? = nil) {
        self.files = files
        self.duringDownload = duringDownload
        self.afterDownload = afterDownload
        self.writtenByOthersAfterDownload = writtenByOthersAfterDownload
        self.appendedToSourceAfterDownload = appendedToSourceAfterDownload
        self.downloadFailure = downloadFailure
        self.downloadWaitsForCancellation = downloadWaitsForCancellation
        self.renameFailure = renameFailure
    }

    func list(path: String) async throws -> [RemoteEntry] {
        files.filter { ($0.key as NSString).deletingLastPathComponent == path }.map {
            RemoteEntry(name: ($0.key as NSString).lastPathComponent, isDirectory: false, isSymlink: false,
                        size: UInt64($0.value.count), modified: Date(timeIntervalSince1970: 1_700_000_000), permissions: nil)
        }
    }

    func download(from remotePath: String, to localURL: URL, conflict: RemoteConflictPolicy,
                  progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
        guard let data = files[remotePath] else { throw RemoteFileSystemError.notFound(remotePath) }
        downloadsStarted += 1
        if FileManager.default.fileExists(atPath: localURL.path) {
            if conflict == .skip { return .skipped }
            if conflict == .fail { throw RemoteFileSystemError.conflict(localURL.path) }
        }
        if downloadWaitsForCancellation { try await Task.sleep(nanoseconds: 60_000_000_000) }
        duringDownload()
        if FileManager.default.fileExists(atPath: localURL.path), conflict == .fail {
            throw RemoteFileSystemError.conflict(localURL.path)
        }
        for (path, data) in writtenByOthersAfterDownload { files[path] = data }
        if let appendedToSourceAfterDownload { files[remotePath] = data + appendedToSourceAfterDownload }
        if let downloadFailure { throw downloadFailure }
        try data.write(to: localURL, options: .atomic)
        progress(RemoteTransferProgress(path: remotePath, bytesTransferred: UInt64(data.count), totalBytes: UInt64(data.count)))
        afterDownload()
        return .completed
    }

    func upload(from localURL: URL, to remotePath: String, conflict: RemoteConflictPolicy,
                progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
        files[remotePath] = try Data(contentsOf: localURL)
        return .completed
    }

    func makeDirectory(path: String) async throws {}

    func delete(path: String, isDirectory: Bool) async throws {
        guard files.removeValue(forKey: path) != nil else { throw RemoteFileSystemError.notFound(path) }
    }

    func rename(from sourcePath: String, to destinationPath: String) async throws {
        if let renameFailure { throw renameFailure }
        guard let data = files[sourcePath] else { throw RemoteFileSystemError.notFound(sourcePath) }
        guard files[destinationPath] == nil else { throw RemoteFileSystemError.conflict(destinationPath) }
        files[sourcePath] = nil
        files[destinationPath] = data
        renames += 1
    }

    func disconnect() async {}
}
