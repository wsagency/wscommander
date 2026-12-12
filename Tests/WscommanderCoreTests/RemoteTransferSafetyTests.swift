import CryptoKit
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

    /// A file that grew through a handle another program held, after it was downloaded, is
    /// put back, not deleted.
    func testAMoveFromARemoteKeepsASourceThatWasWrittenToAfterTheDownload() async throws {
        let remote = MemoryRemote(files: ["/remote.bin": Data("AAAA".utf8)], appendedToSourceAfterDownload: Data("-MORE".utf8))

        let report = await operations(remote).perform(move)

        XCTAssertEqual(read(local), "AAAA")
        let files = await remote.files
        XCTAssertEqual(text(files), ["/remote.bin": "AAAA-MORE"], "the changed source was deleted or left under its staged name")
        let reason = failure(report)
        XCTAssertTrue(reason?.contains("was copied, but its source was kept") == true, reason ?? "")
    }

    /// The reviewed case. While the download runs, another client renames the file the move set
    /// aside to a name of its own and creates a different file under the staged name, with the
    /// same size and the same listed time. The move deleted that file and reported success.
    func testAMoveDoesNotDeleteAFileThatTookTheStagedNameDuringTheDownload() async throws {
        let remote = MemoryRemote(files: ["/remote.bin": Data("AAAA".utf8)], replacingStagedSourceDuringDownload: Data("BBBB".utf8))

        let report = await operations(remote).perform(move)

        XCTAssertEqual(read(local), "AAAA")
        let files = await remote.files
        XCTAssertEqual(text(files), ["/saved-original": "AAAA", "/remote.bin": "BBBB"],
                       "the file that took the staged name was deleted, or was not given the source's name")
        let reason = failure(report)
        XCTAssertTrue(reason?.contains("“remote.bin” was copied, but its source was kept") == true, reason ?? "")
        try assertNoStagedFiles(in: destination)
    }

    /// The same, with the source's own name taken as well: nothing is renamed over anything,
    /// the file stays under the staged name, and the failure names it.
    func testAFileThatTookTheStagedNameStaysThereWhenTheSourceNameIsTakenToo() async throws {
        let remote = MemoryRemote(files: ["/remote.bin": Data("AAAA".utf8)],
                                  writtenByOthersAfterDownload: ["/remote.bin": Data("CCCC".utf8)],
                                  replacingStagedSourceDuringDownload: Data("BBBB".utf8))

        let report = await operations(remote).perform(move)

        let files = await remote.files
        let staged = files.keys.filter { $0.hasPrefix("/.ws-") }
        XCTAssertEqual(staged.count, 1, "\(files.keys)")
        XCTAssertEqual(Set(text(files).values), ["AAAA", "BBBB", "CCCC"], "something was deleted or replaced: \(text(files))")
        XCTAssertEqual(files["/remote.bin"], Data("CCCC".utf8))
        let reason = failure(report)
        XCTAssertTrue(staged.first.map { reason?.contains(String($0.dropFirst())) == true } == true, reason ?? "")
    }

    /// A server that computes a digest is asked for it, and the file is not read a second time.
    func testAMoveComparesWithTheServersDigestWhereThereIsOne() async throws {
        for algorithm in [ChecksumAlgorithm.sha256, .sha512, .sha1, .md5] {
            try? FileManager.default.removeItem(at: local)
            let remote = MemoryRemote(files: ["/remote.bin": Data("AAAA".utf8)], digestAlgorithm: algorithm)
            let report = await operations(remote).perform(move)
            XCTAssertEqual(report.items.map(\.outcome), [.completed], "\(algorithm): \(report.items)")
            let files = await remote.files, downloads = await remote.downloadsStarted
            XCTAssertEqual(files, [:], "\(algorithm)")
            XCTAssertEqual(downloads, 1, "\(algorithm): the file was read back although the server has a digest")
        }

        // A CRC is no such digest, whoever offers it: the file is read back.
        for algorithm in [ChecksumAlgorithm.crc32, .sha3_256, .blake3] {
            XCTAssertNil(RemoteContentDigest(algorithm: algorithm, hexadecimal: try FileChecksums.digest(fixture.file, algorithm: algorithm)), "\(algorithm)")
        }
        XCTAssertFalse(RemoteContentDigest.acceptedAlgorithms.contains(.crc32))
        try FileManager.default.removeItem(at: local)
        let crcOnly = MemoryRemote(files: ["/remote.bin": Data("AAAA".utf8)], digestAlgorithm: .crc32)
        let readBack = await operations(crcOnly).perform(move)
        XCTAssertEqual(readBack.items.map(\.outcome), [.completed], "\(readBack.items)")
        let crcDownloads = await crcOnly.downloadsStarted
        XCTAssertEqual(crcDownloads, 2, "a server that offers a CRC only was not read back")

        try FileManager.default.removeItem(at: local)
        let replaced = MemoryRemote(files: ["/remote.bin": Data("AAAA".utf8)], digestAlgorithm: .sha256,
                                    replacingStagedSourceDuringDownload: Data("BBBB".utf8))
        let report = await operations(replaced).perform(move)
        let files = await replaced.files
        XCTAssertEqual(text(files), ["/saved-original": "AAAA", "/remote.bin": "BBBB"])
        _ = failure(report)
    }

    /// Without a digest the staged file is read back: a second transfer of the file.
    func testAMoveReadsTheStagedFileBackWhereTheServerHasNoDigest() async throws {
        let remote = MemoryRemote(files: ["/remote.bin": Data("AAAA".utf8)])
        let report = await operations(remote).perform(move)
        XCTAssertEqual(report.items.map(\.outcome), [.completed], "\(report.items)")
        let downloads = await remote.downloadsStarted
        XCTAssertEqual(downloads, 2)
    }

    /// When the staged file can be neither hashed by the server nor read back, nothing shows
    /// what it holds: the source is kept under its name.
    func testAMoveKeepsASourceItCannotCompare() async throws {
        let remote = MemoryRemote(files: ["/remote.bin": Data("AAAA".utf8)], failingDownloadsAfterTheFirst: .io("the connection dropped"))

        let report = await operations(remote).perform(move)

        XCTAssertEqual(read(local), "AAAA")
        let files = await remote.files
        XCTAssertEqual(text(files), ["/remote.bin": "AAAA"])
        let reason = failure(report)
        XCTAssertTrue(reason?.contains("was copied, but its source was kept") == true && reason?.contains("the connection dropped") == true, reason ?? "")
    }

    /// The reviewed case through the real SFTP client and `/usr/libexec/sftp-server`, which has
    /// no digest request: the staged file is replaced by a new one of the same size and time at
    /// the first progress report of the download.
    func testAnSFTPMoveDoesNotDeleteAFileThatTookTheStagedNameDuringTheDownload() async throws {
        let server = URL(fileURLWithPath: "/usr/libexec/sftp-server")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: server.path), "\(server.path) is unavailable")
        let served = fixture.left.appendingPathComponent("served", isDirectory: true)
        try FileManager.default.createDirectory(at: served, withIntermediateDirectories: false)
        let source = served.appendingPathComponent("remote.bin"), saved = served.appendingPathComponent("original-saved")
        let bytes = Data(repeating: 65, count: 4 * 1_048_576)
        try bytes.write(to: source)
        var original = stat()
        XCTAssertEqual(stat(source.path, &original), 0)
        let modified = Date(timeIntervalSince1970: TimeInterval(original.st_mtimespec.tv_sec))
        let profile = RemoteConnectionProfile(id: "srv", host: "127.0.0.1", username: "fixture", protocolKind: .sftp, initialPath: served.path)
        let client = SFTPClient(profile: profile, transport: SFTPProcessTransport(executableURL: server, arguments: ["-d", served.path]))
        let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in client }))
        let replaced = Counter()

        let report = await operations.perform(.move([.remote(profileID: "srv", path: source.path)], to: .local(destination)), progress: { progress in
            guard progress.bytesCopied > 0, replaced.increment() == 1 else { return }
            let name = try! FileManager.default.contentsOfDirectory(atPath: served.path).first { $0.hasPrefix(".ws-") }!
            let staged = served.appendingPathComponent(name)
            precondition(rename(staged.path, saved.path) == 0)
            try! Data(repeating: 66, count: bytes.count).write(to: staged)
            try! FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: staged.path)
        })
        await client.disconnect()

        XCTAssertEqual(replaced.value > 0, true, "the download reported no progress")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: served.path).sorted(), ["original-saved", "remote.bin"],
                       "the file that took the staged name was deleted, or left under it")
        XCTAssertEqual(try Data(contentsOf: source), Data(repeating: 66, count: bytes.count), "the other client's file")
        XCTAssertEqual(try Data(contentsOf: saved), bytes)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("remote.bin")), bytes)
        let reason = failure(report)
        XCTAssertTrue(reason?.contains("“remote.bin” was copied, but its source was kept") == true, reason ?? "")
    }

    /// The comparing read through the real SFTP server: equal, different in one byte at either
    /// end, and of another length; the client goes on working after a difference.
    func testAnSFTPComparisonReadsTheRemoteFileWithoutStoringIt() async throws {
        let server = URL(fileURLWithPath: "/usr/libexec/sftp-server")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: server.path), "\(server.path) is unavailable")
        let served = fixture.left.appendingPathComponent("served", isDirectory: true)
        try FileManager.default.createDirectory(at: served, withIntermediateDirectories: false)
        let bytes = Data((0..<700_000).map { UInt8(truncatingIfNeeded: $0 &* 13) })
        var lastByteDiffers = bytes
        lastByteDiffers[lastByteDiffers.count - 1] ^= 1
        var firstByteDiffers = bytes
        firstByteDiffers[0] ^= 1
        for (name, data) in [("same", bytes), ("last", lastByteDiffers), ("first", firstByteDiffers), ("longer", bytes + Data([1])), ("empty", Data())] {
            try data.write(to: served.appendingPathComponent(name))
        }
        try bytes.write(to: local)
        let profile = RemoteConnectionProfile(id: "srv", host: "127.0.0.1", username: "fixture", protocolKind: .sftp, initialPath: served.path)
        let client = SFTPClient(profile: profile, transport: SFTPProcessTransport(executableURL: server, arguments: ["-d", served.path]))

        for (name, expected) in [("same", true), ("last", false), ("first", false), ("longer", false), ("empty", false), ("same", true)] {
            let equal = try await client.content(of: served.appendingPathComponent(name).path, equals: local)
            XCTAssertEqual(equal, expected, name)
        }
        let listed = try await client.list(path: served.path).count
        XCTAssertEqual(listed, 5)
        await client.disconnect()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), ["remote.bin"], "the comparison stored something")
    }

    func testRemoteEditRacesOnOpenSSH() async throws {
        for race in EditRaceTransport.Race.allCases { try await exerciseEditRace(race, digest: false) }
    }

    func testRemoteEditRacesWithoutPosixRename() async throws {
        for race in EditRaceTransport.Race.allCases { try await exerciseEditRace(race, digest: true, hidePosixRename: true) }
    }

    func testRemoteEditRacesOnDigestAndPosixRename() async throws {
        for race in EditRaceTransport.Race.allCases { try await exerciseEditRace(race, digest: true) }
    }

    private func exerciseEditRace(_ race: EditRaceTransport.Race, digest: Bool, hidePosixRename: Bool = false) async throws {
        // The last READ exists only on connections without a digest. Conversely,
        // losing a rollback reply requires a server that can authorize rollback.
        if digest && race == .lastRead || !digest && [.lostRollbackOffline, .lostRemoval].contains(race) { return }
        let server = URL(fileURLWithPath: "/usr/libexec/sftp-server")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: server.path))
        let folder = fixture.left.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let document = folder.appendingPathComponent("document")
        let original = Data("original".utf8), mine = Data("mine".utf8)
        try original.write(to: document)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: document.path)
        let hook = EditRaceTransport(server: server, document: document, race: race)
        let transport: any SFTPByteTransport = digest
            ? DigestingSFTPTransport(base: hook, offering: "check-file", hidePosixRename: hidePosixRename) : hook
        let client = SFTPClient(profile: profile, transport: transport)
        defer { Task { await client.disconnect() } }
        let provider = RemotePaneLocationProvider(profiles: [profile]) { _ in client }
        let location = PaneLocation.remote(profileID: profile.id, path: folder.path)
        let listing = try await provider.list(location)
        let session = try await RemoteEditSession.open(XCTUnwrap(listing.entries.first), in: location,
                                                       provider: provider, root: fixture.right)
        defer { XCTAssertNil(session.cleanup()) }
        try session.recordSave(TextDocumentFile.write(mine, to: session.fileURL))
        let upload = RemoteEditUpload(session: session, expected: session.version, bytes: mine)
        let queue = PaneOperationQueue(executor: .init(remote: provider))
        let id = await queue.enqueue(upload.operation.withSettings(.init()))
        await queue.waitUntilFinished(id)
        let operation = await queue.snapshot().operations.first
        let report = operation?.report
        let injected = await hook.fired
        let label = "race=\(race), digest=\(digest), hidePosixRename=\(hidePosixRename)"
        XCTAssertEqual(injected, race != .none, label)
        XCTAssertEqual(report?.succeeded, race == .none && digest, label)
        XCTAssertEqual(try Data(contentsOf: session.fileURL), mine, label)
        if race == .none && digest {
            guard case .uploaded = upload.result else { return XCTFail(label) }
            XCTAssertFalse(upload.needsLocalRecovery, label)
        } else if race == .none || race == .lastRead {
            guard case .unconfirmed = upload.result, case .uploadUnconfirmed = report?.items.first?.outcome else { return XCTFail(label) }
            XCTAssertTrue(upload.needsLocalRecovery, label)
            guard case .failed = operation?.state else { return XCTFail("Unconfirmed save reported as completed: \(label)") }
        } else {
            XCTAssertNil(upload.result, label)
        }
        let rollbackAttempts = await hook.rollbackAttempts
        let backupPath = await hook.backup
        if !digest { XCTAssertEqual(rollbackAttempts, 0, label) }
        let remaining = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(".ws-") }
        func expectNamedBackup(_ bytes: Data) throws {
            let backup = try XCTUnwrap(backupPath, label)
            XCTAssertEqual(upload.backupToCheck ?? upload.retainedBackup, backup.path, label)
            XCTAssertEqual(try Data(contentsOf: backup), bytes, label)
            guard case .failed(let reason) = report?.items.first?.outcome else { return XCTFail(label) }
            XCTAssertTrue(reason.contains(backup.lastPathComponent), label)
        }
        let external = Data("external".utf8)
        if race == .lostClaim || race == .lostRemoval {
            let backup = try XCTUnwrap(backupPath, label)
            XCTAssertNil(upload.retainedBackup, label)
            XCTAssertEqual(upload.backupToCheck, backup.path, label)
            XCTAssertTrue(upload.needsLocalRecovery, label)
            guard case .failed(let reason) = report?.items.first?.outcome else { return XCTFail(label) }
            let note = race == .lostClaim ? RemoteFileSystemError.existingFileMayBeSetAside(at: backup.path)
                                          : RemoteFileSystemError.previousFileKept(at: backup.path)
            XCTAssertTrue(reason.contains(note), label)
            XCTAssertFalse(reason.contains("it remains at") || reason.contains("it is at"), label)
            if race == .lostClaim {
                XCTAssertEqual(try Data(contentsOf: backup), external, label)
                XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("movedOriginal")), original, label)
                XCTAssertFalse(FileManager.default.fileExists(atPath: document.path), label)
            } else {
                XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path), label)
                XCTAssertEqual(try Data(contentsOf: document), mine, label)
            }
            return
        }
        if race == .rollbackSubstitution || race == .earlySubstitution {
            XCTAssertEqual(rollbackAttempts, 0, label)
            XCTAssertFalse(FileManager.default.fileExists(atPath: document.path), label)
            XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("movedOriginal")), original, label)
            try expectNamedBackup(external)
            return
        }
        if !digest && [.originalSwap, .stageSwap, .stageSwapAfterClaim, .stageMode, .stageModeAfterClaim, .lostRollback].contains(race) {
            XCTAssertFalse(FileManager.default.fileExists(atPath: document.path), label)
            try expectNamedBackup(race == .originalSwap ? external : original)
            if race == .stageSwap || race == .stageSwapAfterClaim {
                let staged = try XCTUnwrap(remaining.first { $0.lastPathComponent != backupPath?.lastPathComponent }, label)
                XCTAssertEqual(try Data(contentsOf: staged), Data("else".utf8), label)
            }
            return
        }
        if race == .lostRollback || race == .lostRollbackOffline {
            XCTAssertEqual(rollbackAttempts, 1, label)
            let path = try XCTUnwrap(backupPath, label)
            XCTAssertFalse(FileManager.default.fileExists(atPath: path.path), label)
            guard case .failed(let reason) = report?.items.first?.outcome else { return XCTFail(label) }
            XCTAssertFalse(reason.contains("nothing was put back"), label)
            XCTAssertEqual(reason.contains(path.lastPathComponent), race == .lostRollbackOffline, label)
            XCTAssertEqual(upload.backupToCheck != nil, race == .lostRollbackOffline, label)
            if race == .lostRollbackOffline {
                XCTAssertTrue(reason.contains("did not arrive"), label)
                XCTAssertEqual(try Data(contentsOf: document), original, label)
                return
            }
        }
        let expected: Data
        switch race {
        case .none, .publishedMode, .heldBackup, .backupSwap: expected = mine
        case .originalSwap, .fillGap, .publishedSwap: expected = external
        case .finalSwap, .lastRead: expected = Data("else".utf8)
        default: expected = original
        }
        XCTAssertEqual(try Data(contentsOf: document), expected, label)
        let mode = try FileManager.default.attributesOfItem(atPath: document.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, race == .publishedMode ? 0o644 : 0o600, label)
        switch race {
        case .fillGap, .publishedMode, .publishedSwap:
            try expectNamedBackup(original)
        case .heldBackup, .backupSwap:
            try expectNamedBackup(external)
        case .stageSwap, .stageSwapAfterClaim:
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(remaining.first)), Data("else".utf8), label)
        case .none, .finalSwap, .lastRead:
            if digest {
                XCTAssertNil(upload.retainedBackup, label)
                XCTAssertTrue(remaining.isEmpty, label)
            } else {
                let backup = try XCTUnwrap(remaining.first, label)
                let reported = URL(fileURLWithPath: try XCTUnwrap(upload.retainedBackup, label))
                XCTAssertEqual(reported.resolvingSymlinksInPath(), backup.resolvingSymlinksInPath(), label)
                XCTAssertEqual(try Data(contentsOf: backup), original, label)
            }
        default: XCTAssertTrue(remaining.isEmpty, label)
        }
    }

    func testRemoteEditFallbackRejectsDestinationChangedDuringStageProof() async throws {
        let server = URL(fileURLWithPath: "/usr/libexec/sftp-server")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: server.path))
        let original = fixture.left.appendingPathComponent("document")
        let before = fixture.right.appendingPathComponent("before")
        try Data("original".utf8).write(to: original)
        try Data("original".utf8).write(to: before)
        try Data("mine".utf8).write(to: local)
        let changed = Data("external".utf8)
        let initialNames = try FileManager.default.contentsOfDirectory(atPath: fixture.left.path).sorted()
        let proofs = Counter()
        let transport = DigestingSFTPTransport(
            base: SFTPProcessTransport(executableURL: server, arguments: ["-d", fixture.left.path]),
            offering: "check-file", hidePosixRename: true
        ) { path in
            if path.lastPathComponent.hasPrefix(".ws-"), proofs.increment() == 1 { try changed.write(to: original) }
        }
        let client = SFTPClient(profile: profile, transport: transport)
        defer { Task { await client.disconnect() } }
        let atomic = await client.canRenameReplacingFile()
        XCTAssertFalse(atomic)
        do {
            _ = try await RemoteEditUpload.$replacing.withValue(before) {
                try await client.upload(from: local, to: original.path, conflict: .replace)
            }
            XCTFail("The backup path allowed overwriting a changed file")
        } catch { }
        XCTAssertEqual(try Data(contentsOf: original), changed)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.left.path).sorted(), initialNames)
    }

    /// An SFTP server that offers `check-file` is asked for a digest, and the move then reads
    /// the file once. OpenSSH's server does not offer it, so the test answers the request in
    /// its place, in front of the real server.
    func testAnSFTPMoveUsesCheckFileWhereTheServerOffersIt() async throws {
        let server = URL(fileURLWithPath: "/usr/libexec/sftp-server")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: server.path), "\(server.path) is unavailable")
        let served = fixture.left.appendingPathComponent("served", isDirectory: true)
        try FileManager.default.createDirectory(at: served, withIntermediateDirectories: false)
        let bytes = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let profile = RemoteConnectionProfile(id: "srv", host: "127.0.0.1", username: "fixture", protocolKind: .sftp, initialPath: served.path)

        for (offered, expectedOpens) in [("check-file", 1), ("md5-hash", 1), (nil, 2)] {
            let source = served.appendingPathComponent("remote.bin")
            try bytes.write(to: source)
            try? FileManager.default.removeItem(at: local)
            let transport = DigestingSFTPTransport(base: SFTPProcessTransport(executableURL: server, arguments: ["-d", served.path]), offering: offered)
            let client = SFTPClient(profile: profile, transport: transport)
            let digest = try await client.contentDigest(of: source.path)
            switch offered {
            case "check-file": XCTAssertEqual(digest, RemoteContentDigest(algorithm: .sha256, bytes: Data(SHA256.hash(data: bytes))))
            case "md5-hash": XCTAssertEqual(digest, RemoteContentDigest(algorithm: .md5, bytes: Data(Insecure.MD5.hash(data: bytes))))
            default: XCTAssertNil(digest, "OpenSSH's server has no digest request")
            }

            let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in client }))
            let report = await operations.perform(.move([.remote(profileID: "srv", path: source.path)], to: .local(destination)))
            await client.disconnect()

            XCTAssertEqual(report.items.map(\.outcome), [.completed], "\(offered ?? "none"): \(report.items)")
            XCTAssertEqual(try Data(contentsOf: local), bytes)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: served.path), [])
            XCTAssertEqual(transport.opens, expectedOpens, "\(offered ?? "no extension"): how often the file was opened for reading")
        }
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

    /// A staged name takes the place of a name in its folder: it is never longer than a name of
    /// ten bytes or more, so the staged path fits wherever the file's own path does.
    func testStagedNamesFitWhereverTheNameItselfFits() {
        let long = String(repeating: "x", count: 230), accented = String(repeating: "ž", count: 110)
        for name in [long, accented, "report.txt", "0123456789", String(repeating: "y", count: 255), String(repeating: "界", count: 85)] {
            let exclusive = StagingName.exclusiveCandidates(replacing: name), unique = StagingName.unique(replacing: name)
            for staged in exclusive + [unique] {
                XCTAssertLessThanOrEqual(staged.utf8.count, name.utf8.count, "\(staged) for \(name)")
                XCTAssertTrue(staged.hasPrefix(".ws-"), staged)
                XCTAssertNil(staged.dropFirst(4).first { !"abcdefghijklmnopqrstuvwxyz234567".contains($0) }, staged)
            }
            XCTAssertTrue(exclusive.allSatisfy { $0.utf8.count == 10 }, "\(exclusive)")
            XCTAssertEqual(Set(exclusive).count, exclusive.count, "two staged names for one file are the same")
            XCTAssertEqual(unique.utf8.count, min(20, name.utf8.count), unique)
            XCTAssertNotEqual(unique, StagingName.unique(replacing: name))
        }
        // A shorter name: ten bytes first, and then, where the server refuses those, names as
        // long as the name itself. Only a name of one byte has no staged name of its length.
        for (name, shortest) in [("x", 2), ("ab", 2), ("a.txt", 5), ("ž", 2), ("123456789", 9), ("", 2)] {
            let exclusive = StagingName.exclusiveCandidates(replacing: name)
            XCTAssertEqual(exclusive.map(\.utf8.count), [10, 10, shortest, shortest], name)
            XCTAssertTrue(exclusive.allSatisfy { $0.hasPrefix(".") }, "\(exclusive)")
            // Where the step replaces what has the name, only the long random form is used.
            XCTAssertEqual(StagingName.unique(replacing: name).utf8.count, 10, name)
        }
        XCTAssertEqual(StagingName.sibling(ofRemotePath: "/dir with space/\u{301}a.bin", named: ".ws-abcdef"), "/dir with space/.ws-abcdef")
        XCTAssertEqual(StagingName.sibling(ofRemotePath: "/a.bin", named: ".ws-abcdef"), "/.ws-abcdef")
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
    /// The algorithm of the digest the server computes; nil for a server without one.
    private let digestAlgorithm: ChecksumAlgorithm?
    /// While a move's source is downloaded from its staged name, another client renames it to
    /// `/saved-original` and puts this file under the staged name.
    private let replacingStagedSourceDuringDownload: Data?
    private let failingDownloadsAfterTheFirst: RemoteFileSystemError?

    init(files: [String: Data], duringDownload: @escaping @Sendable () -> Void = {},
         afterDownload: @escaping @Sendable () -> Void = {},
         writtenByOthersAfterDownload: [String: Data] = [:], appendedToSourceAfterDownload: Data? = nil,
         downloadFailure: RemoteFileSystemError? = nil, downloadWaitsForCancellation: Bool = false,
         renameFailure: RemoteFileSystemError? = nil, digestAlgorithm: ChecksumAlgorithm? = nil,
         replacingStagedSourceDuringDownload: Data? = nil, failingDownloadsAfterTheFirst: RemoteFileSystemError? = nil) {
        self.files = files
        self.duringDownload = duringDownload
        self.afterDownload = afterDownload
        self.writtenByOthersAfterDownload = writtenByOthersAfterDownload
        self.appendedToSourceAfterDownload = appendedToSourceAfterDownload
        self.downloadFailure = downloadFailure
        self.downloadWaitsForCancellation = downloadWaitsForCancellation
        self.renameFailure = renameFailure
        self.digestAlgorithm = digestAlgorithm
        self.replacingStagedSourceDuringDownload = replacingStagedSourceDuringDownload
        self.failingDownloadsAfterTheFirst = failingDownloadsAfterTheFirst
    }

    func contentDigest(of path: String) async throws -> RemoteContentDigest? {
        guard let digestAlgorithm else { return nil }
        guard let data = files[path] else { throw RemoteFileSystemError.notFound(path) }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("wsc-digest-\(UUID().uuidString)")
        try data.write(to: scratch)
        defer { try? FileManager.default.removeItem(at: scratch) }
        return RemoteContentDigest(algorithm: digestAlgorithm, hexadecimal: try FileChecksums.digest(scratch, algorithm: digestAlgorithm))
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
        if downloadsStarted > 1, let failingDownloadsAfterTheFirst { throw failingDownloadsAfterTheFirst }
        if downloadsStarted == 1, let replacement = replacingStagedSourceDuringDownload, remotePath.hasPrefix("/.ws-") {
            files["/saved-original"] = data
            files[remotePath] = replacement
        }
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
        if downloadsStarted == 1, let appendedToSourceAfterDownload { files[remotePath] = data + appendedToSourceAfterDownload }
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

/// Uses only the fixture's directory. Change a pathname after OPEN, while the
/// server's READ still sees the previous inode, or immediately after publication.
private actor EditRaceTransport: SFTPByteTransport {
    enum Race: CaseIterable {
        case none, originalSwap, stageSwap, stageMode, stageSwapAfterClaim, stageModeAfterClaim
        case fillGap, publishedSwap, publishedMode
        case heldBackup, backupSwap, finalSwap, rollbackSubstitution
        case earlySubstitution, lastRead, lostRollback, lostRollbackOffline, lostClaim, lostRemoval
    }
    private let base: SFTPProcessTransport
    private let document: URL
    private let race: Race
    private var stage: URL?
    private var reading: String?
    private var claimed = false
    private var published = false
    private(set) var backup: URL?
    private(set) var rollbackAttempts = 0
    private var loseReply = false
    private var offline = false
    private var publishedReads = 0
    private var held: FileHandle?
    private var writeAfterReply = false
    private var checkedBackupAfterPublication = false
    private(set) var fired = false
    nonisolated var stderrText: String { base.stderrText }

    init(server: URL, document: URL, race: Race) {
        self.document = document
        self.race = race
        base = SFTPProcessTransport(executableURL: server, arguments: ["-d", document.deletingLastPathComponent().path])
    }

    func start() async throws {
        if offline { throw RemoteFileSystemError.connectionLost("fixture") }
        try await base.start()
    }
    func close() async { await base.close() }
    func readPacket() async throws -> SFTPPacket {
        let reply = try await base.readPacket()
        if loseReply {
            loseReply = false
            if race == .lostClaim, let backup {
                try FileManager.default.moveItem(at: backup, to: document.deletingLastPathComponent().appendingPathComponent("movedOriginal"))
                try replace(backup, with: "external")
            }
            offline = race == .lostRollbackOffline
            throw RemoteFileSystemError.connectionLost("fixture")
        }
        if writeAfterReply, reply.type == 103, let held {
            writeAfterReply = false
            try held.write(contentsOf: Data("external".utf8))
            try held.synchronize()
            try held.close()
            fired = true
        }
        return reply
    }

    private func replace(_ url: URL, with bytes: String) throws {
        let date = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? Date()
        try Data(bytes.utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600, .modificationDate: date], ofItemAtPath: url.path)
        fired = true
    }

    private func widen(_ url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        fired = true
    }

    func writePacket(_ packet: Data) async throws {
        let type = packet[4]
        if race == .lostRemoval, type == 13, let backup,
           String(decoding: packet.dropFirst(13), as: UTF8.self) == backup.path {
            fired = true
            loseReply = true
        }
        if type == 3 || type == 18 {
            let length = packet[9..<13].reduce(0) { ($0 << 8) | Int($1) }
            let path = String(decoding: packet[13..<(13 + length)], as: UTF8.self)
            if type == 3 {
                if packet[16 + length] & 2 != 0 {
                    stage = URL(fileURLWithPath: path)
                    if race == .heldBackup { held = try FileHandle(forWritingTo: document) }
                } else { reading = path }
            } else if path == document.path {
                claimed = true
                if race == .lostClaim { loseReply = true }
                let offset = 13 + length
                let size = packet[offset..<(offset + 4)].reduce(0) { ($0 << 8) | Int($1) }
                let start = offset + 4
                backup = URL(fileURLWithPath: String(decoding: packet[start..<(start + size)], as: UTF8.self))
            } else if path == backup?.path {
                rollbackAttempts += 1
                loseReply = race == .lostRollback || race == .lostRollbackOffline
            } else if path == stage?.path {
                if race == .fillGap { try replace(document, with: "external") }
                published = true
            }
        }
        if !fired, let stage, backup != nil, type == 8, race == .lostRollback || race == .lostRollbackOffline {
            try widen(stage)
        }
        if !fired, let stage, let backup,
           (type == 8 && race == .rollbackSubstitution) || (type == 7 && race == .earlySubstitution) {
            try FileManager.default.moveItem(at: backup, to: document.deletingLastPathComponent().appendingPathComponent("movedOriginal"))
            try replace(backup, with: "external")
            if race == .rollbackSubstitution { try widen(stage) }
        }
        if !fired, let stage, type == 5, let reading, reading != stage.path {
            if published && reading == document.path {
                publishedReads += 1
                if race == .lastRead && publishedReads == 3 { try replace(document, with: "else") }
            }
            if reading == document.path && !claimed {
                switch race {
                case .originalSwap: try replace(document, with: "external")
                case .stageSwap: try replace(stage, with: "else")
                case .stageMode: try widen(stage)
                default: break
                }
            } else if published, let backup, reading == backup.path {
                checkedBackupAfterPublication = true
                if race == .heldBackup { writeAfterReply = true }
                if race == .backupSwap { try replace(backup, with: "external") }
            } else if checkedBackupAfterPublication, reading == document.path, race == .finalSwap {
                try replace(document, with: "else")
            } else if claimed && !published {
                if race == .stageSwapAfterClaim { try replace(stage, with: "else") }
                if race == .stageModeAfterClaim { try widen(stage) }
            }
        }
        if !fired, published, type == 7 {
            if race == .publishedSwap { try replace(document, with: "external") }
            if race == .publishedMode { try widen(document) }
        }
        try await base.writePacket(packet)
    }
}

/// The real SFTP server with one more extension: it names `offering` (`check-file` or `md5-hash`)
/// in its VERSION packet, and this transport answers that request itself from the served file.
/// Counts how often a file is opened.
private final class DigestingSFTPTransport: SFTPByteTransport, @unchecked Sendable {
    private let base: any SFTPByteTransport
    private let offering: String?
    private let lock = NSLock()
    private var answers: [SFTPPacket] = []
    private var openCount = 0
    var opens: Int { lock.lock(); defer { lock.unlock() }; return openCount }
    var stderrText: String { base.stderrText }

    private let hidePosixRename: Bool
    private let onDigest: (@Sendable (URL) throws -> Void)?

    init(base: any SFTPByteTransport, offering: String?, hidePosixRename: Bool = false,
         onDigest: (@Sendable (URL) throws -> Void)? = nil) {
        self.base = base
        self.offering = offering
        self.hidePosixRename = hidePosixRename
        self.onDigest = onDigest
    }

    func start() async throws { try await base.start() }
    func close() async { await base.close() }

    private static func string(_ value: Data) -> Data {
        withUnsafeBytes(of: UInt32(value.count).bigEndian) { Data($0) } + value
    }

    func writePacket(_ packet: Data) async throws {
        // length (4), type (1), request id (4), then the request.
        let type = packet[packet.startIndex + 4]
        func field(at offset: inout Int) -> Data {
            let length = packet.subdata(in: offset..<(offset + 4)).reduce(0) { ($0 << 8) | Int($1) }
            defer { offset += 4 + length }
            return packet.subdata(in: (offset + 4)..<(offset + 4 + length))
        }
        if type == 3 { lock.lock(); openCount += 1; lock.unlock() }
        if type == 200, let offering {
            let id = packet.subdata(in: 5..<9).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            var offset = 9
            let name = String(decoding: field(at: &offset), as: UTF8.self)
            if name == "check-file-name" || name == "md5-hash" {
                precondition(name.hasPrefix(offering), "the client sent a request the server did not offer")
                let path = URL(fileURLWithPath: String(decoding: field(at: &offset), as: UTF8.self))
                let bytes = try Data(contentsOf: path)
                try onDigest?(path)
                let payload = name == "md5-hash"
                    ? Self.string(Data("md5-hash".utf8)) + Self.string(Data(Insecure.MD5.hash(data: bytes)))
                    : Self.string(Data("check-file".utf8)) + Self.string(Data("sha256".utf8)) + Data(SHA256.hash(data: bytes))
                lock.lock()
                answers.append(SFTPPacket(type: 201, id: id, payload: payload))
                lock.unlock()
                return
            }
        }
        try await base.writePacket(packet)
    }

    func readPacket() async throws -> SFTPPacket {
        lock.lock()
        let answer = answers.isEmpty ? nil : answers.removeFirst()
        lock.unlock()
        if let answer { return answer }
        let packet = try await base.readPacket()
        guard packet.type == 2, let offering else { return packet }
        let version = hidePosixRename ? packet.payload.prefix(4) : packet.payload
        return SFTPPacket(type: packet.type, id: packet.id,
                          payload: version + Self.string(Data(offering.utf8)) + Self.string(Data("1".utf8)))
    }
}
