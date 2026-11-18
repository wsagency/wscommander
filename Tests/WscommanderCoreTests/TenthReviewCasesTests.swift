import CryptoKit
import Darwin
import Foundation
import XCTest
@testable import WscommanderCore

/// The reviewed cases of the tenth review, written against the API both commits have, so that
/// the same file can be run at 32c4d1c (where each fails) and at the fixed commit.
final class TenthReviewCasesTests: XCTestCase {
    private var root: URL!
    private let old = Data("OLD".utf8), upload = Data("UPLOAD".utf8), theirs = Data("OTHER CLIENT".utf8)

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: "/tmp/wsc-r10-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDown() {
        guard root.path.hasPrefix("/tmp/wsc-r10-") else { return }
        try? FileManager.default.removeItem(at: root)
    }

    private func ftp(_ server: LoopbackFTPServer) -> FTPClient {
        FTPClient(profile: RemoteConnectionProfile(id: "r", host: "127.0.0.1", port: server.port, username: "fake",
                                                   tlsMode: RemoteTLSMode.none, allowsInsecureFTP: true), credentials: FixtureCredential())
    }

    private func file(_ name: String, _ data: Data) throws -> URL {
        let url = root.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private func sftpProfile(_ served: URL) -> RemoteConnectionProfile {
        RemoteConnectionProfile(id: "r", host: "127.0.0.1", username: "fixture", protocolKind: .sftp, initialPath: served.path)
    }

    private func sftpServer(_ served: URL) throws -> SFTPProcessTransport {
        let executable = URL(fileURLWithPath: "/usr/libexec/sftp-server")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: executable.path))
        return SFTPProcessTransport(executableURL: executable, arguments: ["-d", served.path])
    }

    /// The server with `check-file` added: it computes a digest of a file by its name.
    private func digestServer(_ served: URL) throws -> any SFTPByteTransport {
        FilteringTransport(base: try sftpServer(served), hidingPosixRename: false, offeringCheckFile: true, onRequest: { _ in })
    }

    private func reason(_ outcome: PaneOperationOutcome?) -> String {
        if case .failed(let reason)? = outcome { return reason }
        return ""
    }

    // MARK: 1. A staged upload is published only while its name holds what was sent

    /// An upload to an FTP server, told to replace. After its data has arrived, another client
    /// renames the staged upload away and puts its own file under that name. The client gave
    /// that file the final name, destroyed the old file, and reported success.
    func testItem1AnFTPUploadDoesNotPublishAFileThatTookTheStagedName() async throws {
        let replacement = Data("IRREPLACEABLE STAGE REPLACEMENT".utf8)
        let server = try LoopbackFTPServer(files: ["/final": old], afterStore: { server, staged in
            server.rename(staged, to: "/saved-stage")
            server.store(replacement, at: staged)
        })
        defer { server.stop() }
        let client = ftp(server), local = try file("input", upload)

        var failure = ""
        do { _ = try await client.upload(from: local, to: "/final", conflict: .replace) } catch { failure = error.localizedDescription }
        await client.disconnect()

        let staged = try XCTUnwrap(server.stagedPath, "\(server.commands)")
        XCTAssertEqual(server.files["/final"], old, "another client's file was published and the old file is gone: \(server.commands)")
        XCTAssertEqual(server.files[staged], replacement, "\(server.commands)")
        XCTAssertEqual(server.files["/saved-stage"], upload)
        XCTAssertTrue(failure.contains(staged), "the upload is reported as done, or the entry that stayed is not named: \(failure)")
    }

    /// A move of a 4 MiB file to an SFTP server (the system's `sftp-server`, with `check-file`
    /// added), through the pane operations. While the data is written, another client renames
    /// the staged upload away and puts its own file under that name. The move published that
    /// file, reported the item as completed, and deleted the local source.
    ///
    /// Since the thirteenth review the comparison is the server's digest alone: without one
    /// (OpenSSH's own server) an upload to a new name is not read back, and a move keeps its
    /// source instead (`ThirteenthReviewUploadPolicyTests`).
    func testItem1AnSFTPMoveDoesNotPublishAFileThatTookTheStagedNameAndKeepsItsSource() async throws {
        let served = try folder("served"), source = try file("final", Data(repeating: 65, count: 4 * 1024 * 1024))
        let final = served.appendingPathComponent("final"), profile = sftpProfile(served), theirs = theirs
        let client = SFTPClient(profile: profile, transport: try digestServer(served))
        let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in client }))
        let swapped = Names()

        let report = await operations.perform(.move([.local(source)], to: .remote(profileID: "r", path: served.path)), progress: { progress in
            guard progress.bytesCopied > 0, swapped.all.isEmpty,
                  let stage = (try? FileManager.default.contentsOfDirectory(at: served, includingPropertiesForKeys: nil))?
                    .first(where: { $0.lastPathComponent.hasPrefix(".ws-") }),
                  (try? FileManager.default.moveItem(at: stage, to: served.appendingPathComponent("saved-stage"))) != nil,
                  (try? theirs.write(to: stage)) != nil else { return }
            swapped.append(stage.lastPathComponent)
        })
        await client.disconnect()

        let stage = try XCTUnwrap(swapped.all.first, "the staged upload was never seen: \(report.items)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path), "the local source of the move was deleted: \(report.items)")
        XCTAssertNotEqual(try? Data(contentsOf: final), theirs, "another client's file was published: \(report.items)")
        XCTAssertEqual(try? Data(contentsOf: served.appendingPathComponent(stage)), theirs, "\(report.items)")
        XCTAssertTrue(reason(report.items.first?.outcome).contains(stage), "the entry that stayed is not named: \(report.items)")
    }

    // MARK: 2. A file that was set aside is put back only while its backup name still holds it

    /// An upload to an FTP server whose RNTO does not publish the staged file. After the old
    /// file was set aside, another client renames that backup away and puts its own file under
    /// the backup name. The rollback renamed that file to the destination.
    func testItem2AnFTPRollbackDoesNotRestoreAFileThatTookTheBackupName() async throws {
        let theirs = theirs
        let server = try LoopbackFTPServer(files: ["/final": old], reportsUnique: true, intercept: { server, command, argument in
            guard command == "RNTO", let source = server.renameSource else { return nil }
            if source == server.stagedPath { return "550 publication refused" }
            if source == "/final" {
                server.rename(source, to: "/saved-old")
                server.store(theirs, at: argument)
                server.note(backup: argument)
                return "250 renamed"
            }
            return nil
        })
        defer { server.stop() }
        let client = ftp(server), local = try file("input", upload)

        var failure = ""
        do { _ = try await client.upload(from: local, to: "/final", conflict: .replace) } catch { failure = error.localizedDescription }
        await client.disconnect()

        let backup = try XCTUnwrap(server.backupPath, "\(server.commands)")
        XCTAssertNil(server.files["/final"], "another client's file was put in the destination's place: \(server.commands)")
        XCTAssertEqual(server.files[backup], theirs, "\(server.commands)")
        XCTAssertEqual(server.files["/saved-old"], old)
        XCTAssertTrue(failure.contains(backup), "the backup name is not given: \(failure)")
    }

    /// The same on an SFTP server without `posix-rename@openssh.com`: the request that
    /// publishes the staged upload is refused after the backup was swapped. The server
    /// computes digests; without them it gets no replacing upload since the twelfth review.
    func testItem2AnSFTPRollbackDoesNotRestoreAFileThatTookTheBackupName() async throws {
        let served = try folder("served"), local = try file("input", upload), final = served.appendingPathComponent("final")
        try old.write(to: final)
        let theirs = theirs, old = old, swapped = Names()
        // SSH_FXP_RENAME is 18: the first sets the old file aside, the second publishes.
        let transport = ScriptedSFTPTransport(base: try digestServer(served), hidingPosixRename: true) { type, count in
            guard type == 18, count == 2 else { return .forward }
            if let backup = (try? FileManager.default.contentsOfDirectory(at: served, includingPropertiesForKeys: nil))?
                .first(where: { (try? Data(contentsOf: $0)) == old }),
               (try? FileManager.default.moveItem(at: backup, to: served.appendingPathComponent("saved-old"))) != nil,
               (try? theirs.write(to: backup)) != nil {
                swapped.append(backup.lastPathComponent)
            }
            return .refuse
        }
        let client = SFTPClient(profile: sftpProfile(served), transport: transport)

        var failure = ""
        do { _ = try await client.upload(from: local, to: final.path, conflict: .replace) } catch { failure = error.localizedDescription }
        await client.disconnect()

        let backup = try XCTUnwrap(swapped.all.first, failure)
        XCTAssertNotEqual(try? Data(contentsOf: final), theirs, "another client's file was put in the destination's place: \(failure)")
        XCTAssertEqual(try? Data(contentsOf: served.appendingPathComponent(backup)), theirs, failure)
        XCTAssertEqual(try? Data(contentsOf: served.appendingPathComponent("saved-old")), old)
        XCTAssertTrue(failure.contains(backup), "the backup name is not given: \(failure)")
    }

    // MARK: 3. A rename whose answer is lost is reported with both names

    /// An FTP server refuses to replace, renames the old file to the backup name, and closes
    /// the connection before it answers. The upload failed with "connection lost" only: the
    /// destination was gone and nothing said where the old file was. With the `unique` fact
    /// the client can see that the backup is the old file and puts it back; without it, the
    /// failure gives the backup name.
    func testItem3AnFTPBackupRenameWhoseReplyIsLostDoesNotLoseTrackOfTheOldFile() async throws {
        let local = try file("input", upload)
        for reportsUnique in [true, false] {
            let server = try LoopbackFTPServer(files: ["/final": old], reportsUnique: reportsUnique, intercept: { server, command, argument in
                guard command == "RNTO", let source = server.renameSource else { return nil }
                if source == server.stagedPath, argument == "/final", server.files["/final"] != nil { return "550 replacement refused" }
                if source == "/final", server.backupPath == nil {
                    server.rename(source, to: argument)
                    server.note(backup: argument)
                    return LoopbackFTPServer.hangUp
                }
                return nil
            })
            defer { server.stop() }
            let client = ftp(server)

            var failure = ""
            do { _ = try await client.upload(from: local, to: "/final", conflict: .replace) } catch { failure = error.localizedDescription }
            await client.disconnect()

            let backup = try XCTUnwrap(server.backupPath, "\(server.commands)")
            XCTAssertFalse(failure.isEmpty, "\(server.commands)")
            XCTAssertNotEqual(server.files["/final"], upload, "\(server.commands)")
            if server.files["/final"] == old {
                XCTAssertTrue(reportsUnique, "the old file was put back without evidence that the backup is that file: \(server.commands)")
                XCTAssertNil(server.files[backup])
            } else {
                XCTAssertEqual(server.files[backup], old, "\(server.commands)")
                XCTAssertTrue(failure.contains(backup), "the old file is under a hidden name that the failure does not give (unique: \(reportsUnique)): \(failure)")
            }
        }
    }

    /// The same on an SFTP server without `posix-rename@openssh.com`, which computes digests:
    /// the connection is lost after the server renamed the old file aside and before its
    /// answer is read.
    func testItem3AnSFTPBackupRenameWhoseReplyIsLostNamesTheBackup() async throws {
        let served = try folder("served"), local = try file("input", upload), final = served.appendingPathComponent("final")
        try old.write(to: final)
        let transport = ScriptedSFTPTransport(base: try digestServer(served), hidingPosixRename: true) { type, count in
            type == 18 && count == 1 ? .loseReply : .forward
        }
        let client = SFTPClient(profile: sftpProfile(served), transport: transport)

        var failure = ""
        do { _ = try await client.upload(from: local, to: final.path, conflict: .replace) } catch { failure = error.localizedDescription }
        await client.disconnect()

        XCTAssertFalse(failure.isEmpty)
        if (try? Data(contentsOf: final)) != old {
            let names = try FileManager.default.contentsOfDirectory(atPath: served.path)
            let backups = names.filter { (try? Data(contentsOf: served.appendingPathComponent($0))) == old }
            XCTAssertEqual(backups.count, 1, "\(names)")
            XCTAssertTrue(backups.allSatisfy { failure.contains($0) }, "the old file is under a hidden name that the failure does not give: \(failure)")
        }
    }

    /// The request that gives the staged upload its final name is carried out, and its answer
    /// is lost. The upload failed with "connection lost" only, although the file was in place.
    func testItem3APublicationWhoseReplyIsLostSaysWhereTheUploadMayBe() async throws {
        let local = try file("input", upload)
        let server = try LoopbackFTPServer(files: [:], intercept: { server, command, argument in
            guard command == "RNTO", let source = server.renameSource, source == server.stagedPath else { return nil }
            server.rename(source, to: argument)
            return LoopbackFTPServer.hangUp
        })
        defer { server.stop() }
        let ftpClient = ftp(server)
        var failure = ""
        do { _ = try await ftpClient.upload(from: local, to: "/final", conflict: .fail) } catch { failure = error.localizedDescription }
        await ftpClient.disconnect()
        XCTAssertEqual(server.files["/final"], upload, "\(server.commands)")
        XCTAssertTrue(failure.contains("/final"), "FTP: the failure does not say that the upload may be in place: \(failure)")

        let served = try folder("served"), final = served.appendingPathComponent("final")
        let transport = ScriptedSFTPTransport(base: try sftpServer(served), hidingPosixRename: false) { type, count in
            type == 18 && count == 1 ? .loseReply : .forward
        }
        let sftpClient = SFTPClient(profile: sftpProfile(served), transport: transport)
        failure = ""
        do { _ = try await sftpClient.upload(from: local, to: final.path, conflict: .fail) } catch { failure = error.localizedDescription }
        await sftpClient.disconnect()
        XCTAssertEqual(try? Data(contentsOf: final), upload, failure)
        XCTAssertTrue(failure.contains(final.path), "SFTP: the failure does not say that the upload may be in place: \(failure)")
    }

    // MARK: 4. A work folder is not everything that is in it

    /// The output in an operation's work folder is renamed away and another file is put under
    /// its name before the output is handed over. That file was handed over as the output.
    func testItem4AWorkFolderDoesNotDeliverWhatTookItsOutputsName() throws {
        let staged = root.appendingPathComponent("stage")
        let work = try StagedEntry.Workshop(for: staged)
        try Data("ORIGINAL".utf8).write(to: work.output)
        try FileManager.default.moveItem(at: work.output, to: root.appendingPathComponent("saved"))
        try Data("FOREIGN OUTPUT".utf8).write(to: work.output)

        var failure = ""
        do { _ = try work.deliver() } catch { failure = error.localizedDescription }

        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path), "what took the output's name was handed over as the output")
        XCTAssertEqual(try? String(contentsOf: work.output, encoding: .utf8), "FOREIGN OUTPUT", "what took the output's name was removed: \(failure)")
        XCTAssertTrue(failure.contains(work.output.path), "the entry that stayed is not named: \(failure)")
    }

    /// An unrelated folder is moved into an operation's work folder before the operation gives
    /// up. Its contents were deleted with the work folder.
    func testItem4AWorkFolderDoesNotRemoveWhatWasMovedIntoIt() throws {
        let work = try StagedEntry.Workshop(for: root.appendingPathComponent("other"))
        let foreign = try folder("foreign")
        try Data("IRREPLACEABLE".utf8).write(to: foreign.appendingPathComponent("keep"))
        let injected = work.folder.appendingPathComponent("injected", isDirectory: true)
        try FileManager.default.moveItem(at: foreign, to: injected)

        let failure = work.abandon(after: CorePOSIXError(code: EIO, path: "probe")).localizedDescription

        XCTAssertEqual(try? String(contentsOf: injected.appendingPathComponent("keep"), encoding: .utf8), "IRREPLACEABLE",
                       "an unrelated folder that was moved into the work folder was emptied: \(failure)")
        XCTAssertTrue(failure.contains(injected.path), "the entry that stayed is not named: \(failure)")
    }

    /// A volume is mounted on a folder inside the work folder. The removal went into it.
    func testItem4AWorkFolderIsNotEmptiedAcrossAMountPoint() throws {
        let work = try StagedEntry.Workshop(for: root.appendingPathComponent("other"))
        let mountPoint = work.folder.appendingPathComponent("volume", isDirectory: true), image = root.appendingPathComponent("volume.dmg")
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: false)
        try XCTSkipUnless(Self.hdiutil("create", "-size", "2m", "-fs", "HFS+", "-volname", "wsc-r10", "-quiet", image.path)
                          && Self.hdiutil("attach", image.path, "-mountpoint", mountPoint.path, "-nobrowse", "-noautoopen", "-quiet"),
                          "no disk image could be mounted here")
        defer { if !Self.hdiutil("detach", mountPoint.path, "-quiet") { _ = Self.hdiutil("detach", mountPoint.path, "-force", "-quiet") } }
        try Data("IRREPLACEABLE".utf8).write(to: mountPoint.appendingPathComponent("keep"))

        let failure = work.abandon(after: CorePOSIXError(code: EIO, path: "probe")).localizedDescription

        XCTAssertEqual(try? String(contentsOf: mountPoint.appendingPathComponent("keep"), encoding: .utf8), "IRREPLACEABLE",
                       "the removal went into another volume: \(failure)")
        XCTAssertTrue(failure.contains(work.folder.path), "the folder that stayed is not named: \(failure)")
    }

    private static func hdiutil(_ arguments: String...) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    // MARK: 5. A work folder that cannot be removed is reported

    /// A file is added to a ZIP archive. While it is added, the folder the rewrite works in
    /// loses its write permission, so it cannot be emptied afterwards. The operation reported
    /// the item as completed and did not mention the folder it left behind.
    func testItem5AnArchiveRewriteThatCannotRemoveItsWorkFolderSaysWhereItIs() async throws {
        let archive = root.appendingPathComponent("archive.zip")
        let seed = try file("seed", Data("seed".utf8)), incoming = try file("incoming", Data(repeating: 65, count: 1024 * 1024))
        _ = try ZipArchiveWriter.create(from: [seed], at: archive)
        let locked = Names(), temporary = FileManager.default.temporaryDirectory
        let before = Set((try? FileManager.default.contentsOfDirectory(atPath: temporary.path)) ?? [])
        // Only the test's own rewrite folder is touched, and its permission is given back.
        defer { for path in locked.all { _ = chmod(path, 0o700) } }

        let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: []))
        let report = await operations.perform(.copy([.local(incoming)], to: .archive(archiveURL: archive, innerPath: "")), progress: { _ in
            guard locked.all.isEmpty else { return }
            for name in (try? FileManager.default.contentsOfDirectory(atPath: temporary.path)) ?? []
            where name.hasPrefix("wscommander-zip-rewrite-") && !before.contains(name) {
                let path = temporary.appendingPathComponent(name).path
                if chmod(path, 0o500) == 0 { locked.append(path) }
            }
        })

        let folder = try XCTUnwrap(locked.all.first, "the rewrite's work folder was never seen: \(report.items)")
        if FileManager.default.fileExists(atPath: folder) {
            XCTAssertTrue(reason(report.items.first?.outcome).contains(folder), "a work folder stayed and the result does not name it: \(report.items)")
        }
    }
}

/// What the fixes of the tenth review add beyond the reviewed cases; these use what only the
/// fixed commit has.
final class TenthReviewFollowUpTests: XCTestCase {
    private var root: URL!
    private let old = Data("OLD".utf8), upload = Data("UPLOAD".utf8), theirs = Data("IRREPLACEABLE".utf8)

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: "/tmp/wsc-r10-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDown() {
        guard root.path.hasPrefix("/tmp/wsc-r10-") else { return }
        try? FileManager.default.removeItem(at: root)
    }

    private func ftp(_ server: LoopbackFTPServer) -> FTPClient {
        FTPClient(profile: RemoteConnectionProfile(id: "r", host: "127.0.0.1", port: server.port, username: "fake",
                                                   tlsMode: RemoteTLSMode.none, allowsInsecureFTP: true), credentials: FixtureCredential())
    }

    private func file(_ name: String, _ data: Data) throws -> URL {
        let url = root.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private func reason(_ outcome: PaneOperationOutcome?) -> String {
        if case .failed(let reason)? = outcome { return reason }
        return ""
    }

    private func sftpProfile(_ served: URL) -> RemoteConnectionProfile {
        RemoteConnectionProfile(id: "r", host: "127.0.0.1", username: "fixture", protocolKind: .sftp, initialPath: served.path)
    }

    private func sftpServer(_ served: URL) throws -> SFTPProcessTransport {
        let executable = URL(fileURLWithPath: "/usr/libexec/sftp-server")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: executable.path))
        return SFTPProcessTransport(executableURL: executable, arguments: ["-d", served.path])
    }

    /// A folder `docs` with two files of 1 MiB, to pack.
    private func documents() throws -> URL {
        let docs = try folder("docs")
        try Data(repeating: 65, count: 1_048_576).write(to: docs.appendingPathComponent("a.bin"))
        try Data(repeating: 66, count: 1_048_576).write(to: docs.appendingPathComponent("b.bin"))
        return docs
    }

    /// The first entry of `folder` whose name starts with `prefix`.
    private static func entry(in folder: URL, prefix: String) -> URL? {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?.first { $0.lastPathComponent.hasPrefix(prefix) }
    }

    // MARK: Remote: the proof before a publication, and the evidence before a rollback

    /// A server that computes digests is asked for one directly before the rename, and the
    /// file is not read back. A file that took the staged name is not published.
    func testAnFTPServerWithDigestsIsAskedForOneDirectlyBeforeTheRename() async throws {
        let local = try file("input", upload)
        var server = try LoopbackFTPServer(files: [:], features: ["HASH SHA-256*;"])
        var client = ftp(server)
        _ = try await client.upload(from: local, to: "/final", conflict: .fail)
        await client.disconnect()
        server.stop()
        XCTAssertEqual(server.files, ["/final": upload])
        let staged = try XCTUnwrap(server.stagedPath)
        XCTAssertFalse(server.commands.contains { $0.hasPrefix("RETR") }, "\(server.commands)")
        let rename = try XCTUnwrap(server.commands.firstIndex(of: "RNFR \(staged)"), "\(server.commands)")
        XCTAssertEqual(server.commands[rename - 1], "HASH \(staged)", "the digest is not the last thing asked before the rename: \(server.commands)")

        let theirs = theirs
        server = try LoopbackFTPServer(files: [:], features: ["HASH SHA-256*;"], afterStore: { server, staged in
            server.rename(staged, to: "/saved-stage")
            server.store(theirs, at: staged)
        })
        defer { server.stop() }
        client = ftp(server)
        var failure = ""
        do { _ = try await client.upload(from: local, to: "/final", conflict: .fail) } catch { failure = error.localizedDescription }
        await client.disconnect()
        XCTAssertNil(server.files["/final"], "\(server.commands)")
        XCTAssertEqual(server.stagedPath.flatMap { server.files[$0] }, theirs)
        XCTAssertTrue(server.stagedPath.map(failure.contains) == true, failure)
    }

    /// A server without digests has the staged file of a replacing upload read back before
    /// the final name is looked up. Where its MLST has a `unique` fact, that fact is asked
    /// for again directly before the rename: a file that takes the staged name during the
    /// lookups is not published. (An upload to a name that must be unused is not read back
    /// since the thirteenth review, so this is the replacing upload.)
    func testTheUniqueFactShowsAFileThatTookTheStagedNameAfterItWasReadBack() async throws {
        let local = try file("input", upload), theirs = theirs
        let server = try LoopbackFTPServer(files: ["/final": old], reportsUnique: true, intercept: { server, command, argument in
            // The lookup of the final name comes after the read-back.
            if command == "MLST", argument == "/final", let staged = server.stagedPath, server.files["/saved-stage"] == nil,
               server.commands.contains("RETR \(staged)") {
                server.rename(staged, to: "/saved-stage")
                server.store(theirs, at: staged)
            }
            return nil
        })
        defer { server.stop() }
        let client = ftp(server)

        var failure = ""
        do { _ = try await client.upload(from: local, to: "/final", conflict: .replace) } catch { failure = error.localizedDescription }
        await client.disconnect()

        let staged = try XCTUnwrap(server.stagedPath)
        XCTAssertEqual(server.files["/saved-stage"], upload, "the staged file was not swapped: \(server.commands)")
        XCTAssertEqual(server.files["/final"], old, "\(server.commands)")
        XCTAssertEqual(server.files[staged], theirs)
        XCTAssertTrue(failure.contains(staged), failure)
    }

    /// On an FTP server that gives a file no identity (no `unique` fact, no digest), nothing
    /// shows that the backup name still holds the file that was set aside: it is not put
    /// back, and the failure gives its name.
    func testAnFTPRollbackWithoutAnIdentityKeepsTheBackupAndNamesIt() async throws {
        let local = try file("input", upload)
        let server = try LoopbackFTPServer(files: ["/final": old], intercept: { server, command, argument in
            guard command == "RNTO", let source = server.renameSource else { return nil }
            if source == server.stagedPath { return "550 publication refused" }
            if source == "/final" { server.note(backup: argument) }
            return nil
        })
        defer { server.stop() }
        let client = ftp(server)

        var failure = ""
        do { _ = try await client.upload(from: local, to: "/final", conflict: .replace) } catch { failure = error.localizedDescription }
        await client.disconnect()

        let backup = try XCTUnwrap(server.backupPath, "\(server.commands)")
        XCTAssertEqual(server.files, [backup: old], "\(server.commands)")
        XCTAssertTrue(failure.contains(backup), failure)
    }

    /// A move to an SFTP server whose answer to the publishing rename is lost keeps its local
    /// source, and says where the upload may be.
    func testAMoveWhosePublicationWasNotAnsweredKeepsItsSource() async throws {
        let served = try folder("served"), source = try file("final", upload), profile = sftpProfile(served)
        let transport = ScriptedSFTPTransport(base: try sftpServer(served), hidingPosixRename: false) { type, count in
            type == 18 && count == 1 ? .loseReply : .forward
        }
        let client = SFTPClient(profile: profile, transport: transport)
        let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in client }))

        let report = await operations.perform(.move([.local(source)], to: .remote(profileID: "r", path: served.path)))
        await client.disconnect()

        XCTAssertEqual(try Data(contentsOf: source), upload, "\(report.items)")
        XCTAssertTrue(reason(report.items.first?.outcome).contains(served.appendingPathComponent("final").path), "\(report.items)")
    }

    // MARK: Work folders: what is handed over, and what is removed

    /// What the operation's own code creates in a work folder is handed over; the same output
    /// swapped afterwards is not. A download by the SFTP client records the file it creates.
    func testAWorkshopHandsOverWhatItsProducerRecordedAndNothingThatTookItsName() async throws {
        let served = try folder("served"), out = try folder("out")
        try upload.write(to: served.appendingPathComponent("source"))
        let client = SFTPClient(profile: sftpProfile(served), transport: try sftpServer(served))
        defer { Task { await client.disconnect() } }

        var work = try StagedEntry.Workshop(for: out.appendingPathComponent(".staged"))
        _ = try await work.producing { try await client.download(from: served.appendingPathComponent("source").path, to: work.output, conflict: .fail) }
        XCTAssertFalse(work.work.contents.isEmpty, "the client did not record the file it created")
        let delivered = try work.deliver()
        XCTAssertEqual(StagedEntry.identity(at: work.staged), delivered)
        XCTAssertEqual(try Data(contentsOf: work.staged), upload)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path), [".staged"])

        work = try StagedEntry.Workshop(for: out.appendingPathComponent(".second"))
        _ = try await work.producing { try await client.download(from: served.appendingPathComponent("source").path, to: work.output, conflict: .fail) }
        try FileManager.default.moveItem(at: work.output, to: out.appendingPathComponent("saved"))
        try theirs.write(to: work.output)
        XCTAssertThrowsError(try work.deliver()) { XCTAssertTrue($0.localizedDescription.contains(work.output.path), $0.localizedDescription) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: work.staged.path))
        XCTAssertEqual(try Data(contentsOf: work.output), theirs)
    }

    /// While a folder is extracted from a ZIP archive, another program puts a file into the
    /// extraction's folder. That file does not reach the destination, is not deleted, and
    /// the item fails naming it.
    func testAnExtractionDoesNotHandOverOrRemoveWhatWasPutIntoItsFolder() async throws {
        let docs = try documents(), out = try folder("out"), theirs = theirs
        for format in [ArchiveFormat.zip, .tar, .tarGzip] {
            let archive = root.appendingPathComponent("docs.\(format.filenameExtension)")
            switch format {
            case .zip: _ = try ZipArchiveWriter.create(from: [docs], at: archive)
            case .tar: _ = try TarArchiveWriter.create(from: [docs], at: archive, options: ArchivePackOptions(format: .tar), progress: nil)
            default: _ = try BsdtarArchiveWriter.create(from: [docs], at: archive, options: ArchivePackOptions(format: format), progress: nil)
            }
            let destination = try folder("out-\(format.rawValue)"), planted = Names()
            let report = await PaneFileOperations(remote: RemotePaneLocationProvider(profiles: []))
                .perform(.copy([.archive(archiveURL: archive, path: "docs")], to: .local(destination)), progress: { _ in
                    guard planted.all.isEmpty, let staging = Self.entry(in: destination, prefix: ".wscommander-extract-") else { return }
                    let intruder = staging.appendingPathComponent("docs-of-another-program", isDirectory: true)
                    guard (try? FileManager.default.createDirectory(at: intruder, withIntermediateDirectories: false)) != nil,
                          (try? theirs.write(to: intruder.appendingPathComponent("keep"))) != nil else { return }
                    planted.append(intruder.path)
                })

            let intruder = try XCTUnwrap(planted.all.first, "\(format): the extraction's folder was never seen: \(report.items)")
            XCTAssertEqual(try? Data(contentsOf: URL(fileURLWithPath: intruder).appendingPathComponent("keep")), theirs,
                           "\(format): what another program put into the folder was removed: \(report.items)")
            XCTAssertTrue(reason(report.items.first?.outcome).contains("/docs-of-another-program"), "\(format): \(report.items)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("docs-of-another-program").path))
            XCTAssertEqual(try? Data(contentsOf: destination.appendingPathComponent("docs/a.bin")).count, 1_048_576, "\(format): \(report.items)")
        }
        _ = out
    }

    /// The same when the whole archive is extracted, so that everything in the extraction's
    /// folder is a source: the entry of another program is not copied.
    func testAnExtractionOfAWholeArchiveDeliversOnlyWhatItExtracted() async throws {
        let docs = try documents(), archive = root.appendingPathComponent("docs.zip"), destination = try folder("out"), theirs = theirs
        _ = try ZipArchiveWriter.create(from: [docs], at: archive)
        let planted = Names()

        let report = await PaneFileOperations(remote: RemotePaneLocationProvider(profiles: []))
            .perform(.copy([.archive(archiveURL: archive, path: "")], to: .local(destination)), progress: { _ in
                guard planted.all.isEmpty, let staging = Self.entry(in: destination, prefix: ".wscommander-extract-"),
                      FileManager.default.fileExists(atPath: staging.appendingPathComponent("docs").path) else { return }
                // One entry next to the extracted folder, and one inside it.
                let beside = staging.appendingPathComponent("beside.txt"), inside = staging.appendingPathComponent("docs/inside.txt")
                guard (try? theirs.write(to: beside)) != nil, (try? theirs.write(to: inside)) != nil else { return }
                planted.append(beside.path)
                planted.append(inside.path)
            })

        XCTAssertEqual(planted.all.count, 2, "the extraction's folder was never seen: \(report.items)")
        for path in planted.all {
            XCTAssertEqual(try? Data(contentsOf: URL(fileURLWithPath: path)), theirs, "\(path) was removed: \(report.items)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("beside.txt").path), "\(report.items)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("docs/inside.txt").path), "\(report.items)")
        let failure = reason(report.items.first?.outcome)
        XCTAssertTrue(failure.contains("/beside.txt") || failure.contains("/docs/inside.txt"), "\(report.items)")
    }

    /// A file out of an archive that is uploaded to a server is the file the extraction made:
    /// one that another program put into the extraction's folder is not uploaded.
    func testAnUploadOutOfAnArchiveSendsOnlyWhatWasExtracted() async throws {
        let docs = try documents(), archive = root.appendingPathComponent("docs.zip"), served = try folder("served"), theirs = theirs
        _ = try ZipArchiveWriter.create(from: [docs], at: archive)
        let profile = sftpProfile(served), client = SFTPClient(profile: profile, transport: try sftpServer(served))
        let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in client }))
        let planted = Names(), temporary = FileManager.default.temporaryDirectory
        let before = Set((try? FileManager.default.contentsOfDirectory(atPath: temporary.path)) ?? [])

        let report = await operations.perform(.copy([.archive(archiveURL: archive, path: "docs")], to: .remote(profileID: "r", path: served.path)), progress: { _ in
            guard planted.all.isEmpty else { return }
            for name in (try? FileManager.default.contentsOfDirectory(atPath: temporary.path)) ?? []
            where name.hasPrefix("wscommander-extract-") && !before.contains(name) {
                let inside = temporary.appendingPathComponent(name).appendingPathComponent("docs/inside.txt")
                if (try? theirs.write(to: inside)) != nil { planted.append(inside.path) }
            }
        })
        await client.disconnect()

        // The planted file stays in the extraction's folder, in the system's temporary folder:
        // the operation rightly left it, and the test deletes nothing outside its own folder.
        let inside = try XCTUnwrap(planted.all.first, "the extraction's folder was never seen: \(report.items)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: served.appendingPathComponent("docs/inside.txt").path), "\(report.items)")
        XCTAssertEqual(try? Data(contentsOf: URL(fileURLWithPath: inside)), theirs, "\(report.items)")
        XCTAssertTrue(reason(report.items.first?.outcome).contains("/docs/inside.txt"), "\(report.items)")
    }

    /// The local engine, given a work folder's record, moves a folder as a whole only when
    /// everything below it is on that record, and copies a file only when it is.
    func testTheEngineTransfersOutOfAWorkFolderOnlyWhatItRecords() async throws {
        let work = try StagedEntry.createFolder(at: root.appendingPathComponent("work", isDirectory: true)), out = try folder("out")
        let tree = work.url.appendingPathComponent("tree", isDirectory: true)
        try work.createFolders(to: tree.appendingPathComponent("sub"))
        close(try work.createFile(at: tree.appendingPathComponent("sub/ours")).descriptor)
        close(try work.createFile(at: work.url.appendingPathComponent("single")).descriptor)
        let engine = LocalFileOperations().delivering(from: work)

        // Unknown below the folder: it is not renamed into the destination.
        try theirs.write(to: tree.appendingPathComponent("sub/theirs"))
        var report = await engine.perform(.move(sources: [tree], destinationDirectory: out), resolveConflict: { _ in .cancelRemaining }, progress: { _ in })
        guard case .failed(let reason)? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
        XCTAssertTrue(reason.contains(tree.appendingPathComponent("sub/theirs").path), reason)
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.appendingPathComponent("tree").path))
        XCTAssertEqual(try Data(contentsOf: tree.appendingPathComponent("sub/theirs")), theirs)

        // A file that took a recorded file's name is not copied.
        try FileManager.default.removeItem(at: work.url.appendingPathComponent("single"))
        try theirs.write(to: work.url.appendingPathComponent("single"))
        report = await engine.withSettings(OperationSettings(cloneEnabled: false))
            .perform(.copy(sources: [work.url.appendingPathComponent("single")], destinationDirectory: out), resolveConflict: { _ in .cancelRemaining }, progress: { _ in })
        guard case .failed(let second)? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
        XCTAssertTrue(second.contains(work.url.appendingPathComponent("single").path), second)
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.appendingPathComponent("single").path))

        // Without the unknown entry the folder moves.
        try FileManager.default.removeItem(at: tree.appendingPathComponent("sub/theirs"))
        report = await engine.perform(.move(sources: [tree], destinationDirectory: out), resolveConflict: { _ in .cancelRemaining }, progress: { _ in })
        XCTAssertEqual(report.items.map(\.outcome), [.completed], "\(report.items)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.appendingPathComponent("tree/sub/ours").path))
    }

    /// What a tool wrote by path is recorded when it has exited, and only what it was asked
    /// to make: by path, kind, and size. Nothing on another device is recorded or entered.
    func testAToolsOutputIsRecordedByWhatWasAskedForAndNotAcrossAMountPoint() throws {
        let work = try StagedEntry.createFolder(at: root.appendingPathComponent("work", isDirectory: true))
        let made = work.url.appendingPathComponent("made", isDirectory: true)
        try FileManager.default.createDirectory(at: made.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try Data("12345".utf8).write(to: made.appendingPathComponent("sub/file"))
        try Data("123".utf8).write(to: made.appendingPathComponent("short"))
        try Data("x".utf8).write(to: made.appendingPathComponent("unlisted"))
        try FileManager.default.createDirectory(at: made.appendingPathComponent("kind"), withIntermediateDirectories: false)

        work.adopt([StagedEntry.Expected(path: "made/sub/file", kind: .file, size: 5),
                    StagedEntry.Expected(path: "made/short", kind: .file, size: 4),
                    StagedEntry.Expected(path: "made/kind", kind: .file)])

        XCTAssertTrue(work.owns(made) && work.owns(made.appendingPathComponent("sub")) && work.owns(made.appendingPathComponent("sub/file")))
        XCTAssertFalse(work.owns(made.appendingPathComponent("short")), "a file of another size than the archive lists was recorded")
        XCTAssertFalse(work.owns(made.appendingPathComponent("unlisted")), "an entry the archive does not list was recorded")
        XCTAssertFalse(work.owns(made.appendingPathComponent("kind")), "a folder was recorded where the archive lists a file")
        XCTAssertNotNil(work.unknownEntry(in: made))

        // What was recorded goes; the rest stays and is named.
        let leftover = try XCTUnwrap(work.remove())
        XCTAssertFalse(FileManager.default.fileExists(atPath: made.appendingPathComponent("sub").path))
        for name in ["short", "unlisted", "kind"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: made.appendingPathComponent(name).path), name)
            XCTAssertTrue(leftover.contains("/work/made/\(name)"), leftover)
        }
        XCTAssertTrue(leftover.contains("/work."), leftover)
    }

    /// A volume mounted on a folder the operation made in its work folder: what is on it is
    /// not recorded as a tool's output, and the removal does not go into it.
    func testNothingOnAVolumeMountedInAWorkFolderIsRecordedOrRemoved() throws {
        let work = try StagedEntry.createFolder(at: root.appendingPathComponent("work", isDirectory: true))
        let mountPoint = work.url.appendingPathComponent("volume", isDirectory: true), image = root.appendingPathComponent("volume.dmg")
        try work.createFolders(to: mountPoint)
        close(try work.createFile(at: work.url.appendingPathComponent("ours")).descriptor)
        try XCTSkipUnless(Self.hdiutil("create", "-size", "2m", "-fs", "HFS+", "-volname", "wsc-r10", "-quiet", image.path)
                          && Self.hdiutil("attach", image.path, "-mountpoint", mountPoint.path, "-nobrowse", "-noautoopen", "-quiet"),
                          "no disk image could be mounted here")
        var mounted = true
        defer { if mounted, !Self.hdiutil("detach", mountPoint.path, "-quiet") { _ = Self.hdiutil("detach", mountPoint.path, "-force", "-quiet") } }
        try theirs.write(to: mountPoint.appendingPathComponent("keep"))

        work.adopt([StagedEntry.Expected(path: "volume/keep", kind: .file)])
        XCTAssertFalse(work.owns(mountPoint.appendingPathComponent("keep")), "an entry on another device was recorded")
        XCTAssertFalse(work.owns(mountPoint), "a mounted volume was taken for the folder it is mounted on")
        let leftover = try XCTUnwrap(work.remove())
        XCTAssertTrue(leftover.contains("/work/volume"), leftover)
        XCTAssertEqual(try Data(contentsOf: mountPoint.appendingPathComponent("keep")), theirs)
        XCTAssertFalse(FileManager.default.fileExists(atPath: work.url.appendingPathComponent("ours").path), "what was recorded was not removed")

        // Without the volume, the folder it was mounted on is the operation's again, and goes.
        mounted = !Self.hdiutil("detach", mountPoint.path, "-quiet")
        try XCTSkipIf(mounted, "the disk image could not be detached")
        XCTAssertNil(work.remove())
        XCTAssertFalse(FileManager.default.fileExists(atPath: work.url.path))
    }

    /// A work folder that is moved away while it is emptied is left as it is from then on.
    func testAWorkFolderThatWasMovedIsNotEmptiedWhereItIsNow() throws {
        let work = try StagedEntry.createFolder(at: root.appendingPathComponent("work", isDirectory: true))
        for name in ["a", "b", "c", "d"] { close(try work.createFile(at: work.url.appendingPathComponent(name)).descriptor) }
        let moved = root.appendingPathComponent("moved", isDirectory: true)
        let asked = Names()

        let leftover = work.remove(before: { _, _ in
            asked.append("asked")
            // Before the second entry: the folder goes somewhere else.
            if asked.all.count == 2 { try FileManager.default.moveItem(at: work.url, to: moved) }
        })

        XCTAssertTrue(leftover?.contains("/moved") == true, "the folder that stayed is not named where it is now: \(leftover ?? "nil")")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: moved.path).count, 3, "the folder was emptied after it was moved")
    }

    /// The folder a TAR rewrite works in is reported like a ZIP rewrite's when it cannot be
    /// removed, and the archive is left as it was.
    func testATarRewriteThatCannotRemoveItsWorkFolderSaysWhereItIs() async throws {
        let archive = root.appendingPathComponent("archive.tar")
        let seed = try file("seed", Data("seed".utf8)), incoming = try file("incoming", Data(repeating: 65, count: 1024 * 1024))
        _ = try TarArchiveWriter.create(from: [seed], at: archive, options: ArchivePackOptions(format: .tar), progress: nil)
        let before = try Data(contentsOf: archive)
        let locked = Names(), temporary = FileManager.default.temporaryDirectory
        let known = Set((try? FileManager.default.contentsOfDirectory(atPath: temporary.path)) ?? [])
        defer { for path in locked.all { _ = chmod(path, 0o700) } }

        let report = await PaneFileOperations(remote: RemotePaneLocationProvider(profiles: []))
            .perform(.copy([.local(incoming)], to: .archive(archiveURL: archive, innerPath: "")), progress: { _ in
                guard locked.all.isEmpty else { return }
                for name in (try? FileManager.default.contentsOfDirectory(atPath: temporary.path)) ?? []
                where name.hasPrefix("wscommander-tar-rewrite-") && !known.contains(name) {
                    let path = temporary.appendingPathComponent(name).path
                    if chmod(path, 0o500) == 0 { locked.append(path) }
                }
            })

        let folder = try XCTUnwrap(locked.all.first, "the rewrite's work folder was never seen: \(report.items)")
        XCTAssertTrue(reason(report.items.first?.outcome).contains(folder), "\(report.items)")
        XCTAssertEqual(try Data(contentsOf: archive), before, "the archive was changed although the rewrite failed")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted(), ["archive.tar", "incoming", "seed"])
    }

    private static func hdiutil(_ arguments: String...) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}

/// The FTP rows of the upload policy the user decided on with the thirteenth review (the SFTP
/// rows are in ThirteenthReviewCasesTests.swift). A server "with a digest" names `HASH` in FEAT.
final class ThirteenthReviewFTPUploadPolicyTests: XCTestCase {
    private var root: URL!
    private let old = Data("OLD".utf8), upload = Data("UPLOAD".utf8)

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: "/tmp/wsc-r13-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDown() {
        guard root.path.hasPrefix("/tmp/wsc-r13-") else { return }
        try? FileManager.default.removeItem(at: root)
    }

    private func profile(_ server: LoopbackFTPServer) -> RemoteConnectionProfile {
        RemoteConnectionProfile(id: "r", host: "127.0.0.1", port: server.port, username: "fake",
                                tlsMode: RemoteTLSMode.none, allowsInsecureFTP: true)
    }

    private func ftp(_ server: LoopbackFTPServer) -> FTPClient { FTPClient(profile: profile(server), credentials: FixtureCredential()) }

    private func file(_ name: String, _ data: Data) throws -> URL {
        let url = root.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func readBacks(_ server: LoopbackFTPServer) -> [String] { server.commands.filter { $0.hasPrefix("RETR ") } }

    /// **Non-replacing copy, no digest.** The staged file is renamed as it is: no RETR.
    /// Before the decision every upload was retrieved again and compared.
    func testAnUploadToANewNameIsNotReadBackOnAServerWithoutDigests() async throws {
        let server = try LoopbackFTPServer(files: [:], reportsUnique: true)
        defer { server.stop() }
        let client = ftp(server), local = try file("input", upload)

        let outcome = try await client.upload(from: local, to: "/final", conflict: .fail)
        await client.disconnect()

        XCTAssertEqual(outcome, .completed)
        XCTAssertEqual(server.files, ["/final": upload], "\(server.commands)")
        XCTAssertEqual(readBacks(server), [], "the upload was read back")
    }

    /// **Replacing copy, no digest.** The staged file is read back and compared before the
    /// lookups of the final name, and then renamed onto the old file in one step.
    func testAReplacingUploadIsReadBackOnAServerWithoutDigests() async throws {
        let server = try LoopbackFTPServer(files: ["/final": old])
        defer { server.stop() }
        let client = ftp(server), local = try file("input", upload)

        let outcome = try await client.upload(from: local, to: "/final", conflict: .replace)
        await client.disconnect()

        let staged = try XCTUnwrap(server.stagedPath)
        XCTAssertEqual(outcome, .completed)
        XCTAssertEqual(server.files, ["/final": upload], "\(server.commands)")
        XCTAssertEqual(readBacks(server), ["RETR \(staged)"], "the replacement was not read back once")
        let readBack = try XCTUnwrap(server.commands.firstIndex(of: "RETR \(staged)"))
        let rename = try XCTUnwrap(server.commands.firstIndex(of: "RNFR \(staged)"))
        XCTAssertLessThan(readBack, rename)
    }

    /// **Copies, digest.** New name and replacement are compared by the server's digest of
    /// the staged name, asked for directly before the rename, and nothing is read back.
    func testADigestServerIsAskedForTheDigestAndNothingIsReadBack() async throws {
        for existing in [false, true] {
            let server = try LoopbackFTPServer(files: existing ? ["/final": old] : [:], features: ["HASH SHA-256*;"])
            defer { server.stop() }
            let client = ftp(server), local = try file("input-\(existing)", upload)

            let outcome = try await client.upload(from: local, to: "/final", conflict: existing ? .replace : .fail)
            await client.disconnect()

            let staged = try XCTUnwrap(server.stagedPath)
            XCTAssertEqual(outcome, .completed)
            XCTAssertEqual(server.files, ["/final": upload], "\(server.commands)")
            XCTAssertEqual(readBacks(server), [], "replacing: \(existing)")
            let rename = try XCTUnwrap(server.commands.firstIndex(of: "RNFR \(staged)"))
            XCTAssertEqual(server.commands[rename - 1], "HASH \(staged)", "replacing: \(existing): \(server.commands)")
        }
    }

    /// **Cleanup.** An upload that is cancelled while its data is sent leaves a beginning of
    /// the file under the staged name. A server that computes digests is asked for its length
    /// and its digest, which is compared with the digest of the local file over that length:
    /// nothing is read back. Before the fix an interrupted upload was read back on every
    /// server. A server without digests still has it read back.
    func testAnInterruptedUploadIsCleanedUpByDigestWhereTheServerComputesOne() async throws {
        let content = Data((0..<(4 * 1024 * 1024)).map { UInt8(truncatingIfNeeded: $0 / 4099) })
        for digests in [true, false] {
            let server = try LoopbackFTPServer(files: [:], features: digests ? ["HASH SHA-256*;"] : [])
            defer { server.stop() }
            let client = ftp(server), local = try file("input-\(digests)", content)

            let task = Task {
                try await client.upload(from: local, to: "/final", conflict: .fail) { progress in
                    if progress.bytesTransferred >= 1024 * 1024 { withUnsafeCurrentTask { $0?.cancel() } }
                }
            }
            let result = await task.result
            await client.disconnect()

            XCTAssertThrowsError(try result.get(), "digests: \(digests): the upload was not interrupted")
            let staged = try XCTUnwrap(server.stagedPath)
            XCTAssertEqual(server.files, [:], "digests: \(digests): the staged upload stayed: \(server.commands)")
            XCTAssertTrue(server.commands.contains("DELE \(staged)"), "\(server.commands)")
            if digests {
                XCTAssertEqual(readBacks(server), [], "an interrupted upload was read back on a server that computes digests")
                XCTAssertTrue(server.commands.contains("SIZE \(staged)"), "\(server.commands)")
                XCTAssertTrue(server.commands.contains("HASH \(staged)"), "\(server.commands)")
            } else {
                XCTAssertEqual(readBacks(server), ["RETR \(staged)"], "\(server.commands)")
            }
        }
    }

    /// **Move.** To a server without digests the move copies, keeps its source, and says so;
    /// nothing is read back. To a server with digests the source goes on the digest of the
    /// published file.
    func testAMoveToAnFTPServerRemovesItsSourceOnlyOnADigest() async throws {
        for digests in [false, true] {
            let server = try LoopbackFTPServer(files: [:], features: digests ? ["HASH SHA-256*;"] : [])
            defer { server.stop() }
            let client = ftp(server), profile = profile(server), source = try file("moved-\(digests).txt", upload)
            let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in client }))

            let report = await operations.perform(.move([.local(source)], to: .remote(profileID: "r", path: "/")))
            await client.disconnect()

            XCTAssertEqual(server.files, ["/\(source.lastPathComponent)": upload], "\(server.commands)")
            XCTAssertEqual(readBacks(server), [], "digests: \(digests)")
            if digests {
                XCTAssertEqual(report.items.map(\.outcome), [.completed], "\(report.items)")
                XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
                XCTAssertEqual(server.commands.last { $0.hasPrefix("HASH ") }, "HASH /\(source.lastPathComponent)")
            } else {
                XCTAssertEqual(report.items.map(\.outcome),
                               [.copied("“\(source.lastPathComponent)” was copied; its source was kept because the server cannot verify the upload.")])
                XCTAssertEqual(try Data(contentsOf: source), upload, "the source of a move that only copied was removed")
            }
        }
    }
}

private final class Names: @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String] = []
    var all: [String] { lock.lock(); defer { lock.unlock() }; return names }
    func append(_ name: String) { lock.lock(); names.append(name); lock.unlock() }
}

private struct FixtureCredential: RemoteCredentialStore {
    func password(for profileID: String) async throws -> String? { "fake" }
    func setPassword(_ password: String, for profileID: String) async throws {}
    func removePassword(for profileID: String) async throws {}
}

/// An FTP server on a loopback port, in memory, on plain sockets. `intercept` sees every
/// command before it is answered and may answer it itself, or return `hangUp` to close the
/// connection without an answer; `afterStore` runs when the data of a STOR has arrived, before
/// its 226. RNTO replaces an existing file, as common servers do. With `reportsUnique`, MLST
/// has a `unique` fact: the content in hexadecimal.
private final class LoopbackFTPServer: @unchecked Sendable {
    typealias Intercept = @Sendable (_ server: LoopbackFTPServer, _ command: String, _ argument: String) -> String?
    static let hangUp = "<hang up>"

    let port: UInt16
    private let listener: Int32
    private let lock = NSLock()
    private var stored: [String: Data]
    private var received: [String] = []
    private var staged: String?
    private var renaming: String?
    private var backup: String?
    private let reportsUnique: Bool
    private let features: [String]
    private let intercept: Intercept
    private let afterStore: @Sendable (LoopbackFTPServer, String) -> Void

    init(files: [String: Data], reportsUnique: Bool = false, features: [String] = [], intercept: @escaping Intercept = { _, _, _ in nil },
         afterStore: @escaping @Sendable (LoopbackFTPServer, String) -> Void = { _, _ in }) throws {
        stored = files
        self.reportsUnique = reportsUnique
        self.features = features
        self.intercept = intercept
        self.afterStore = afterStore
        (listener, port) = try Self.listen()
        let listener = listener
        Thread.detachNewThread { [weak self] in
            while true {
                let control = accept(listener, nil, nil)
                guard control >= 0, let self else { return }
                Thread.detachNewThread { self.serve(control) }
            }
        }
    }

    func stop() {
        shutdown(listener, SHUT_RDWR)
        close(listener)
    }

    var files: [String: Data] { lock.withLock { stored } }
    var commands: [String] { lock.withLock { received } }
    /// The name of the last STOR: the client's staged upload.
    var stagedPath: String? { lock.withLock { staged } }
    /// The source of the rename that is under way (the last RNFR).
    var renameSource: String? { lock.withLock { renaming } }
    /// The name a test noted as the one the old file was set aside under.
    var backupPath: String? { lock.withLock { backup } }

    func note(backup path: String) { lock.withLock { backup = path } }
    func store(_ data: Data, at path: String) { lock.withLock { stored[path] = data } }
    func remove(_ path: String) { lock.withLock { stored[path] = nil } }

    @discardableResult
    func rename(_ source: String, to destination: String) -> Bool {
        lock.withLock {
            guard let data = stored.removeValue(forKey: source) else { return false }
            stored[destination] = data
            return true
        }
    }

    private static func listen() throws -> (Int32, UInt16) {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, length) } }
        guard descriptor >= 0, bound == 0, Darwin.listen(descriptor, 8) == 0,
              withUnsafeMutablePointer(to: &address, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) } }) == 0 else {
            throw POSIXError(.EADDRNOTAVAIL)
        }
        return (descriptor, UInt16(bigEndian: address.sin_port))
    }

    private static func send(_ data: Data, to descriptor: Int32) {
        var one: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let written = write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
                guard written > 0 else { return }
                offset += written
            }
        }
    }

    private static func receive(from descriptor: Int32) -> Data? {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        let count = read(descriptor, &buffer, buffer.count)
        return count > 0 ? Data(buffer[0..<count]) : nil
    }

    private func serve(_ control: Int32) {
        defer { close(control) }
        var buffered = Data(), passive: Int32 = -1
        defer { if passive >= 0 { close(passive) } }
        func reply(_ line: String) { Self.send(Data((line + "\r\n").utf8), to: control) }
        func line() -> String? {
            while true {
                if let end = buffered.firstRange(of: Data([0x0a])) {
                    let text = String(decoding: buffered[buffered.startIndex..<end.lowerBound], as: UTF8.self)
                    buffered.removeSubrange(buffered.startIndex..<end.upperBound)
                    return text.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
                }
                guard let more = Self.receive(from: control) else { return nil }
                buffered.append(more)
            }
        }
        /// The data connection of the transfer that was just announced.
        func data(_ body: (Int32) -> Void) {
            let connection = accept(passive, nil, nil)
            if connection >= 0 {
                body(connection)
                close(connection)
            }
            close(passive)
            passive = -1
        }
        reply("220 Loopback fixture")
        while let text = line() {
            let parts = text.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
            let command = String(parts.first ?? "").uppercased(), argument = parts.count > 1 ? String(parts[1]) : ""
            lock.withLock {
                received.append(text)
                if command == "RNFR" { renaming = argument }
                if command == "STOR" { staged = argument }
            }
            if let answer = intercept(self, command, argument) {
                if answer == Self.hangUp { return }
                reply(answer)
                continue
            }
            switch command {
            case "USER": reply("331 password")
            case "PASS": reply("230 ok")
            case "FEAT": reply((["211-Features"] + features.map { " " + $0 } + ["211 End"]).joined(separator: "\r\n"))
            case "HASH" where features.contains { $0.hasPrefix("HASH") }:
                // draft-bryan-ftpext-hash: "213 SHA-256 0-<last byte> <digest> <name>".
                if let file = files[argument] {
                    reply("213 SHA-256 0-\(max(0, file.count - 1)) \(SHA256.hash(data: file).map { String(format: "%02x", $0) }.joined()) \(argument)")
                } else { reply("550 absent") }
            case "TYPE", "OPTS": reply("200 ok")
            case "MLST":
                if let file = files[argument] {
                    let unique = reportsUnique ? "unique=\(file.map { String(format: "%02x", $0) }.joined());" : ""
                    reply("250-Listing\r\n type=file;size=\(file.count);\(unique) \(argument)\r\n250 End")
                } else { reply("550 absent") }
            case "SIZE": reply(files[argument].map { "213 \($0.count)" } ?? "550 absent")
            case "EPSV":
                if passive >= 0 { close(passive) }
                guard let (descriptor, port) = try? Self.listen() else {
                    reply("425 no data connection")
                    continue
                }
                passive = descriptor
                reply("229 Entering Extended Passive Mode (|||\(port)|)")
            case "MLSD":
                let folder = argument == "/" ? "" : argument
                let records = files.filter { ($0.key as NSString).deletingLastPathComponent == (folder.isEmpty ? "/" : folder) }
                    .map { "type=file;size=\($0.value.count); \(($0.key as NSString).lastPathComponent)\r\n" }.joined()
                reply("150 list")
                data { Self.send(Data(records.utf8), to: $0) }
                reply("226 done")
            case "RETR":
                guard let file = files[argument] else {
                    reply("550 absent")
                    continue
                }
                reply("150 download")
                data { Self.send(file, to: $0) }
                reply("226 done")
            case "STOR":
                reply("150 upload")
                var payload = Data()
                data { connection in while let part = Self.receive(from: connection) { payload.append(part) } }
                store(payload, at: argument)
                afterStore(self, argument)
                reply("226 done")
            case "RNFR": reply(files[argument] == nil ? "550 absent" : "350 ready")
            case "RNTO": reply(renameSource.map { rename($0, to: argument) } == true ? "250 renamed" : "550 absent")
            case "DELE":
                if files[argument] == nil { reply("550 absent") } else {
                    remove(argument)
                    reply("250 deleted")
                }
            case "ABOR": reply("226 aborted")
            case "QUIT":
                reply("221 bye")
                return
            default: reply("502 unsupported")
            }
        }
    }
}

/// An SFTP transport in front of a server. `script` sees the type of every request and how
/// many of that type were sent, before the request goes out, and decides: forward it; answer
/// it with a failure without sending it; or send it, wait for the server's answer, and lose
/// that answer with the connection. It can take `posix-rename@openssh.com` out of the
/// server's VERSION packet.
private actor ScriptedSFTPTransport: SFTPByteTransport {
    enum Step { case forward, refuse, loseReply }

    private let base: any SFTPByteTransport
    private let hidingPosixRename: Bool
    private let script: @Sendable (_ type: UInt8, _ count: Int) -> Step
    private var counts: [UInt8: Int] = [:]
    private var refusal: SFTPPacket?
    private var losesNextReply = false
    nonisolated var stderrText: String { "" }

    init(base: any SFTPByteTransport, hidingPosixRename: Bool, script: @escaping @Sendable (_ type: UInt8, _ count: Int) -> Step) {
        self.base = base
        self.hidingPosixRename = hidingPosixRename
        self.script = script
    }

    func start() async throws { try await base.start() }
    func close() async { await base.close() }

    func writePacket(_ packet: Data) async throws {
        // length (4), type (1), request id (4).
        guard packet.count >= 9 else { return try await base.writePacket(packet) }
        let type = packet[packet.startIndex + 4]
        counts[type, default: 0] += 1
        switch script(type, counts[type] ?? 0) {
        case .forward:
            try await base.writePacket(packet)
        case .refuse:
            // SSH_FXP_STATUS is 101, SSH_FX_FAILURE is 4.
            let id = packet[(packet.startIndex + 5)..<(packet.startIndex + 9)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            refusal = SFTPPacket(type: 101, id: id, payload: Data([0, 0, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0]))
        case .loseReply:
            try await base.writePacket(packet)
            losesNextReply = true
        }
    }

    func readPacket() async throws -> SFTPPacket {
        if let answer = refusal {
            refusal = nil
            return answer
        }
        let packet = try await base.readPacket()
        if losesNextReply {
            // The server has carried the request out; its answer does not arrive.
            losesNextReply = false
            await base.close()
            throw RemoteFileSystemError.connectionLost("the answer was lost")
        }
        // SSH_FXP_VERSION is 2. The name keeps its length, so the packet stays well-formed.
        guard hidingPosixRename, packet.type == 2, let name = packet.payload.range(of: Data("posix-rename@openssh.com".utf8)) else { return packet }
        var payload = packet.payload
        payload.replaceSubrange(name, with: Data("posix-hidden@openssh.com".utf8))
        return SFTPPacket(type: packet.type, id: packet.id, payload: payload)
    }
}
