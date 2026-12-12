import Foundation
import Network
import XCTest
@testable import WscommanderCore

final class FTPClientTests: XCTestCase {
    func testProfileCodableDoesNotContainPassword() throws {
        let profile = RemoteConnectionProfile(
            id: "profile-1",
            host: "localhost",
            username: "tester",
            initialPath: "/home/tester",
            passive: true,
            tlsMode: .explicit
        )
        let encoded = try JSONEncoder().encode(profile)
        let text = String(decoding: encoded, as: UTF8.self)
        XCTAssertFalse(text.lowercased().contains("password"))
        let decoded = try JSONDecoder().decode(RemoteConnectionProfile.self, from: encoded)
        XCTAssertEqual(decoded, profile)
    }

    func testFTPProfilesDefaultToExplicitTLSAndPreserveLegacySecurityMode() throws {
        let newProfile = RemoteConnectionProfile(host: "example.test", username: "tester")
        XCTAssertEqual(newProfile.tlsMode, .explicit)
        XCTAssertFalse(newProfile.allowsInsecureFTP)
        XCTAssertEqual(RemoteConnectionProfile(host: "ssh.example.test", username: "tester", protocolKind: .sftp).tlsMode, .none)

        let oldProfileJSON = """
        {"id":"legacy","host":"legacy.test","port":21,"username":"tester","protocolKind":"ftp","initialPath":"/","passive":true,"tlsMode":"none"}
        """
        let oldProfile = try JSONDecoder().decode(RemoteConnectionProfile.self, from: Data(oldProfileJSON.utf8))
        XCTAssertEqual(oldProfile.tlsMode, .none)
        XCTAssertFalse(oldProfile.allowsInsecureFTP)

        let confirmed = RemoteConnectionProfile(
            host: "legacy.test",
            username: "tester",
            tlsMode: RemoteTLSMode.none,
            allowsInsecureFTP: true
        )
        let roundTrip = try JSONDecoder().decode(
            RemoteConnectionProfile.self,
            from: JSONEncoder().encode(confirmed)
        )
        XCTAssertEqual(roundTrip, confirmed)
    }

    func testMLSDAndListParserFixtures() throws {
        let mlsd = FTPListingParser.parseMLSD(
            "type=file;size=42;modify=20240102123456;perm=adfr; hello world.txt\r\n" +
            "type=dir;modify=20240102123456;perm=el; folder\r\n" +
            "type=cdir; .\r\n"
        )
        XCTAssertEqual(mlsd.count, 2)
        XCTAssertEqual(mlsd[0].name, "hello world.txt")
        XCTAssertEqual(mlsd[0].size, 42)
        XCTAssertEqual(mlsd[0].permissions, "adfr")
        XCTAssertTrue(mlsd[1].isDirectory)

        let unix = FTPListingParser.parseLIST(
            "-rw-r--r-- 1 ftp ftp 123 Jan  2 12:34 report final.txt\n" +
            "lrwxrwxrwx 1 ftp ftp 4 Jan  2 2024 link -> file\n"
        )
        XCTAssertEqual(unix[0].name, "report final.txt")
        XCTAssertEqual(unix[0].size, 123)
        XCTAssertEqual(unix[0].permissions, "-rw-r--r--")
        let recentComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: try XCTUnwrap(unix[0].modified))
        XCTAssertEqual(recentComponents.year, Calendar.current.component(.year, from: Date()))
        XCTAssertEqual(recentComponents.month, 1)
        XCTAssertEqual(recentComponents.day, 2)
        XCTAssertEqual(recentComponents.hour, 12)
        XCTAssertEqual(recentComponents.minute, 34)
        XCTAssertTrue(unix[1].isSymlink)
        let olderComponents = Calendar.current.dateComponents([.year, .month, .day], from: try XCTUnwrap(unix[1].modified))
        XCTAssertEqual(olderComponents.year, 2024)
        XCTAssertEqual(olderComponents.month, 1)
        XCTAssertEqual(olderComponents.day, 2)
        let dos = FTPListingParser.parseLIST(
            "01-02-24  03:04PM       <DIR>          Folder Name\r\n" +
            "12-31-23  11:59AM                 55 file name.txt\r\n"
        )
        XCTAssertEqual(dos.count, 2)
        XCTAssertTrue(dos[0].isDirectory)
        XCTAssertEqual(dos[0].name, "Folder Name")
        XCTAssertEqual(dos[1].size, 55)
        XCTAssertEqual(dos[1].name, "file name.txt")
    }

    func testRemoteEditNeverUsesSTORWithUnverifiedPermissions() async throws {
        let server = try ScriptedFTPServer(files: ["/private": Data("original".utf8)])
        let port = try await server.start()
        defer { server.stop() }
        let client = try makeClient(port: port)
        defer { Task { await client.disconnect() } }
        let local = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("edited".utf8).write(to: local)
        defer { try? FileManager.default.removeItem(at: local) }
        do {
            _ = try await RemoteEditUpload.$replacing.withValue(local) {
                try await client.upload(from: local, to: "/private", conflict: .replace)
            }
            XCTFail("FTP exposed an edit under server defaults")
        } catch RemoteFileSystemError.permissionDenied { }
        XCTAssertTrue(server.commands.isEmpty)
    }

    func testLoginFeatureNegotiationAndMLSD() async throws {
        let server = try ScriptedFTPServer(files: ["/hello.txt": Data("hello".utf8)])
        let port = try await server.start()
        defer { server.stop() }
        let client = try makeClient(port: port)
        defer { Task { await client.disconnect() } }

        let entries = try await client.list(path: "/")
        XCTAssertEqual(entries.map(\.name), ["hello.txt"])
        XCTAssertTrue(server.commands.contains("OPTS UTF8 ON"))
        XCTAssertTrue(server.commands.contains("FEAT"))
    }

    func testPaneDownloadProgressUsesBinarySizeWhenOffered() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let payload = Data(repeating: 0x31, count: 512 * 1024)
        for hasSize in [true, false] {
            let name = hasSize ? "known" : "unknown"
            let server = try ScriptedFTPServer(supportsSIZE: hasSize, files: ["/\(name)": payload])
            let port = try await server.start()
            defer { server.stop() }
            let client = try makeClient(port: port)
            let profile = RemoteConnectionProfile(id: "progress", host: "127.0.0.1", port: port, username: "user")
            let provider = RemotePaneLocationProvider(profiles: [profile]) { _ in client }
            let samples = ByteProgressSamples()
            let report = await PaneFileOperations(remote: provider).perform(
                .copy([.remote(profileID: profile.id, path: "/\(name)")], to: .local(root)),
                progress: { samples.record($0) })
            await provider.disconnect(profileID: profile.id)

            let size = Int64(payload.count)
            XCTAssertEqual(report.items.map(\.outcome), [.completed])
            XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(name)), payload)
            let inFlight = try XCTUnwrap(samples.values.first { 0 < $0.completedBytes && $0.completedBytes < size })
            XCTAssertEqual(inFlight.totalBytes, hasSize ? size : nil)
            XCTAssertEqual(samples.values.last?.completedBytes, size)
            XCTAssertEqual(samples.values.last?.totalBytes, size)
            let typeIndex = try XCTUnwrap(server.commands.firstIndex(of: "TYPE I"))
            let sizeIndex = try XCTUnwrap(server.commands.firstIndex(of: "SIZE /\(name)"))
            XCTAssertLessThan(typeIndex, sizeIndex)
        }
    }

    func testAuthenticationFailureIsMapped() async throws {
        let server = try ScriptedFTPServer(password: "correct")
        let port = try await server.start()
        defer { server.stop() }
        let credentials = MemoryCredentialStore(passwords: ["profile": "incorrect"])
        let client = FTPClient(
            profile: RemoteConnectionProfile(id: "profile", host: "127.0.0.1", port: port, username: "user", tlsMode: RemoteTLSMode.none, allowsInsecureFTP: true),
            credentials: credentials
        )
        do {
            _ = try await client.list(path: "/")
            XCTFail("Expected an authentication failure.")
        } catch RemoteFileSystemError.authenticationFailed {
            XCTAssertTrue(server.commands.contains("PASS incorrect"))
        }
    }

    func testEPSVAndPASVFallback() async throws {
        let epsvServer = try ScriptedFTPServer(files: ["/one": Data("1".utf8)])
        let epsvPort = try await epsvServer.start()
        defer { epsvServer.stop() }
        let epsvClient = try makeClient(port: epsvPort)
        _ = try await epsvClient.list(path: "/")
        XCTAssertTrue(epsvServer.commands.contains("EPSV"))
        XCTAssertFalse(epsvServer.commands.contains("PASV"))
        await epsvClient.disconnect()

        let pasvServer = try ScriptedFTPServer(supportsEPSV: false, files: ["/one": Data("1".utf8)])
        let pasvPort = try await pasvServer.start()
        defer { pasvServer.stop() }
        let pasvClient = try makeClient(port: pasvPort)
        _ = try await pasvClient.list(path: "/")
        XCTAssertTrue(pasvServer.commands.contains("EPSV"))
        XCTAssertTrue(pasvServer.commands.contains("PASV"))
        await pasvClient.disconnect()
    }

    func testLISTFallbackDownloadUploadAndNoOverwrite() async throws {
        let original = Data(String(repeating: "ftp transfer bytes", count: 2_000).utf8)
        let server = try ScriptedFTPServer(supportsMLSD: false, files: ["/remote.bin": original])
        let port = try await server.start()
        defer { server.stop() }
        let client = try makeClient(port: port)
        defer { Task { await client.disconnect() } }

        let entries = try await client.list(path: "/")
        XCTAssertEqual(entries.first?.name, "remote.bin")
        XCTAssertTrue(server.commands.contains("LIST /"))

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let downloaded = root.appendingPathComponent("downloaded.bin")
        _ = try await client.download(from: "/remote.bin", to: downloaded)
        let downloadedBytes = try Data(contentsOf: downloaded)
        XCTAssertEqual(downloadedBytes, original)

        let uploadSource = root.appendingPathComponent("upload.bin")
        let uploadBytes = Data("upload round trip".utf8)
        try uploadBytes.write(to: uploadSource)
        // Without MLST and MLSD this server cannot show a name to be unused, so even a new name
        // needs the decision to replace whatever may be there.
        do {
            _ = try await client.upload(from: uploadSource, to: "/uploaded.bin")
            XCTFail("LIST alone must not let an upload publish without a decision")
        } catch RemoteFileSystemError.conflict {
            XCTAssertNil(server.file(at: "/uploaded.bin"))
        }
        _ = try await client.upload(from: uploadSource, to: "/uploaded.bin", conflict: .replace)
        XCTAssertEqual(server.file(at: "/uploaded.bin"), uploadBytes)
        let replacementBytes = Data("complete replacement".utf8)
        try replacementBytes.write(to: uploadSource)
        let uploadReplacement = try await client.upload(
            from: uploadSource,
            to: "/uploaded.bin",
            conflict: .replace
        )
        XCTAssertEqual(uploadReplacement, .completed)
        XCTAssertEqual(server.file(at: "/uploaded.bin"), replacementBytes)
        do {
            _ = try await client.upload(from: uploadSource, to: "/uploaded.bin")
            XCTFail("Expected the default remote no-overwrite policy to fail.")
        } catch RemoteFileSystemError.conflict {
            XCTAssertEqual(server.file(at: "/uploaded.bin"), replacementBytes)
        }

        let existing = root.appendingPathComponent("existing.bin")
        try Data("keep".utf8).write(to: existing)
        do {
            _ = try await client.download(from: "/remote.bin", to: existing)
            XCTFail("Expected the default no-overwrite policy to fail.")
        } catch RemoteFileSystemError.conflict {
            let existingBytes = try Data(contentsOf: existing)
            XCTAssertEqual(existingBytes, Data("keep".utf8))
        }
        let downloadReplacement = try await client.download(
            from: "/remote.bin",
            to: existing,
            conflict: .replace
        )
        XCTAssertEqual(downloadReplacement, .completed)
        XCTAssertEqual(try Data(contentsOf: existing), original)
    }
    /// The reviewed case: the user approved replacing a local file, and while RETR runs that
    /// file is moved aside and another one is created under its name.
    func testADownloadDoesNotReplaceALocalFileThatWasReplacedDuringTheTransfer() async throws {
        let root = URL(fileURLWithPath: "/tmp/wsc-ftp-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { if root.path.hasPrefix("/tmp/wsc-ftp-") { try? FileManager.default.removeItem(at: root) } }
        let local = root.appendingPathComponent("source"), aside = root.appendingPathComponent("approved-aside")
        let swap: @Sendable () -> Void = {
            guard rename(local.path, aside.path) == 0 else { return }
            try? Data("NEW IRREPLACEABLE LOCAL DATA".utf8).write(to: local)
        }
        let server = try ScriptedFTPServer(beforeFileData: swap, files: ["/source": Data("REMOTE OLD".utf8)])
        let port = try await server.start()
        defer { server.stop() }

        // Through the pane layer, which records what the user approved.
        try Data("APPROVED LOCAL OLD".utf8).write(to: local)
        let profile = RemoteConnectionProfile(id: "profile", host: "127.0.0.1", port: port, username: "user",
                                              tlsMode: RemoteTLSMode.none, allowsInsecureFTP: true)
        let provider = RemotePaneLocationProvider(profiles: [profile],
                                                  credentials: MemoryCredentialStore(passwords: ["profile": "secret"]))
        // The file that took the name is asked about; the answer for it here is Skip.
        let samples = ByteProgressSamples()
        let report = await PaneFileOperations(remote: provider)
            .perform(.copy([remote("/source")], to: .local(root)), resolveConflict: { $0.isAskedAgain ? .skip : .replace },
                     progress: { samples.record($0) })
        await provider.disconnect(profileID: "profile")
        XCTAssertEqual(try String(contentsOf: local, encoding: .utf8), "NEW IRREPLACEABLE LOCAL DATA",
                       "a file the user never saw was overwritten")
        XCTAssertEqual(try String(contentsOf: aside, encoding: .utf8), "APPROVED LOCAL OLD")
        XCTAssertEqual(report.items.map(\.outcome), [.skipped], "\(report.items)")
        XCTAssertEqual(samples.values.last?.totalBytes, 10)
        XCTAssertEqual(samples.values.last?.completedBytes, 0)
        XCTAssertEqual(samples.values.last?.bytesCopied, 10)

        // And the client by itself, told to replace what is there when the download begins.
        try FileManager.default.removeItem(at: aside)
        try Data("APPROVED LOCAL OLD".utf8).write(to: local)
        let client = try makeClient(port: port)
        do {
            _ = try await client.download(from: "/source", to: local, conflict: .replace)
            XCTFail("the download replaced a file it was not told about")
        } catch {}
        await client.disconnect()
        XCTAssertEqual(try String(contentsOf: local, encoding: .utf8), "NEW IRREPLACEABLE LOCAL DATA")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted(), ["approved-aside", "source"])
    }

    /// A move from an FTP server renames the source aside before it downloads it, where the
    /// server can show the staged name to be unused (`MLST` and `MLSD`); elsewhere it copies.
    func testAMoveFromFTPSetsTheSourceAsideOnlyWhereTheServerCanVouchForTheStagedName() async throws {
        for provesNames in [true, false] {
            let root = URL(fileURLWithPath: "/tmp/wsc-ftp-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            defer { if root.path.hasPrefix("/tmp/wsc-ftp-") { try? FileManager.default.removeItem(at: root) } }
            let server = try ScriptedFTPServer(supportsMLSD: provesNames, supportsMLST: provesNames,
                                               files: ["/source": Data("REMOTE".utf8), "/other": Data("other".utf8)])
            let port = try await server.start()
            defer { server.stop() }
            let profile = RemoteConnectionProfile(id: "profile", host: "127.0.0.1", port: port, username: "user",
                                                  tlsMode: RemoteTLSMode.none, allowsInsecureFTP: true)
            let provider = RemotePaneLocationProvider(profiles: [profile],
                                                      credentials: MemoryCredentialStore(passwords: ["profile": "secret"]))

            let report = await PaneFileOperations(remote: provider).perform(.move([remote("/source")], to: .local(root)))
            await provider.disconnect(profileID: "profile")

            XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("source"), encoding: .utf8), "REMOTE", "\(provesNames)")
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["source"], "\(provesNames)")
            let renames = server.commands.filter { $0.hasPrefix("RNTO ") }
            if provesNames {
                XCTAssertEqual(report.items.map(\.outcome), [.completed], "\(report.items)")
                XCTAssertEqual(server.filePaths, ["/other"], "the source or its staged name stayed on the server")
                XCTAssertEqual(renames.count, 1)
                XCTAssertTrue(renames.first?.hasPrefix("RNTO /.ws-") == true, "\(renames)")
                let staged = renames.first.map { String($0.dropFirst(5)) } ?? ""
                XCTAssertTrue(server.commands.contains("RETR \(staged)") && server.commands.contains("DELE \(staged)"), "\(server.commands)")
            } else {
                XCTAssertEqual(server.filePaths, ["/other", "/source"], "the source was deleted without evidence")
                XCTAssertEqual(renames, [])
                XCTAssertFalse(server.commands.contains { $0.hasPrefix("DELE ") })
                guard case .failed(let reason)? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
                XCTAssertTrue(reason.contains("kept"), reason)
            }
        }
    }

    /// Before a move deletes the file it set aside, it compares that file with what it
    /// downloaded: through the server's digest command where FEAT names one, and by reading the
    /// file a second time elsewhere. A digest that does not match keeps the source.
    func testAMoveFromFTPComparesTheStagedFileWithItsDigestOrReadsItBack() async throws {
        let cases: [(features: [String], command: String?, wrong: Bool)] = [
            ([" HASH SHA-256*;SHA-1;MD5"], "HASH", false), ([" HASH MD5*"], "HASH", false),
            ([" XSHA256", " XCRC filename;start;end"], "XSHA256", false), ([" XMD5"], "XMD5", false),
            ([], nil, false), ([" HASH SHA-256*"], "HASH", true), ([" XMD5"], "XMD5", true),
            // A CRC is never asked for: a server that offers nothing else has its file read back.
            ([" XCRC"], nil, false), ([" HASH CRC32*"], nil, false), ([" HASH CRC32*", " XCRC"], nil, true)
        ]
        for test in cases {
            let root = URL(fileURLWithPath: "/tmp/wsc-ftp-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            defer { if root.path.hasPrefix("/tmp/wsc-ftp-") { try? FileManager.default.removeItem(at: root) } }
            let server = try ScriptedFTPServer(supportsMLST: true, digestFeatures: test.features, digestsAreWrong: test.wrong,
                                               files: ["/source": Data("REMOTE".utf8)])
            let port = try await server.start()
            defer { server.stop() }
            let profile = RemoteConnectionProfile(id: "profile", host: "127.0.0.1", port: port, username: "user",
                                                  tlsMode: RemoteTLSMode.none, allowsInsecureFTP: true)
            let provider = RemotePaneLocationProvider(profiles: [profile],
                                                      credentials: MemoryCredentialStore(passwords: ["profile": "secret"]))

            let report = await PaneFileOperations(remote: provider).perform(.move([remote("/source")], to: .local(root)))
            await provider.disconnect(profileID: "profile")

            let label = "\(test.features) wrong: \(test.wrong)"
            let commands = server.commands
            XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("source"), encoding: .utf8), "REMOTE", label)
            XCTAssertEqual(commands.filter { $0.hasPrefix("RETR ") }.count, test.command == nil ? 2 : 1, "\(label): \(commands)")
            if let command = test.command {
                XCTAssertEqual(commands.filter { $0.hasPrefix(command + " /.ws-") }.count, 1, "\(label): \(commands)")
            } else {
                XCTAssertFalse(commands.contains { $0.hasPrefix("XCRC") || $0.hasPrefix("HASH") || $0.hasPrefix("OPTS HASH") }, "\(label): \(commands)")
            }
            if test.wrong && test.command != nil {
                XCTAssertEqual(server.filePaths, ["/source"], "\(label): the source was deleted although its digest did not match")
                XCTAssertFalse(commands.contains { $0.hasPrefix("DELE ") }, label)
                guard case .failed(let reason)? = report.items.first?.outcome else { return XCTFail("\(label): \(report.items)") }
                XCTAssertTrue(reason.contains("was copied, but its source was kept"), reason)
            } else {
                XCTAssertEqual(report.items.map(\.outcome), [.completed], "\(label): \(report.items)")
                XCTAssertEqual(server.filePaths, [], label)
                let delete = commands.lastIndex { $0.hasPrefix("DELE ") }, compared = commands.lastIndex { $0.hasPrefix((test.command ?? "RETR") + " ") }
                XCTAssertTrue(delete != nil && compared != nil && compared! < delete!, "\(label): the comparison did not come before the delete: \(commands)")
            }
        }
    }

    /// An automation API upload whose `overwrite` policy answered before the transfer asks again
    /// before the server's file is moved aside, when unattended overwriting was turned off while
    /// the data was sent. Skip keeps the file and removes the staged upload.
    func testAnFTPUploadAsksBeforeItReplacesOnceUnattendedOverwritingIsOff() async throws {
        let server = try ScriptedFTPServer(supportsMLST: true, files: ["/report.bin": Data("OLD REMOTE".utf8)])
        let port = try await server.start()
        defer { server.stop() }
        let profile = RemoteConnectionProfile(id: "profile", host: "127.0.0.1", port: port, username: "user",
                                              tlsMode: RemoteTLSMode.none, allowsInsecureFTP: true)
        let provider = RemotePaneLocationProvider(profiles: [profile],
                                                  credentials: MemoryCredentialStore(passwords: ["profile": "secret"]))
        let folder = URL(fileURLWithPath: "/tmp/wsc-ftp-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { if folder.path.hasPrefix("/tmp/wsc-ftp-") { try? FileManager.default.removeItem(at: folder) } }
        let source = folder.appendingPathComponent("report.bin")
        try Data(repeating: 0x4e, count: 300_000).write(to: source)
        let permissions = AutomationPermissionsBox(AutomationPermissions(mutations: true, unattendedDestructive: true))
        let authority = OperationAuthority(permissions: { permissions.get() })
        let asked = AskedConflicts()

        let report = await OperationAuthority.$current.withValue(authority) {
            await PaneFileOperations(remote: provider).perform(
                PaneOperation.copy([.local(source)], to: .remote(profileID: "profile", path: "/")).withConflictPolicy(.overwrite),
                resolveConflict: { await asked.add($0); return .skip },
                progress: { if $0.bytesCopied > 0 { permissions.set(AutomationPermissions(mutations: true)) } })
        }
        await provider.disconnect(profileID: "profile")

        let questions = await asked.conflicts
        XCTAssertEqual(questions.map(\.destination), [remote("/report.bin")], "the file on the server was replaced without a question")
        XCTAssertEqual(server.file(at: "/report.bin"), Data("OLD REMOTE".utf8))
        XCTAssertEqual(server.filePaths, ["/report.bin"], "the staged upload stayed: \(server.commands.suffix(6))")
        XCTAssertEqual(report.items.map(\.outcome), [.skipped], "\(report.items)")
    }

    /// The comparing read: the file is retrieved and compared as it arrives, a difference ends
    /// the transfer, and the client goes on working afterwards.
    func testComparingARemoteFileWithALocalOneReadsItWithoutStoringIt() async throws {
        let root = URL(fileURLWithPath: "/tmp/wsc-ftp-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { if root.path.hasPrefix("/tmp/wsc-ftp-") { try? FileManager.default.removeItem(at: root) } }
        let bytes = Data((0..<400_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        var lastByteDiffers = bytes
        lastByteDiffers[lastByteDiffers.count - 1] ^= 1
        var firstByteDiffers = bytes
        firstByteDiffers[0] ^= 1
        let local = root.appendingPathComponent("local.bin")
        try bytes.write(to: local)
        let server = try ScriptedFTPServer(files: ["/same": bytes, "/last": lastByteDiffers, "/first": firstByteDiffers,
                                                   "/longer": bytes + Data([1]), "/shorter": bytes.dropLast(), "/empty": Data()])
        let port = try await server.start()
        defer { server.stop() }
        let client = try makeClient(port: port)

        for (path, expected) in [("/same", true), ("/last", false), ("/first", false), ("/longer", false), ("/shorter", false),
                                 ("/empty", false), ("/same", true)] {
            let equal = try await client.content(of: path, equals: local)
            XCTAssertEqual(equal, expected, path)
        }
        let listed = try await client.list(path: "/").count
        XCTAssertEqual(listed, 6, "the client does not work any more after a comparison that ended early")
        await client.disconnect()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["local.bin"], "the comparison stored something")
    }

    /// A move that is cancelled while the data arrives gives the source its name back, over a
    /// control connection whose transfer was just aborted.
    func testACancelledMoveFromFTPGivesTheSourceItsNameBack() async throws {
        let root = URL(fileURLWithPath: "/tmp/wsc-ftp-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { if root.path.hasPrefix("/tmp/wsc-ftp-") { try? FileManager.default.removeItem(at: root) } }
        let bytes = Data(repeating: 0x46, count: 8 * 1024 * 1024)
        let server = try ScriptedFTPServer(slowTransfers: true, supportsMLST: true, files: ["/source": bytes])
        let port = try await server.start()
        defer { server.stop() }
        let profile = RemoteConnectionProfile(id: "profile", host: "127.0.0.1", port: port, username: "user",
                                              tlsMode: RemoteTLSMode.none, allowsInsecureFTP: true)
        let provider = RemotePaneLocationProvider(profiles: [profile],
                                                  credentials: MemoryCredentialStore(passwords: ["profile": "secret"]))
        let operations = PaneFileOperations(remote: provider)
        let source = remote("/source")
        let started = AsyncSignal()
        let release = DispatchSemaphore(value: 0)

        let move = Task {
            await operations.perform(.move([source], to: .local(root)), progress: { progress in
                guard progress.bytesCopied > 0 else { return }
                Task { await started.signal() }
                release.wait()
            })
        }
        await started.wait()
        move.cancel()
        for _ in 0..<1024 { release.signal() }
        let report = await move.value
        await provider.disconnect(profileID: "profile")

        XCTAssertTrue(report.wasCancelled, "\(report)")
        XCTAssertEqual(server.filePaths, ["/source"], "the source did not get its name back")
        XCTAssertEqual(server.file(at: "/source"), bytes)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
    }

    func testCancelledUploadReplacementPreservesRemoteFileAndRemovesStage() async throws {
        let original = Data("previous remote content".utf8)
        let server = try ScriptedFTPServer(slowTransfers: true, files: ["/replace.bin": original])
        let port = try await server.start()
        defer { server.stop() }
        let client = try makeClient(port: port)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("replacement.bin")
        try Data(repeating: 0x44, count: 8 * 1024 * 1024).write(to: source)
        let started = AsyncSignal()
        let release = DispatchSemaphore(value: 0)
        let transfer = Task {
            try await client.upload(from: source, to: "/replace.bin", conflict: .replace) { _ in
                Task { await started.signal() }
                release.wait()
            }
        }

        await started.wait()
        transfer.cancel()
        release.signal()
        do {
            _ = try await transfer.value
            XCTFail("Expected the FTP upload to be cancelled.")
        } catch is CancellationError {
            XCTAssertEqual(server.file(at: "/replace.bin"), original)
            XCTAssertEqual(server.filePaths, ["/replace.bin"], "\(server.commands)")
            XCTAssertTrue(
                server.commands.contains { $0.hasPrefix("DELE /.ws-") },
                "Cleanup commands: \(server.commands.suffix(6))"
            )
        }
        await client.disconnect()
    }


    func testMakeDirectoryRenameAndDelete() async throws {
        let server = try ScriptedFTPServer(supportsMLST: true, files: ["/old.txt": Data("old".utf8)])
        let port = try await server.start()
        defer { server.stop() }
        let client = try makeClient(port: port)
        defer { Task { await client.disconnect() } }

        try await client.makeDirectory(path: "/folder")
        try await client.rename(from: "/old.txt", to: "/folder/new.txt")
        XCTAssertEqual(server.file(at: "/folder/new.txt"), Data("old".utf8))
        try await client.delete(path: "/folder/new.txt", isDirectory: false)
        try await client.delete(path: "/folder", isDirectory: true)
        XCTAssertNil(server.file(at: "/folder/new.txt"))
    }

    func testCancellationAbortsTransferAndDisconnectMapsToConnectionLost() async throws {
        let huge = Data(repeating: 0x42, count: 8 * 1024 * 1024)
        let cancelServer = try ScriptedFTPServer(slowTransfers: true, files: ["/huge.bin": huge])
        let cancelPort = try await cancelServer.start()
        defer { cancelServer.stop() }
        let client = try makeClient(port: cancelPort)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let started = AsyncSignal()
        let release = DispatchSemaphore(value: 0)
        let destination = root.appendingPathComponent("cancelled.bin")
        let original = Data("previous FTP destination".utf8)
        try original.write(to: destination)
        let transfer = Task {
            try await client.download(from: "/huge.bin", to: destination, conflict: .replace) { _ in
                Task {
                    await started.signal()
                }
                release.wait()
            }
        }
        await started.wait()
        transfer.cancel()
        release.signal()
        do {
            _ = try await transfer.value
            XCTFail("Expected cancellation.")
        } catch is CancellationError {
            XCTAssertEqual(try Data(contentsOf: destination), original)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [destination.lastPathComponent])
        }
        await client.disconnect()

        let disconnectServer = try ScriptedFTPServer(disconnectOnCommand: "MLSD")
        let disconnectPort = try await disconnectServer.start()
        defer { disconnectServer.stop() }
        let disconnectClient = try makeClient(port: disconnectPort)
        do {
            _ = try await disconnectClient.list(path: "/")
            XCTFail("Expected the server disconnect to be reported.")
        } catch RemoteFileSystemError.connectionLost {
            XCTAssertTrue(disconnectServer.commands.contains("MLSD /"))
        }
    }

    func testRenameRefusesAnExistingDestinationWithoutSendingRNTO() async throws {
        let server = try ScriptedFTPServer(files: ["/old.txt": Data("old".utf8), "/kept.txt": Data("kept".utf8)])
        let port = try await server.start()
        defer { server.stop() }
        let client = try makeClient(port: port)
        defer { Task { await client.disconnect() } }

        do {
            try await client.rename(from: "/old.txt", to: "/kept.txt")
            XCTFail("a rename onto an existing remote file must be refused")
        } catch {
            XCTAssertEqual(error as? RemoteFileSystemError, .conflict("/kept.txt"))
        }
        XCTAssertEqual(server.file(at: "/kept.txt"), Data("kept".utf8), "the existing file keeps its bytes")
        XCTAssertEqual(server.file(at: "/old.txt"), Data("old".utf8))
        XCTAssertFalse(server.commands.contains { $0.hasPrefix("RNFR") || $0.hasPrefix("RNTO") })
    }

    func testPaneRenameOntoAnExistingFTPFileGoesThroughConflictResolution() async throws {
        let server = try ScriptedFTPServer(files: ["/old.txt": Data("old".utf8), "/kept.txt": Data("kept".utf8)])
        let port = try await server.start()
        defer { server.stop() }
        let profile = RemoteConnectionProfile(id: "profile", host: "127.0.0.1", port: port, username: "user",
                                              tlsMode: RemoteTLSMode.none, allowsInsecureFTP: true)
        let provider = RemotePaneLocationProvider(profiles: [profile],
                                                  credentials: MemoryCredentialStore(passwords: ["profile": "secret"]))
        defer { Task { await provider.disconnect(profileID: "profile") } }
        let operations = PaneFileOperations(remote: provider)
        let rename = PaneOperation.rename(.remote(profileID: "profile", path: "/old.txt"), to: "kept.txt")
        let asked = AskedConflicts()

        let skipped = await operations.perform(rename, resolveConflict: { conflict in
            await asked.add(conflict)
            return .skip
        })
        XCTAssertEqual(skipped.items.map(\.outcome), [.skipped])
        let conflicts = await asked.conflicts
        XCTAssertEqual(conflicts.map(\.destination), [.remote(profileID: "profile", path: "/kept.txt")])
        XCTAssertEqual(server.file(at: "/kept.txt"), Data("kept".utf8))
        XCTAssertEqual(server.file(at: "/old.txt"), Data("old".utf8))

        // The queue's default answer, and a client's "skip" policy, never reach RNTO either.
        let cancelled = await operations.perform(rename)
        XCTAssertTrue(cancelled.wasCancelled)
        let preset = await operations.perform(rename.withConflictPolicy(.skip), resolveConflict: { _ in .replace })
        XCTAssertEqual(preset.items.map(\.outcome), [.skipped])
        XCTAssertEqual(server.file(at: "/kept.txt"), Data("kept".utf8))
        XCTAssertFalse(server.commands.contains { $0.hasPrefix("RNTO") })

        // FTP cannot replace a file in one step, so even an Overwrite answer is refused.
        XCTAssertEqual(conflicts.map(\.canOverwrite), [false])
        let replaced = await operations.perform(rename, resolveConflict: { _ in .replace })
        guard case .failed? = replaced.items.first?.outcome else { return XCTFail("\(replaced.items)") }
        XCTAssertEqual(server.file(at: "/kept.txt"), Data("kept".utf8))
        XCTAssertEqual(server.file(at: "/old.txt"), Data("old".utf8))
        XCTAssertFalse(server.commands.contains { $0.hasPrefix("RNTO") || $0.hasPrefix("DELE") })
    }

    // MARK: Rename never replaces on FTP

    /// A plain rename sends nothing and reports that the server cannot vouch for the name; only
    /// the rename the user confirmed (`renameAcceptingUnconfirmedName`) goes ahead.
    private func assertRenameIsRefused(_ server: ScriptedFTPServer, port: UInt16, from source: String, to destination: String,
                                       file: StaticString = #filePath, line: UInt = #line) async throws {
        let client = try makeClient(port: port)
        defer { Task { await client.disconnect() } }
        let before = server.file(at: destination)
        do {
            try await client.rename(from: source, to: destination)
            XCTFail("the rename was sent although the server could not show \(destination) to be unused", file: file, line: line)
        } catch RemoteFileSystemError.absenceUnconfirmed(let path) {
            XCTAssertEqual(path, destination, file: file, line: line)
            let reason = RemoteFileSystemError.absenceUnconfirmed(path).localizedDescription
            XCTAssertTrue(reason.contains("“\((destination as NSString).lastPathComponent)”"), reason, file: file, line: line)
        }
        XCTAssertEqual(server.file(at: destination), before, "the existing file keeps its bytes", file: file, line: line)
        XCTAssertNotNil(server.file(at: source), file: file, line: line)
        XCTAssertFalse(server.commands.contains { $0.hasPrefix("RNFR") || $0.hasPrefix("RNTO") }, "\(server.commands)",
                       file: file, line: line)
    }

    /// The reviewed case: SIZE answers 550, MLSD is rejected, and LIST leaves the existing dot file out.
    func testRenameOntoADotFileHiddenFromLISTIsRefusedAlthoughSIZEAnswers550() async throws {
        let server = try ScriptedFTPServer(supportsMLSD: false, sizeAlwaysMissing: true, hiddenFromListings: ["/.kept"],
                                           files: ["/old.txt": Data("old".utf8), "/.kept": Data("kept".utf8)])
        let port = try await server.start()
        defer { server.stop() }
        try await assertRenameIsRefused(server, port: port, from: "/old.txt", to: "/.kept")
        XCTAssertTrue(server.commands.contains("SIZE /.kept"))
        XCTAssertTrue(server.commands.contains("MLSD /"))
        XCTAssertFalse(server.commands.contains("LIST /"), "LIST cannot show a name to be unused, so it is not asked")

        // The pane operation does not go ahead by itself, whatever its conflict policy: without
        // the user's answer to the warning it is cancelled, and nothing is overwritten.
        let profile = RemoteConnectionProfile(id: "profile", host: "127.0.0.1", port: port, username: "user",
                                              tlsMode: RemoteTLSMode.none, allowsInsecureFTP: true)
        let provider = RemotePaneLocationProvider(profiles: [profile],
                                                  credentials: MemoryCredentialStore(passwords: ["profile": "secret"]))
        defer { Task { await provider.disconnect(profileID: "profile") } }
        let asked = AskedConflicts()
        let report = await PaneFileOperations(remote: provider).perform(
            PaneOperation.rename(.remote(profileID: "profile", path: "/old.txt"), to: ".kept").withConflictPolicy(.overwrite),
            resolveConflict: { conflict in await asked.add(conflict); return .replace }
        )
        XCTAssertTrue(report.wasCancelled, "\(report.items)")
        let conflicts = await asked.conflicts
        XCTAssertEqual(conflicts, [], "the warning is not a conflict a policy or the conflict sheet answers")
        XCTAssertEqual(server.file(at: "/.kept"), Data("kept".utf8))
        XCTAssertFalse(server.commands.contains { $0.hasPrefix("RNTO") || $0.hasPrefix("DELE") })
    }

    // MARK: The warning before a rename the server cannot vouch for

    /// A server without MLST and MLSD (vsftpd, for example): SIZE shows existing files, and
    /// nothing shows a name to be unused.
    private func listOnlyServer(files: [String: Data]) async throws -> (server: ScriptedFTPServer, operations: PaneFileOperations) {
        let server = try ScriptedFTPServer(supportsMLSD: false, files: files)
        let port = try await server.start()
        addTeardownBlock { server.stop() }
        let profile = RemoteConnectionProfile(id: "profile", host: "127.0.0.1", port: port, username: "user",
                                              tlsMode: RemoteTLSMode.none, allowsInsecureFTP: true)
        let provider = RemotePaneLocationProvider(profiles: [profile],
                                                  credentials: MemoryCredentialStore(passwords: ["profile": "secret"]))
        addTeardownBlock { await provider.disconnect(profileID: "profile") }
        return (server, PaneFileOperations(remote: provider))
    }

    private func remote(_ path: String) -> PaneEntryReference { .remote(profileID: "profile", path: path) }

    func testAnFTPRenameTheServerCannotVouchForAsksAndContinueRenames() async throws {
        let (server, operations) = try await listOnlyServer(files: ["/old.txt": Data("old".utf8)])
        let warnings = AskedWarnings(), asked = AskedConflicts()

        let report = await operations.perform(.rename(remote("/old.txt"), to: "new.txt"),
                                              resolveConflict: { conflict in await asked.add(conflict); return .cancelRemaining },
                                              confirmUnconfirmedName: { warning in await warnings.add(warning); return true })

        XCTAssertEqual(report.items.map(\.outcome), [.completed], "\(report.items)")
        XCTAssertEqual(report.items.map(\.destination), [remote("/new.txt")])
        let shown = await warnings.warnings
        XCTAssertEqual(shown, [PaneUnconfirmedName(source: remote("/old.txt"), destination: remote("/new.txt"))])
        XCTAssertEqual(shown.map(\.name), ["new.txt"])
        let conflicts = await asked.conflicts
        XCTAssertEqual(conflicts, [], "nothing has the name, so there is no conflict to ask about")
        XCTAssertEqual(server.file(at: "/new.txt"), Data("old".utf8))
        XCTAssertNil(server.file(at: "/old.txt"))
    }

    func testCancellingTheUnconfirmedNameWarningLeavesEverythingUnchanged() async throws {
        let (server, operations) = try await listOnlyServer(files: ["/old.txt": Data("old".utf8), "/other.txt": Data("other".utf8)])
        let untouched = server.snapshot
        let warnings = AskedWarnings()

        let report = await operations.perform(.rename(remote("/old.txt"), to: "new.txt"),
                                              confirmUnconfirmedName: { warning in await warnings.add(warning); return false })

        XCTAssertTrue(report.wasCancelled, "\(report.items)")
        XCTAssertEqual(report.items.map(\.outcome), [.cancelled])
        let shown = await warnings.warnings
        XCTAssertEqual(shown.count, 1)
        XCTAssertEqual(server.snapshot, untouched)
        XCTAssertFalse(server.commands.contains { $0.hasPrefix("RNFR") || $0.hasPrefix("RNTO") }, "\(server.commands)")
    }

    /// The warning is the user's to answer. No conflict policy answers it, also not `overwrite`
    /// from an API client with every switch on, and an operation nobody is asked about is cancelled.
    func testNoConflictPolicyOrAPISwitchAnswersTheUnconfirmedNameWarning() async throws {
        let (server, operations) = try await listOnlyServer(files: ["/old.txt": Data("old".utf8)])
        let untouched = server.snapshot

        for policy in PaneConflictPolicy.allCases {
            let rename = PaneOperation.rename(remote("/old.txt"), to: "new.txt").withConflictPolicy(policy)
            let asked = AskedConflicts(), warnings = AskedWarnings()
            let unattended = await operations.perform(rename, resolveConflict: { conflict in await asked.add(conflict); return .replaceAll })
            XCTAssertTrue(unattended.wasCancelled, "\(policy): \(unattended.items)")
            let declined = await operations.perform(rename, resolveConflict: { conflict in await asked.add(conflict); return .replaceAll },
                                                    confirmUnconfirmedName: { warning in await warnings.add(warning); return false })
            XCTAssertTrue(declined.wasCancelled, "\(policy): \(declined.items)")
            let shown = await warnings.warnings, conflicts = await asked.conflicts
            XCTAssertEqual(shown.map(\.name), ["new.txt"], "\(policy)")
            XCTAssertEqual(conflicts, [], "\(policy)")
        }
        XCTAssertEqual(server.snapshot, untouched)
        XCTAssertFalse(server.commands.contains { $0.hasPrefix("RNFR") || $0.hasPrefix("RNTO") }, "\(server.commands)")

        // The same request through the API, with "Allow file changes" and "Allow destructive
        // operations without confirmation" on and `onConflict: overwrite`.
        let host = FakeAutomationHost()
        host.profiles = [AutomationRemoteProfile(id: "profile", protocolName: "ftp", host: "127.0.0.1", port: 21,
                                                 username: "user", isConnected: true)]
        let dispatcher = AutomationDispatcher(host: host, permissions: { AutomationPermissions(mutations: true, unattendedDestructive: true) },
                                              homeDirectory: "/tmp/wsc-auto.none")
        let session = AutomationSession(dispatcher: dispatcher, processID: 1)
        defer { session.closed(); dispatcher.shutdown() }
        let request = AutomationRequest(id: .int(1), method: "operation.rename", params: [
            "path": ["type": "remote", "profile": "profile", "path": "/old.txt"], "newName": "new.txt", "onConflict": "overwrite"
        ])
        let accepted = await dispatcher.perform(request, session: session)
        XCTAssertNotNil(accepted.value, String(describing: accepted.errorMessage))
        guard case .pane(let submitted)? = host.submissions.last?.submission else { return XCTFail("nothing was submitted") }
        XCTAssertEqual(submitted.conflictPolicy, .overwrite)

        let warnings = AskedWarnings()
        let unattended = await operations.perform(submitted, resolveConflict: { _ in .replaceAll })
        XCTAssertTrue(unattended.wasCancelled)
        XCTAssertEqual(server.snapshot, untouched)
        let confirmed = await operations.perform(submitted, resolveConflict: { _ in .replaceAll },
                                                 confirmUnconfirmedName: { warning in await warnings.add(warning); return true })
        XCTAssertEqual(confirmed.items.map(\.outcome), [.completed])
        let shown = await warnings.warnings
        XCTAssertEqual(shown.map(\.name), ["new.txt"], "the API request went through the warning")
        XCTAssertEqual(server.file(at: "/new.txt"), Data("old".utf8))
    }

    /// A name the server shows as taken is not a warning but the normal conflict: Keep Both,
    /// Skip, and Cancel, no Overwrite on FTP. The name Keep Both picks is unproven again.
    func testAnFTPRenameOntoANameProvenTakenFollowsTheNormalConflictRules() async throws {
        let (server, operations) = try await listOnlyServer(files: ["/old.txt": Data("old".utf8), "/kept.txt": Data("kept".utf8)])
        let rename = PaneOperation.rename(remote("/old.txt"), to: "kept.txt")
        let asked = AskedConflicts(), warnings = AskedWarnings()

        let skipped = await operations.perform(rename, resolveConflict: { conflict in await asked.add(conflict); return .skip },
                                               confirmUnconfirmedName: { warning in await warnings.add(warning); return true })
        XCTAssertEqual(skipped.items.map(\.outcome), [.skipped])
        var conflicts = await asked.conflicts, shown = await warnings.warnings
        XCTAssertEqual(conflicts.map(\.destination), [remote("/kept.txt")])
        XCTAssertEqual(conflicts.map(\.canOverwrite), [false])
        XCTAssertEqual(conflicts.map(\.allowsKeepBoth), [true])
        XCTAssertEqual(shown, [], "a taken name is a conflict, not a warning")
        XCTAssertFalse(server.commands.contains { $0.hasPrefix("RNTO") })

        // Overwrite is neither offered nor obeyed.
        let replaced = await operations.perform(rename.withConflictPolicy(.overwrite), resolveConflict: { _ in .replace },
                                                confirmUnconfirmedName: { _ in true })
        guard case .failed? = replaced.items.first?.outcome else { return XCTFail("\(replaced.items)") }
        XCTAssertEqual(server.file(at: "/kept.txt"), Data("kept".utf8))

        // Keep Both: the free name cannot be proven unused either, so the user is warned about it.
        let kept = await operations.perform(rename, resolveConflict: { _ in .keepBoth },
                                            confirmUnconfirmedName: { warning in await warnings.add(warning); return true })
        XCTAssertEqual(kept.items.map(\.destination), [remote("/kept (2).txt")])
        shown = await warnings.warnings
        XCTAssertEqual(shown.map(\.name), ["kept (2).txt"])
        XCTAssertEqual(server.file(at: "/kept (2).txt"), Data("old".utf8))
        XCTAssertEqual(server.file(at: "/kept.txt"), Data("kept".utf8))
        conflicts = await asked.conflicts
        XCTAssertEqual(conflicts.count, 1)
    }

    /// The warning sheet can stay open for a long time. A file that takes the name meanwhile is
    /// found when the rename is carried out, and is then a conflict instead of being replaced.
    func testANameTakenWhileTheWarningWasOpenBecomesAConflict() async throws {
        let (server, operations) = try await listOnlyServer(files: ["/old.txt": Data("old".utf8)])
        let asked = AskedConflicts()

        let report = await operations.perform(.rename(remote("/old.txt"), to: "new.txt"),
                                              resolveConflict: { conflict in await asked.add(conflict); return .skip },
                                              confirmUnconfirmedName: { _ in
            server.storeFile(Data("THEIRS".utf8), at: "/new.txt")
            return true
        })

        XCTAssertEqual(report.items.map(\.outcome), [.skipped], "\(report.items)")
        let conflicts = await asked.conflicts
        XCTAssertEqual(conflicts.map(\.destination), [remote("/new.txt")])
        XCTAssertEqual(server.file(at: "/new.txt"), Data("THEIRS".utf8))
        XCTAssertEqual(server.file(at: "/old.txt"), Data("old".utf8))
        XCTAssertFalse(server.commands.contains { $0.hasPrefix("RNTO") }, "\(server.commands)")
    }

    func testRenameIsRefusedWhenTheListingWasNotFullyUnderstood() async throws {
        // MLST answers 550, and the existing file is listed in a form the MLSD parser does not know.
        let server = try ScriptedFTPServer(supportsMLST: true, sizeAlwaysMissing: true,
                                           unparseableInListings: ["/kept.txt"], mlstAlwaysMissing: true,
                                           files: ["/old.txt": Data("old".utf8), "/kept.txt": Data("kept".utf8)])
        let port = try await server.start()
        defer { server.stop() }
        try await assertRenameIsRefused(server, port: port, from: "/old.txt", to: "/kept.txt")
        XCTAssertTrue(server.commands.contains("MLSD /"))

        XCTAssertEqual(FTPListingParser.parseMLSDListing("type=cdir; .\r\ntype=file;size=3; a.txt\r\n\r\n").unparsedLineCount, 0)
        XCTAssertEqual(FTPListingParser.parseMLSDListing("type=file;size=3; a.txt\r\nno-separator\r\n").unparsedLineCount, 1)
        XCTAssertEqual(FTPListingParser.parseMLSDListing("type=file;size=3; sub/a.txt\r\n").unparsedLineCount, 1,
                       "a path is not a name in the listed folder")
    }

    func testMLSDNamesAreTakenExactlyAsSent() {
        // Spaces and Unicode line separators belong to the name; only CR LF ends a line.
        let names = [" kept", "kept ", "two  spaces", "kept\u{2028}", "kept\u{85}tail", "kept\u{0B}"]
        let listing = FTPListingParser.parseMLSDListing(names.map { "type=file;size=1; \($0)\r\n" }.joined())
        XCTAssertEqual(listing.entries.map(\.name), names)
        XCTAssertEqual(listing.unparsedLineCount, 0)
    }

    func testRenameOntoADotNameNeedsBothMLSTAndMLSDToShowItUnused() async throws {
        // MLSD without MLST: the listing leaves the dot file out, and nothing vouches for the name.
        let hidden = try ScriptedFTPServer(sizeAlwaysMissing: true, hiddenFromListings: ["/.kept"],
                                           files: ["/old.txt": Data("old".utf8), "/.kept": Data("kept".utf8)])
        let hiddenPort = try await hidden.start()
        defer { hidden.stop() }
        try await assertRenameIsRefused(hidden, port: hiddenPort, from: "/old.txt", to: "/.kept")

        // No answer about the name at all (neither MLST nor SIZE): refused for every name.
        let mute = try ScriptedFTPServer(supportsSIZE: false, files: ["/old.txt": Data("old".utf8)])
        let mutePort = try await mute.start()
        defer { mute.stop() }
        try await assertRenameIsRefused(mute, port: mutePort, from: "/old.txt", to: "/new.txt")

        // MLST finds a file the listing hides: a conflict.
        let server = try ScriptedFTPServer(supportsMLST: true, hiddenFromListings: ["/.kept"],
                                           files: ["/old.txt": Data("old".utf8), "/.kept": Data("kept".utf8)])
        let port = try await server.start()
        defer { server.stop() }
        let client = try makeClient(port: port)
        defer { Task { await client.disconnect() } }
        do {
            try await client.rename(from: "/old.txt", to: "/.kept")
            XCTFail("MLST reported the file, so the rename must be a conflict")
        } catch {
            XCTAssertEqual(error as? RemoteFileSystemError, .conflict("/.kept"))
        }
        XCTAssertFalse(server.commands.contains { $0.hasPrefix("RNTO") })

        // MLST says "no such file" and the MLSD listing agrees: the dot name is free.
        try await client.rename(from: "/old.txt", to: "/.new")
        XCTAssertEqual(server.file(at: "/.new"), Data("old".utf8))
        XCTAssertEqual(server.file(at: "/.kept"), Data("kept".utf8))
    }

    func testRenameOntoANameThatDiffersOnlyInLetterCaseIsAConflict() async throws {
        let server = try ScriptedFTPServer(supportsMLST: true, files: ["/old.txt": Data("old".utf8), "/Kept.TXT": Data("kept".utf8)])
        let port = try await server.start()
        defer { server.stop() }
        let client = try makeClient(port: port)
        defer { Task { await client.disconnect() } }
        do {
            try await client.rename(from: "/old.txt", to: "/kept.txt")
            XCTFail("a server that ignores letter case would replace Kept.TXT")
        } catch {
            XCTAssertEqual(error as? RemoteFileSystemError, .conflict("/kept.txt"))
        }
        XCTAssertFalse(server.commands.contains { $0.hasPrefix("RNTO") })
        // Changing only the case of the item's own name is not a conflict with itself.
        try await client.rename(from: "/old.txt", to: "/OLD.txt")
        XCTAssertEqual(server.file(at: "/OLD.txt"), Data("old".utf8))
        XCTAssertEqual(server.file(at: "/Kept.TXT"), Data("kept".utf8))
    }

    /// file→file, file→folder, folder→file, folder→folder: never Overwrite, never a merge.
    func testFTPRenameRulesForFilesAndFolders() async throws {
        let server = try ScriptedFTPServer(supportsMLST: true, directories: ["/dir-a", "/dir-b"], files: [
            "/a.txt": Data("a".utf8), "/b.txt": Data("b".utf8),
            "/dir-a/inner.txt": Data("inner a".utf8), "/dir-b/inner.txt": Data("inner b".utf8)
        ])
        let port = try await server.start()
        defer { server.stop() }
        let profile = RemoteConnectionProfile(id: "profile", host: "127.0.0.1", port: port, username: "user",
                                              tlsMode: RemoteTLSMode.none, allowsInsecureFTP: true)
        let provider = RemotePaneLocationProvider(profiles: [profile],
                                                  credentials: MemoryCredentialStore(passwords: ["profile": "secret"]))
        defer { Task { await provider.disconnect(profileID: "profile") } }
        let operations = PaneFileOperations(remote: provider)
        let untouched = server.snapshot

        for (source, name) in [("/a.txt", "b.txt"), ("/a.txt", "dir-b"), ("/dir-a", "b.txt"), ("/dir-a", "dir-b")] {
            let rename = PaneOperation.rename(.remote(profileID: "profile", path: source), to: name)
            let asked = AskedConflicts()
            // Overwrite is neither offered nor obeyed, also as a client's preset policy.
            for attempt in [rename, rename.withConflictPolicy(.overwrite)] {
                let report = await operations.perform(attempt, resolveConflict: { conflict in
                    await asked.add(conflict)
                    return .replace
                })
                guard case .failed? = report.items.first?.outcome else { return XCTFail("\(source) → \(name): \(report.items)") }
            }
            let conflicts = await asked.conflicts
            XCTAssertEqual(conflicts.count, 2, "\(source) → \(name)")
            XCTAssertEqual(conflicts.map(\.canOverwrite), [false, false], "\(source) → \(name)")
            XCTAssertEqual(conflicts.map(\.allowsKeepBoth), [true, true], "\(source) → \(name)")
            XCTAssertEqual(server.snapshot, untouched, "\(source) → \(name)")
        }
        XCTAssertFalse(server.commands.contains { $0.hasPrefix("RNTO") || $0.hasPrefix("DELE") || $0.hasPrefix("RMD") },
                       "\(server.commands)")

        // Keep Both renames to a free name and leaves the occupant alone.
        let keptFile = await operations.perform(PaneOperation.rename(.remote(profileID: "profile", path: "/a.txt"), to: "b.txt")
            .withConflictPolicy(.keepBoth))
        XCTAssertEqual(keptFile.items.map(\.destination), [.remote(profileID: "profile", path: "/b (2).txt")])
        XCTAssertEqual(server.file(at: "/b (2).txt"), Data("a".utf8))
        XCTAssertEqual(server.file(at: "/b.txt"), Data("b".utf8))
        let keptFolder = await operations.perform(PaneOperation.rename(.remote(profileID: "profile", path: "/dir-a"), to: "dir-b")
            .withConflictPolicy(.keepBoth))
        XCTAssertEqual(keptFolder.items.map(\.destination), [.remote(profileID: "profile", path: "/dir-b (2)")])
        XCTAssertEqual(server.file(at: "/dir-b (2)/inner.txt"), Data("inner a".utf8))
        XCTAssertEqual(server.file(at: "/dir-b/inner.txt"), Data("inner b".utf8), "the folders were not merged")
    }

    // MARK: Only machine-readable evidence shows a name to be unused

    /// The reviewed cases: MLST is unsupported, SIZE answers 550, MLSD is rejected, and only LIST
    /// describes the folder. LIST cannot show a name to be unused, however it is parsed.
    func testRenameIsRefusedWhenOnlyLISTCouldShowTheNameUnused() async throws {
        let cases: [(label: String, target: String, files: [String: Data], symlinks: [String: String])] = [
            ("a name that ends in a space", "/kept ", ["/kept ": Data("kept".utf8)], [:]),
            ("a name that starts with a space", "/ kept", ["/ kept": Data("kept".utf8)], [:]),
            ("a name LIST shows as a symbolic link", "/kept", ["/kept": Data("kept".utf8)], ["/kept": "missing"]),
            ("a name LIST does not show at all", "/new.txt", [:], [:])
        ]
        for testCase in cases {
            let server = try ScriptedFTPServer(supportsMLSD: false, sizeAlwaysMissing: true, listedAsSymlinks: testCase.symlinks,
                                               files: testCase.files.merging(["/old.txt": Data("old".utf8)]) { first, _ in first })
            let port = try await server.start()
            defer { server.stop() }
            try await assertRenameIsRefused(server, port: port, from: "/old.txt", to: testCase.target)
        }
    }

    func testRenameNeedsAnMLST550AndACompleteMLSDListingWithoutTheName() async throws {
        // MLSD without MLST, and MLST without MLSD: one half of the evidence is not enough.
        for (supportsMLST, supportsMLSD) in [(false, true), (true, false)] {
            let server = try ScriptedFTPServer(supportsMLSD: supportsMLSD, supportsMLST: supportsMLST,
                                               files: ["/old.txt": Data("old".utf8)])
            let port = try await server.start()
            defer { server.stop() }
            try await assertRenameIsRefused(server, port: port, from: "/old.txt", to: "/new.txt")
        }

        // Both halves: the rename is sent, and LIST was never asked.
        let server = try ScriptedFTPServer(supportsMLST: true, files: ["/old.txt": Data("old".utf8)])
        let port = try await server.start()
        defer { server.stop() }
        let client = try makeClient(port: port)
        defer { Task { await client.disconnect() } }
        try await client.rename(from: "/old.txt", to: "/new name ")
        XCTAssertEqual(server.file(at: "/new name "), Data("old".utf8))
        XCTAssertFalse(server.commands.contains { $0.hasPrefix("LIST") }, "\(server.commands)")
    }

    func testLISTParserKeepsNamesExactlyAsListed() {
        let entries = FTPListingParser.parseLIST(
            "-rw-r--r-- 1 ftp ftp 4 Jan  2 2024 kept \r\n" +
            "-rw-r--r-- 1 ftp ftp 4 Jan  2 2024  kept\r\n" +
            "lrwxrwxrwx 1 ftp ftp 7 Jan  2 2024 link -> missing\r\n" +
            "-rw-r--r-- 1 ftp ftp 4 Jan  2 2024 a -> b\r\n" +
            "-rw-r--r-- 1 ftp ftp 4 Jan  2 2024 one\u{2028}name\n"
        )
        XCTAssertEqual(entries.map(\.name), ["kept ", " kept", "link", "a -> b", "one\u{2028}name"])
        XCTAssertEqual(entries.map(\.isSymlink), [false, false, true, false, false])
        let dos = FTPListingParser.parseLIST(
            "01-02-24  03:04PM       <DIR>           lead\r\n" +
            "12-31-23  11:59AM                 55  lead.txt\r\n" +
            "12-31-23  11:59AM                 55 trail \r\n"
        )
        XCTAssertEqual(dos.map(\.name), [" lead", " lead.txt", "trail "])
    }

    private func makeUploadSource(_ text: String) throws -> URL {
        let fixture = try AutomationFixture(self)
        let source = fixture.left.appendingPathComponent("upload.bin")
        try Data(text.utf8).write(to: source)
        return source
    }

    /// The reviewed case: SIZE answers 550, MLSD is rejected, and LIST leaves the existing dot file out.
    func testUploadDoesNotReplaceAFileTheServerCannotShowToBeAbsent() async throws {
        let server = try ScriptedFTPServer(supportsMLSD: false, sizeAlwaysMissing: true, hiddenFromListings: ["/.kept"],
                                           files: ["/.kept": Data("KEEP".utf8)])
        let port = try await server.start()
        defer { server.stop() }
        let client = try makeClient(port: port)
        defer { Task { await client.disconnect() } }
        let source = try makeUploadSource("REPLACEMENT")

        do {
            _ = try await client.upload(from: source, to: "/.kept")
            XCTFail("the upload was published although the server could not show .kept to be unused")
        } catch {
            XCTAssertEqual(error as? RemoteFileSystemError, .conflict("/.kept"))
        }
        let skipped = try await client.upload(from: source, to: "/.kept", conflict: .skip)
        XCTAssertEqual(skipped, .skipped)
        XCTAssertEqual(server.file(at: "/.kept"), Data("KEEP".utf8))
        XCTAssertEqual(server.filePaths, ["/.kept"], "nothing was staged on the server")
        XCTAssertFalse(server.commands.contains { $0.hasPrefix("STOR") || $0.hasPrefix("RNTO") }, "\(server.commands)")

        // The pane operation asks through the conflict sheet; Skip keeps the file.
        let profile = RemoteConnectionProfile(id: "profile", host: "127.0.0.1", port: port, username: "user",
                                              tlsMode: RemoteTLSMode.none, allowsInsecureFTP: true)
        let provider = RemotePaneLocationProvider(profiles: [profile],
                                                  credentials: MemoryCredentialStore(passwords: ["profile": "secret"]))
        defer { Task { await provider.disconnect(profileID: "profile") } }
        let hidden = source.deletingLastPathComponent().appendingPathComponent(".kept")
        try Data("REPLACEMENT".utf8).write(to: hidden)
        let asked = AskedConflicts()
        let report = await PaneFileOperations(remote: provider).perform(
            .copy([.local(hidden)], to: .remote(profileID: "profile", path: "/")),
            resolveConflict: { conflict in await asked.add(conflict); return .skip }
        )
        XCTAssertEqual(report.items.map(\.outcome), [.skipped])
        let conflicts = await asked.conflicts
        XCTAssertEqual(conflicts.map(\.destination), [.remote(profileID: "profile", path: "/.kept")])
        XCTAssertEqual(server.file(at: "/.kept"), Data("KEEP".utf8))

        // Overwrite is the user's decision, and then the upload replaces the file.
        let replaced = try await client.upload(from: source, to: "/.kept", conflict: .replace)
        XCTAssertEqual(replaced, .completed)
        XCTAssertEqual(server.file(at: "/.kept"), Data("REPLACEMENT".utf8))
    }

    func testUploadChecksTheNameAgainBeforeItPublishesTheStagedFile() async throws {
        // The name is free when the upload starts; another client creates it while the data arrives.
        let server = try ScriptedFTPServer(supportsMLST: true, filesAppearingDuringUpload: ["/new.bin": Data("THEIRS".utf8)])
        let port = try await server.start()
        defer { server.stop() }
        let client = try makeClient(port: port)
        defer { Task { await client.disconnect() } }
        let source = try makeUploadSource("OURS")

        do {
            _ = try await client.upload(from: source, to: "/new.bin")
            XCTFail("the staged upload replaced a file that appeared during the transfer")
        } catch {
            XCTAssertEqual(error as? RemoteFileSystemError, .conflict("/new.bin"))
        }
        XCTAssertEqual(server.file(at: "/new.bin"), Data("THEIRS".utf8))
        XCTAssertEqual(server.filePaths, ["/new.bin"], "the staged file was removed: \(server.commands)")
        XCTAssertFalse(server.commands.contains("RNTO /new.bin"), "\(server.commands)")
    }

    func testUploadNeverPutsAFileInPlaceOfAFolder() async throws {
        // With and without MLST: the folder is reported by MLST, or found in the MLSD listing.
        for supportsMLST in [true, false] {
            let server = try ScriptedFTPServer(supportsMLST: supportsMLST, directories: ["/kept"],
                                               files: ["/kept/inner.txt": Data("inner".utf8)])
            let port = try await server.start()
            defer { server.stop() }
            let client = try makeClient(port: port)
            defer { Task { await client.disconnect() } }
            let source = try makeUploadSource("FILE")
            let untouched = server.snapshot
            for policy in [RemoteConflictPolicy.fail, .replace] {
                do {
                    _ = try await client.upload(from: source, to: "/kept", conflict: policy)
                    XCTFail("MLST \(supportsMLST) \(policy): a file was uploaded over a folder")
                } catch {
                    XCTAssertEqual(error as? RemoteFileSystemError, .conflict("/kept"))
                }
            }
            XCTAssertEqual(server.snapshot, untouched, "MLST \(supportsMLST)")
            XCTAssertFalse(server.commands.contains { $0.hasPrefix("STOR") || $0.hasPrefix("RNFR") }, "\(server.commands)")
        }
    }

    func testUploadToANameShownUnusedByMLSTAndMLSDNeedsNoQuestion() async throws {
        let server = try ScriptedFTPServer(supportsMLST: true, files: ["/other.bin": Data("other".utf8)])
        let port = try await server.start()
        defer { server.stop() }
        let client = try makeClient(port: port)
        defer { Task { await client.disconnect() } }
        let source = try makeUploadSource("OURS")
        let outcome = try await client.upload(from: source, to: "/.new")
        XCTAssertEqual(outcome, .completed)
        XCTAssertEqual(server.file(at: "/.new"), Data("OURS".utf8))
        XCTAssertEqual(server.file(at: "/other.bin"), Data("other".utf8))
    }

    // MARK: Fourth review

    /// The reviewed case: MLST and SIZE answer 550, and MLSD is answered with LIST records. The
    /// records were ignored without being counted, so the listing "showed" the name to be unused.
    func testAnMLSDReplyInLISTFormatIsNeverProofThatANameIsUnused() async throws {
        let server = try ScriptedFTPServer(supportsMLST: true, sizeAlwaysMissing: true, mlstAlwaysMissing: true,
                                           mlsdSendsLISTFormat: true,
                                           files: ["/source": Data("SOURCE".utf8), "/kept": Data("KEEP".utf8)])
        let port = try await server.start()
        defer { server.stop() }
        let client = try makeClient(port: port)
        defer { Task { await client.disconnect() } }

        do {
            try await client.rename(from: "/source", to: "/kept")
            XCTFail("the rename was sent although the MLSD reply was not an MLSD listing")
        } catch {}
        XCTAssertEqual(server.file(at: "/kept"), Data("KEEP".utf8), "the existing file keeps its bytes")
        XCTAssertEqual(server.file(at: "/source"), Data("SOURCE".utf8))
        XCTAssertFalse(server.commands.contains { $0.hasPrefix("RNFR") || $0.hasPrefix("RNTO") }, "\(server.commands)")
    }

    /// RFC 3659: a record is facts (`name=value;` each) followed by one space and the name.
    func testMLSDRecordsAreValidatedAgainstTheGrammar() {
        func unparsed(_ text: String) -> Int { FTPListingParser.parseMLSDListing(text).unparsedLineCount }
        func names(_ text: String) -> [String] { FTPListingParser.parseMLSDListing(text).entries.map(\.name) }

        let list = "-rw-r--r-- 1 ftp ftp 4 Jan  2 2024 kept\r\n-rw-r--r-- 1 ftp ftp 6 Jan  2 2024 source\r\n"
        XCTAssertEqual(unparsed(list), 2)
        XCTAssertEqual(names(list), [], "a LIST record is not an entry named after its tail")
        XCTAssertEqual(unparsed("01-02-24  03:04PM       <DIR>          Folder\r\n"), 1)
        XCTAssertEqual(unparsed("total 8\r\n"), 1)

        for malformed in ["type=file;size=3 a.txt", "type=file a.txt", "type; a.txt", "=file; a.txt", "type=file;;size=3; a.txt",
                          "size=3;garbage; a.txt", "type=file;size=3;", "a.txt"] {
            XCTAssertEqual(unparsed(malformed + "\r\n"), 1, malformed)
            XCTAssertEqual(names(malformed + "\r\n"), [], malformed)
        }
        for (valid, name) in [("type=file;size=3; a.txt", "a.txt"), ("Type=file;Size=3;Modify=20240102030405.123; a.txt", "a.txt"),
                              (" bare name", "bare name"), ("type=file;UNIX.mode=0644;unique=fd01g1a; a  b ", "a  b "),
                              ("type=OS.unix=slink:/target; link", "link"), ("perm=; empty value", "empty value")] {
            XCTAssertEqual(unparsed(valid + "\r\n"), 0, valid)
            XCTAssertEqual(names(valid + "\r\n"), [name], valid)
        }
        // One malformed record makes the whole listing unfit as proof, whatever else it lists.
        XCTAssertEqual(unparsed("type=file;size=3; a.txt\r\n-rw-r--r-- 1 ftp ftp 4 Jan  2 2024 kept\r\ntype=dir; d\r\n"), 1)
    }

    /// The reviewed case: the destination was a file when the upload started and a populated
    /// folder when the data had arrived. The folder was renamed to a hidden backup name.
    func testAReplacingUploadNeverMovesAsideAFolderThatTookTheNameDuringTheTransfer() async throws {
        let server = try ScriptedFTPServer(supportsMLST: true, turnsIntoFolderDuringUpload: ["/.kept"],
                                           files: ["/.kept": Data("KEEP".utf8)])
        let port = try await server.start()
        defer { server.stop() }
        let client = try makeClient(port: port)
        defer { Task { await client.disconnect() } }
        let source = try makeUploadSource("upload data")

        do {
            _ = try await client.upload(from: source, to: "/.kept", conflict: .replace)
            XCTFail("a file was published in place of a folder")
        } catch {
            XCTAssertEqual(error as? RemoteFileSystemError, .conflict("/.kept"))
        }
        XCTAssertTrue(server.isDirectory("/.kept"), "\(server.snapshot.keys.sorted())")
        XCTAssertEqual(server.file(at: "/.kept/inner"), Data("IRREPLACEABLE".utf8))
        XCTAssertEqual(server.filePaths, ["/.kept/inner"], "nothing was moved aside and the staged file is gone: \(server.commands)")
        XCTAssertFalse(server.commands.contains("RNFR /.kept"), "\(server.commands)")
    }

    /// The reviewed case: MLST reports the name without a `type` fact, and it is a folder.
    func testAReplacingUploadRefusesADestinationWhoseKindTheServerDoesNotTell() async throws {
        let server = try ScriptedFTPServer(supportsMLST: true, mlstOmitsType: true, directories: ["/.kept"],
                                           files: ["/.kept/inner": Data("IRREPLACEABLE".utf8)])
        let port = try await server.start()
        defer { server.stop() }
        let client = try makeClient(port: port)
        defer { Task { await client.disconnect() } }
        let source = try makeUploadSource("upload data")
        let untouched = server.snapshot

        do {
            _ = try await client.upload(from: source, to: "/.kept", conflict: .replace)
            XCTFail("an item of unknown kind was replaced")
        } catch {
            XCTAssertEqual(error as? RemoteFileSystemError, .conflict("/.kept"))
        }
        XCTAssertEqual(server.snapshot, untouched)
        XCTAssertFalse(server.commands.contains { $0.hasPrefix("RNFR") || $0.hasPrefix("STOR") }, "\(server.commands)")
    }

    /// The reviewed case: a file appears under the name while the data arrives, and the server
    /// has no SIZE. The cleanup asked SIZE first and gave up, leaving the staged upload behind.
    func testALateConflictRemovesTheStagedUploadAlsoWithoutSIZE() async throws {
        let server = try ScriptedFTPServer(supportsMLST: true, supportsSIZE: false,
                                           filesAppearingDuringUpload: ["/.kept": Data("THEIRS".utf8)])
        let port = try await server.start()
        defer { server.stop() }
        let client = try makeClient(port: port)
        defer { Task { await client.disconnect() } }
        let source = try makeUploadSource("upload data")

        do {
            _ = try await client.upload(from: source, to: "/.kept")
            XCTFail("the staged upload replaced a file that appeared during the transfer")
        } catch {
            XCTAssertEqual(error as? RemoteFileSystemError, .conflict("/.kept"))
        }
        XCTAssertEqual(server.file(at: "/.kept"), Data("THEIRS".utf8))
        XCTAssertEqual(server.filePaths, ["/.kept"], "the staged file was left behind: \(server.commands)")
        XCTAssertTrue(server.commands.contains { $0.hasPrefix("DELE /.ws-") }, "\(server.commands)")
    }

    /// The reviewed case: on a server without MLST and MLSD an upload cannot prove its name
    /// unused. A local file asked; an archive entry failed the item without asking.
    func testArchiveEntriesUploadedToFTPAskPerItemLikeLocalFiles() async throws {
        let server = try ScriptedFTPServer(supportsMLSD: false)
        let port = try await server.start()
        defer { server.stop() }
        let profile = RemoteConnectionProfile(id: "profile", host: "127.0.0.1", port: port, username: "user",
                                              tlsMode: RemoteTLSMode.none, allowsInsecureFTP: true)
        let provider = RemotePaneLocationProvider(profiles: [profile],
                                                  credentials: MemoryCredentialStore(passwords: ["profile": "secret"]))
        defer { Task { await provider.disconnect(profileID: "profile") } }
        let fixture = try AutomationFixture(self)
        let single = fixture.left.appendingPathComponent("a")
        try Data("FROM ARCHIVE".utf8).write(to: single)
        let tree = fixture.left.appendingPathComponent("tree", isDirectory: true)
        try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: false)
        try Data("one".utf8).write(to: tree.appendingPathComponent("one.txt"))
        try Data("two".utf8).write(to: tree.appendingPathComponent("two.txt"))
        try FileManager.default.createDirectory(at: tree.appendingPathComponent("sub"), withIntermediateDirectories: false)
        try Data("dot".utf8).write(to: tree.appendingPathComponent("sub/.hidden"))
        let archive = fixture.right.appendingPathComponent("archive.zip")
        _ = try ZipArchiveWriter.create(from: [single, tree], at: archive)
        let operations = PaneFileOperations(remote: provider)
        let root = PaneLocation.remote(profileID: "profile", path: "/")

        let asked = AskedConflicts()
        let file = await operations.perform(.copy([.archive(archiveURL: archive, path: "a")], to: root),
                                            resolveConflict: { conflict in await asked.add(conflict); return .replace })
        XCTAssertEqual(file.items.map(\.outcome), [.completed], "\(file.items)")
        var conflicts = await asked.conflicts
        XCTAssertEqual(conflicts.map(\.destination), [.remote(profileID: "profile", path: "/a")])
        XCTAssertEqual(server.file(at: "/a"), Data("FROM ARCHIVE".utf8))

        // A folder: every file in it is its own question, and Skip leaves that file out.
        let folder = await operations.perform(.copy([.archive(archiveURL: archive, path: "tree")], to: root),
                                              resolveConflict: { conflict in
            await asked.add(conflict)
            return conflict.destination == .remote(profileID: "profile", path: "/tree/two.txt") ? .skip : .replace
        })
        XCTAssertEqual(folder.items.map(\.outcome), [.completed], "\(folder.items)")
        conflicts = await asked.conflicts
        XCTAssertEqual(Set(conflicts.dropFirst().map(\.destination)),
                       [.remote(profileID: "profile", path: "/tree/one.txt"), .remote(profileID: "profile", path: "/tree/two.txt"),
                        .remote(profileID: "profile", path: "/tree/sub/.hidden")])
        XCTAssertEqual(server.file(at: "/tree/one.txt"), Data("one".utf8))
        XCTAssertNil(server.file(at: "/tree/two.txt"))
        XCTAssertEqual(server.file(at: "/tree/sub/.hidden"), Data("dot".utf8), "a dot file in a subfolder is uploaded under its own path")
        XCTAssertEqual(server.filePaths, ["/a", "/tree/one.txt", "/tree/sub/.hidden"], "\(server.commands)")

        // A move keeps the archive entry when one of its files was skipped. This server
        // computes no digest of a file, so the move only copies in any case, and says so.
        let moved = await operations.perform(.move([.archive(archiveURL: archive, path: "tree")],
                                                   to: .remote(profileID: "profile", path: "/tree")),
                                             resolveConflict: { conflict in
            conflict.destination == .remote(profileID: "profile", path: "/tree/tree/two.txt") ? .skip : .replace
        })
        guard case .copied(let kept)? = moved.items.first?.outcome, moved.items.count == 1 else { return XCTFail("\(moved.items)") }
        XCTAssertTrue(kept.contains("cannot verify the upload"), kept)
        XCTAssertTrue(try ZipArchive(url: archive).entries.contains { $0.path == "tree/two.txt" }, "the entry was removed")
    }

    private func makeClient(port: UInt16) throws -> FTPClient {
        FTPClient(
            profile: RemoteConnectionProfile(
                id: "profile",
                host: "127.0.0.1",
                port: port,
                username: "user",
                tlsMode: RemoteTLSMode.none,
                allowsInsecureFTP: true
            ),
            credentials: MemoryCredentialStore(passwords: ["profile": "secret"])
        )
    }
}
// MARK: The eighth review

extension FTPClientTests {
    /// The reviewed case on a real FTP connection. The server offers `XCRC` and no other digest.
    /// While the move downloads its source from the staged name, another client renames that
    /// file away and puts one of the same length and the same CRC-32 there. The server's honest
    /// CRC matched the downloaded copy, and the other client's file was deleted.
    func testAMoveFromAServerThatOffersOnlyACRCReadsTheFileBackAndKeepsAnotherFileWithThatCRC() async throws {
        let a = Data("29dee7902f2a0712144c930d".utf8), b = Data("2729fe81580289d014e984cf".utf8)
        let root = URL(fileURLWithPath: "/tmp/wsc-ftp-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { if root.path.hasPrefix("/tmp/wsc-ftp-") { try? FileManager.default.removeItem(at: root) } }
        let box = ServerBox()
        let server = try ScriptedFTPServer(supportsMLST: true, beforeFileData: {
            guard let server = box.server, let staged = server.filePaths.first(where: { $0.hasPrefix("/.ws-") }),
                  server.file(at: "/saved-original") == nil, server.move(from: staged, to: "/saved-original") else { return }
            server.storeFile(b, at: staged)
        }, digestFeatures: [" XCRC"], files: ["/source": a])
        box.server = server
        XCTAssertEqual(server.digest(of: "/source", .crc32), "2d88261d", "the fixture's two files share this CRC-32")
        let port = try await server.start()
        defer { server.stop() }
        let profile = RemoteConnectionProfile(id: "profile", host: "127.0.0.1", port: port, username: "user",
                                              tlsMode: RemoteTLSMode.none, allowsInsecureFTP: true)
        let provider = RemotePaneLocationProvider(profiles: [profile], credentials: MemoryCredentialStore(passwords: ["profile": "secret"]))

        let report = await PaneFileOperations(remote: provider).perform(.move([.remote(profileID: "profile", path: "/source")], to: .local(root)))
        await provider.disconnect(profileID: "profile")

        let commands = server.commands
        XCTAssertFalse(commands.contains { $0.hasPrefix("XCRC") }, "\(commands)")
        XCTAssertFalse(commands.contains { $0.hasPrefix("DELE ") }, "a file was deleted: \(commands)")
        XCTAssertEqual(commands.filter { $0.hasPrefix("RETR ") }.count, 2, "the staged file was not read back: \(commands)")
        XCTAssertEqual(server.file(at: "/source"), b, "the other client's file was deleted or not given the source's name: \(server.filePaths)")
        XCTAssertEqual(server.file(at: "/saved-original"), a)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("source")), a)
        guard case .failed(let reason)? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
        XCTAssertTrue(reason.contains("was copied, but its source was kept"), reason)
    }

    /// The client asks an automation API operation's permission after its own waits, directly
    /// before the command that changes the server: here it is turned off by a command that
    /// changes nothing and comes after every check of the caller.
    func testTheFTPClientAsksThePermissionDirectlyBeforeEachCommandThatChangesTheServer() async throws {
        let local = URL(fileURLWithPath: "/tmp/wsc-ftp-" + UUID().uuidString.prefix(8).lowercased())
        try Data("NEW".utf8).write(to: local)
        defer { if local.path.hasPrefix("/tmp/wsc-ftp-") { try? FileManager.default.removeItem(at: local) } }
        // What turns the permission off, the request, and the commands that must not follow.
        let cases: [(label: String, trigger: String, forbidden: [String], request: (FTPClient) async throws -> Void)] = [
            ("delete, while connecting", "FEAT", ["DELE"], { try await $0.delete(path: "/file", isDirectory: false) }),
            ("new folder, while connecting", "FEAT", ["MKD"], { try await $0.makeDirectory(path: "/new") }),
            ("rename, during the lookup of the new name", "MLSD", ["RNFR", "RNTO"], { try await $0.rename(from: "/file", to: "/renamed") }),
            ("rename, between its two commands", "RNFR", ["RNTO"], { try await $0.rename(from: "/file", to: "/renamed") }),
            ("upload, during the lookup of its name", "MLSD", ["STOR", "RNTO"], { _ = try await $0.upload(from: local, to: "/uploaded", conflict: .fail) }),
            ("upload, while its data arrives", "STOR", ["RNFR", "RNTO"], { _ = try await $0.upload(from: local, to: "/uploaded", conflict: .fail) }),
            ("replacing upload, while its data arrives", "STOR", ["RNFR", "RNTO"], { _ = try await $0.upload(from: local, to: "/file", conflict: .replace) })
        ]
        for test in cases {
            let allowed = ServerBox()
            let server = try ScriptedFTPServer(supportsMLST: true, onCommand: { if $0.hasPrefix(test.trigger) { allowed.revoked = true } },
                                               files: ["/file": Data("KEEP".utf8)])
            let port = try await server.start()
            defer { server.stop() }
            let client = try makeClient(port: port)
            let authority = OperationAuthority(permissions: { AutomationPermissions(mutations: !allowed.revoked, unattendedDestructive: !allowed.revoked) },
                                               removesUnattended: true)
            do {
                try await OperationAuthority.$current.withValue(authority) { try await test.request(client) }
                XCTFail("\(test.label): the request was carried out after the permission was turned off")
            } catch {
                XCTAssertTrue(error is OperationAuthority.Revoked, "\(test.label): \(error)")
            }
            await client.disconnect()
            let commands = server.commands, after = commands.drop { !$0.hasPrefix(test.trigger) }.dropFirst()
            XCTAssertTrue(allowed.revoked, "\(test.label): \(commands)")
            XCTAssertFalse(after.contains { command in test.forbidden.contains { command.hasPrefix($0) } }, "\(test.label): \(commands)")
            XCTAssertEqual(server.snapshot, ["/": Data?.none, "/file": Data("KEEP".utf8)], "\(test.label): \(commands)")
        }
    }
}

private final class ServerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var held: ScriptedFTPServer?
    private var flag = false
    var server: ScriptedFTPServer? {
        get { lock.withLock { held } }
        set { lock.withLock { held = newValue } }
    }
    var revoked: Bool {
        get { lock.withLock { flag } }
        set { lock.withLock { flag = newValue } }
    }
}

private actor AskedWarnings {
    private(set) var warnings: [PaneUnconfirmedName] = []
    func add(_ warning: PaneUnconfirmedName) { warnings.append(warning) }
}

private actor AskedConflicts {
    private(set) var conflicts: [PaneFileConflict] = []
    func add(_ conflict: PaneFileConflict) { conflicts.append(conflict) }
}

private actor AsyncSignal {
    private var continuation: CheckedContinuation<Void, Never>?
    private var isSignalled = false

    func wait() async {
        if isSignalled {
            return
        }
        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func signal() {
        if let continuation {
            self.continuation = nil
            continuation.resume()
        } else {
            isSignalled = true
        }
    }
}


private actor MemoryCredentialStore: RemoteCredentialStore {
    private var passwords: [String: String]

    init(passwords: [String: String] = [:]) {
        self.passwords = passwords
    }

    func password(for profileID: String) async throws -> String? {
        passwords[profileID]
    }

    func setPassword(_ password: String, for profileID: String) async throws {
        passwords[profileID] = password
    }

    func removePassword(for profileID: String) async throws {
        passwords.removeValue(forKey: profileID)
    }
}

private final class ScriptedFTPServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "FTPClientTests.ScriptedServer")
    private let lock = NSLock()
    private let listener: NWListener
    private let password: String
    private let supportsEPSV: Bool
    private let supportsMLSD: Bool
    private let slowTransfers: Bool
    private let disconnectOnCommand: String?
    private let supportsMLST: Bool
    private let supportsSIZE: Bool
    /// SIZE answers 550 for every path, as some servers do in ASCII mode or for names they hide.
    private let sizeAlwaysMissing: Bool
    /// Existing paths left out of LIST and MLSD output.
    private let hiddenFromListings: Set<String>
    /// Existing paths listed in a form no listing parser understands.
    private let unparseableInListings: Set<String>
    /// MLST answers 550 for every path, although the server lists the name.
    private let mlstAlwaysMissing: Bool
    /// Existing paths that LIST shows as symbolic links (`name -> target`).
    private let listedAsSymlinks: [String: String]
    /// Files another client creates while an upload's data is still arriving.
    private let filesAppearingDuringUpload: [String: Data]
    /// Files that another client replaces with a populated folder while an upload's data arrives.
    private let turnsIntoFolderDuringUpload: Set<String>
    /// MLSD is accepted but answered with `ls -l` records, as a misconfigured server does.
    private let mlsdSendsLISTFormat: Bool
    /// MLST answers 250 without a `type` fact.
    fileprivate let mlstOmitsType: Bool
    /// Runs when a RETR is about to send the file's bytes.
    fileprivate let beforeFileData: @Sendable () -> Void
    /// More lines for the FEAT reply, such as ` HASH SHA-256*;MD5` or ` XCRC`; the server answers those commands.
    fileprivate let digestFeatures: [String]
    /// The digest commands answer for other content than the file has.
    fileprivate let digestsAreWrong: Bool
    /// Runs with every command the server receives, before it is answered.
    private let onCommand: @Sendable (String) -> Void
    private var files: [String: Data]
    private var directories: Set<String> = ["/"]
    private var observedCommands: [String] = []
    private var sessions: [ScriptedFTPConnection] = []
    private var readyContinuation: CheckedContinuation<UInt16, Error>?

    var commands: [String] {
        lock.withLock { observedCommands }
    }

    init(
        password: String = "secret",
        supportsEPSV: Bool = true,
        supportsMLSD: Bool = true,
        slowTransfers: Bool = false,
        disconnectOnCommand: String? = nil,
        supportsMLST: Bool = false,
        supportsSIZE: Bool = true,
        sizeAlwaysMissing: Bool = false,
        hiddenFromListings: Set<String> = [],
        unparseableInListings: Set<String> = [],
        mlstAlwaysMissing: Bool = false,
        listedAsSymlinks: [String: String] = [:],
        filesAppearingDuringUpload: [String: Data] = [:],
        turnsIntoFolderDuringUpload: Set<String> = [],
        mlsdSendsLISTFormat: Bool = false,
        mlstOmitsType: Bool = false,
        beforeFileData: @escaping @Sendable () -> Void = {},
        digestFeatures: [String] = [],
        digestsAreWrong: Bool = false,
        onCommand: @escaping @Sendable (String) -> Void = { _ in },
        directories: Set<String> = [],
        files: [String: Data] = [:]
    ) throws {
        self.password = password
        self.supportsEPSV = supportsEPSV
        self.supportsMLSD = supportsMLSD
        self.slowTransfers = slowTransfers
        self.disconnectOnCommand = disconnectOnCommand
        self.supportsMLST = supportsMLST
        self.supportsSIZE = supportsSIZE
        self.sizeAlwaysMissing = sizeAlwaysMissing
        self.hiddenFromListings = hiddenFromListings
        self.unparseableInListings = unparseableInListings
        self.mlstAlwaysMissing = mlstAlwaysMissing
        self.listedAsSymlinks = listedAsSymlinks
        self.filesAppearingDuringUpload = filesAppearingDuringUpload
        self.turnsIntoFolderDuringUpload = turnsIntoFolderDuringUpload
        self.mlsdSendsLISTFormat = mlsdSendsLISTFormat
        self.mlstOmitsType = mlstOmitsType
        self.beforeFileData = beforeFileData
        self.digestFeatures = digestFeatures
        self.digestsAreWrong = digestsAreWrong
        self.onCommand = onCommand
        self.directories.formUnion(directories)
        self.files = files
        self.listener = try NWListener(using: .tcp, on: .any)
    }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            readyContinuation = continuation
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    guard let port = listener.port?.rawValue else {
                        readyContinuation?.resume(throwing: RemoteFileSystemError.io("Listener has no bound port."))
                        readyContinuation = nil
                        return
                    }
                    readyContinuation?.resume(returning: port)
                    readyContinuation = nil
                case .failed(let error):
                    readyContinuation?.resume(throwing: error)
                    readyContinuation = nil
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { return }
                let session = ScriptedFTPConnection(server: self, connection: connection, queue: queue)
                self.lock.withLock { self.sessions.append(session) }
                session.start()
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.cancel()
    }

    fileprivate func record(_ command: String) {
        lock.withLock { observedCommands.append(command) }
        onCommand(command)
    }

    fileprivate func matchesPassword(_ value: String) -> Bool {
        value == password
    }

    fileprivate func supports(_ feature: String) -> Bool {
        switch feature {
        case "EPSV": supportsEPSV
        case "MLST": supportsMLST
        case "SIZE": supportsSIZE
        default: supportsMLSD
        }
    }

    /// Every file with its bytes and every folder, to show that nothing changed.
    fileprivate var snapshot: [String: Data?] {
        lock.withLock {
            var result: [String: Data?] = [:]
            for (path, data) in files { result[path] = data }
            for path in directories { result[path] = Data?.none }
            return result
        }
    }

    fileprivate func isDirectory(_ path: String) -> Bool {
        lock.withLock { directories.contains(Self.normalize(path)) }
    }

    /// The size SIZE reports, or nil for "550": folders, missing files, and a server that never tells.
    fileprivate func reportedSize(of path: String) -> Int? {
        sizeAlwaysMissing ? nil : file(at: path)?.count
    }

    /// Whether MLST reports the path; false for "550".
    fileprivate func reportsFacts(of path: String) -> Bool {
        !mlstAlwaysMissing && (file(at: path) != nil || isDirectory(path))
    }

    fileprivate func uploadFinished() {
        lock.withLock {
            for (path, data) in filesAppearingDuringUpload { files[Self.normalize(path)] = data }
            for path in turnsIntoFolderDuringUpload.map(Self.normalize) {
                files[path] = nil
                directories.insert(path)
                files[path + "/inner"] = Data("IRREPLACEABLE".utf8)
            }
        }
    }

    /// The digest of the file at `path` as lowercase hexadecimal; nil when there is no such file.
    fileprivate func digest(of path: String, _ algorithm: ChecksumAlgorithm) -> String? {
        guard var data = file(at: path) else { return nil }
        if digestsAreWrong { data.append(0) }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("wsc-ftp-digest-\(UUID().uuidString)")
        guard (try? data.write(to: scratch)) != nil else { return nil }
        defer { try? FileManager.default.removeItem(at: scratch) }
        return try? FileChecksums.digest(scratch, algorithm: algorithm)
    }

    fileprivate func shouldDisconnect(on command: String) -> Bool {
        disconnectOnCommand == command
    }

    fileprivate func isSlowTransfer() -> Bool {
        slowTransfers
    }

    fileprivate func file(at path: String) -> Data? {
        lock.withLock { files[Self.normalize(path)] }
    }
    fileprivate var filePaths: Set<String> {
        lock.withLock { Set(files.keys) }
    }

    fileprivate func storeFile(_ data: Data, at path: String) {
        lock.withLock { files[Self.normalize(path)] = data }
    }

    fileprivate func removeFile(at path: String) -> Bool {
        lock.withLock { files.removeValue(forKey: Self.normalize(path)) != nil }
    }

    fileprivate func createDirectory(at path: String) -> Bool {
        lock.withLock { directories.insert(Self.normalize(path)).inserted }
    }

    fileprivate func removeDirectory(at path: String) -> Bool {
        lock.withLock {
            let normalized = Self.normalize(path)
            guard !files.keys.contains(where: { Self.parent($0) == normalized }),
                  !directories.contains(where: { $0 != normalized && Self.parent($0) == normalized }) else {
                return false
            }
            return directories.remove(normalized) != nil
        }
    }

    /// RNTO as common servers do it: an existing destination file is replaced without a word.
    fileprivate func move(from source: String, to destination: String) -> Bool {
        lock.withLock {
            let source = Self.normalize(source)
            let destination = Self.normalize(destination)
            if directories.remove(source) != nil {
                directories.insert(destination)
                for (path, data) in files where path.hasPrefix(source + "/") {
                    files[path] = nil
                    files[destination + path.dropFirst(source.count)] = data
                }
                return true
            }
            guard !directories.contains(destination), let data = files.removeValue(forKey: source) else { return false }
            files[destination] = data
            return true
        }
    }

    /// The lines of a LIST or MLSD reply for a folder.
    fileprivate func listingRows(at path: String, machineReadable: Bool) -> [String] {
        lock.withLock {
            let directory = Self.normalize(path)
            let children = files.map { ($0.key, Optional($0.value)) } + directories.map { ($0, Data?.none) }
            return children.compactMap { path, data in
                guard path != directory, Self.parent(path) == directory, !hiddenFromListings.contains(path) else { return nil }
                let name = (path as NSString).lastPathComponent
                if unparseableInListings.contains(path) { return "#\(name)\r\n" }
                let machineReadable = machineReadable && !mlsdSendsLISTFormat
                if !machineReadable, let target = listedAsSymlinks[path] {
                    return "lrwxrwxrwx 1 ftp ftp \(target.utf8.count) Jan  2 2024 \(name) -> \(target)\r\n"
                }
                switch (machineReadable, data) {
                case (true, let data?): return "type=file;size=\(data.count);modify=20240102030405;perm=adfr; \(name)\r\n"
                case (true, nil): return "type=dir;modify=20240102030405;perm=el; \(name)\r\n"
                case (false, let data?): return "-rw-r--r-- 1 ftp ftp \(data.count) Jan  2 2024 \(name)\r\n"
                case (false, nil): return "drwxr-xr-x 2 ftp ftp 64 Jan  2 2024 \(name)\r\n"
                }
            }
        }
    }

    fileprivate static func normalize(_ path: String) -> String {
        let prefixed = path.hasPrefix("/") ? path : "/" + path
        let normalized = URL(fileURLWithPath: prefixed).standardizedFileURL.path
        return normalized.isEmpty ? "/" : normalized
    }

    fileprivate static func parent(_ path: String) -> String {
        let parent = (path as NSString).deletingLastPathComponent
        return parent.isEmpty ? "/" : parent
    }
}

private final class ScriptedFTPConnection: @unchecked Sendable {
    private let server: ScriptedFTPServer
    private let connection: NWConnection
    private let queue: DispatchQueue
    private var controlBuffer = Data()
    private var passiveListener: NWListener?
    private var pendingDataConnection: NWConnection?
    private var dataConnectionWaiter: CheckedContinuation<NWConnection, Never>?
    private var renameSource: String?
    private var hashAlgorithm = "SHA-1"

    init(server: ScriptedFTPServer, connection: NWConnection, queue: DispatchQueue) {
        self.server = server
        self.connection = connection
        self.queue = queue
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            if case .ready = state {
                self?.send("220 Scripted FTP ready\r\n")
            }
        }
        connection.start(queue: queue)
        receiveControl()
    }

    private func receiveControl() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, complete, error in
            guard let self else { return }
            if let data { controlBuffer.append(data) }
            while let range = controlBuffer.range(of: Data([0x0d, 0x0a])) {
                let lineData = controlBuffer.subdata(in: 0..<range.lowerBound)
                controlBuffer.removeSubrange(0..<range.upperBound)
                let line = String(decoding: lineData, as: UTF8.self)
                handle(line)
            }
            if complete || error != nil {
                connection.cancel()
            } else {
                receiveControl()
            }
        }
    }

    private func handle(_ line: String) {
        let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
        let command = String(parts.first ?? "").uppercased()
        let argument = parts.count > 1 ? String(parts[1]) : ""
        server.record(line)
        if server.shouldDisconnect(on: command) {
            connection.cancel()
            return
        }

        switch command {
        case "USER":
            send("331 Password required\r\n")
        case "PASS":
            send(server.matchesPassword(argument) ? "230 Logged in\r\n" : "530 Login incorrect\r\n")
        case "FEAT":
            let more = server.digestFeatures.map { $0 + "\r\n" }.joined()
            send("211-Features\r\n UTF8\r\n MLST type*;size*;modify*;perm*;\r\n MLSD\r\n EPSV\r\n\(more)211 End\r\n")
        case "OPTS":
            if argument.uppercased().hasPrefix("HASH ") { hashAlgorithm = String(argument.dropFirst(5)) }
            send("200 UTF8 enabled\r\n")
        case "HASH", "XSHA256", "XSHA1", "XMD5", "XCRC":
            guard server.digestFeatures.contains(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix(command) }) else {
                send("502 Command unsupported\r\n")
                return
            }
            let algorithm: ChecksumAlgorithm = switch command == "HASH" ? hashAlgorithm : command {
            case "SHA-256", "XSHA256": .sha256
            case "MD5", "XMD5": .md5
            case "XCRC": .crc32
            default: .sha1
            }
            guard let digest = server.digest(of: argument, algorithm), let size = server.file(at: argument)?.count else {
                send("550 File not found\r\n")
                return
            }
            send(command == "HASH" ? "213 \(hashAlgorithm) 0-\(max(0, size - 1)) \(digest) \(argument)\r\n" : "250 \(digest.uppercased())\r\n")
        case "TYPE":
            send("200 Binary type set\r\n")
        case "EPSV":
            guard server.supports("EPSV") else {
                closePassiveListener()
                send("502 EPSV unsupported\r\n")
                return
            }
            openPassiveListener { [weak self] port in
                self?.send("229 Entering Extended Passive Mode (|||\(port)|)\r\n")
            }
        case "PASV":
            openPassiveListener { [weak self] port in
                let high = port / 256
                let low = port % 256
                self?.send("227 Entering Passive Mode (127,0,0,1,\(high),\(low))\r\n")
            }
        case "MLSD":
            guard server.supports("MLSD") else {
                closePassiveListener()
                send("502 MLSD unsupported\r\n")
                return
            }
            beginDownload(command: command, path: argument, listing: true)
        case "LIST":
            beginDownload(command: command, path: argument, listing: false)
        case "RETR":
            beginDownload(command: command, path: argument, listing: false, directFile: true)
        case "STOR":
            beginUpload(path: argument)
        case "SIZE":
            guard server.supports("SIZE") else {
                send("502 SIZE unsupported\r\n")
                return
            }
            if let size = server.reportedSize(of: argument) {
                send("213 \(size)\r\n")
            } else {
                send("550 File not found\r\n")
            }
        case "MLST":
            guard server.supports("MLST") else {
                send("502 MLST unsupported\r\n")
                return
            }
            if !server.reportsFacts(of: argument) {
                send("550 No such file or directory\r\n")
            } else if let file = server.file(at: argument) {
                send("250-Listing \(argument)\r\n type=file;size=\(file.count); \(argument)\r\n250 End\r\n")
            } else if server.isDirectory(argument) {
                send("250-Listing \(argument)\r\n \(server.mlstOmitsType ? "size=0" : "type=dir"); \(argument)\r\n250 End\r\n")
            } else {
                send("550 No such file or directory\r\n")
            }
        case "MKD":
            send(server.createDirectory(at: argument) ? "257 Directory created\r\n" : "550 Directory exists\r\n")
        case "DELE":
            send(server.removeFile(at: argument) ? "250 File deleted\r\n" : "550 File not found\r\n")
        case "RMD":
            send(server.removeDirectory(at: argument) ? "250 Directory removed\r\n" : "550 Directory not empty\r\n")
        case "RNFR":
            renameSource = argument
            send(server.file(at: argument) == nil && !server.isDirectory(argument)
                 ? "550 File not found\r\n" : "350 Ready for destination\r\n")
        case "RNTO":
            guard let renameSource, server.move(from: renameSource, to: argument) else {
                send("550 Rename failed\r\n")
                return
            }
            self.renameSource = nil
            send("250 Rename complete\r\n")
        case "ABOR":
            closePassiveListener()
            pendingDataConnection?.cancel()
            pendingDataConnection = nil
            send("226 Abort complete\r\n")
        case "QUIT":
            send("221 Goodbye\r\n")
            connection.cancel()
        default:
            send("502 Command unsupported\r\n")
        }
    }

    private func openPassiveListener(reply: @escaping (UInt16) -> Void) {
        closePassiveListener()
        do {
            let listener = try NWListener(using: .tcp, on: .any)
            passiveListener = listener
            listener.newConnectionHandler = { [weak self] dataConnection in
                guard let self else { return }
                dataConnection.start(queue: queue)
                if let waiter = dataConnectionWaiter {
                    dataConnectionWaiter = nil
                    waiter.resume(returning: dataConnection)
                } else {
                    pendingDataConnection = dataConnection
                }
            }
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                if case .ready = state, let port = listener.port?.rawValue {
                    reply(port)
                } else if case .failed = state {
                    self.send("425 Cannot open passive listener\r\n")
                }
            }
            listener.start(queue: queue)
        } catch {
            send("425 Cannot open passive listener\r\n")
        }
    }

    private func beginDownload(command: String, path: String, listing: Bool, directFile: Bool = false) {
        let data: Data
        if directFile {
            guard let file = server.file(at: path) else {
                send("550 File not found\r\n")
                closePassiveListener()
                return
            }
            data = file
        } else if listing || command == "LIST" {
            data = Data(server.listingRows(at: path.isEmpty ? "/" : path, machineReadable: listing).joined().utf8)
        } else {
            data = Data()
        }
        send("150 Opening data connection\r\n")
        Task { [weak self] in
            guard let self else { return }
            let dataConnection = await waitForDataConnection()
            if directFile { server.beforeFileData() }
            var offset = 0
            while offset < data.count {
                let count = min(server.isSlowTransfer() ? 4096 : 64 * 1024, data.count - offset)
                let chunk = data.subdata(in: offset..<(offset + count))
                await send(dataConnection, data: chunk)
                offset += count
                if server.isSlowTransfer() {
                    try? await Task.sleep(for: .milliseconds(2))
                }
            }
            dataConnection.cancel()
            closePassiveListener()
            send("226 Transfer complete\r\n")
        }
    }

    private func beginUpload(path: String) {
        send("150 Opening upload connection\r\n")
        Task { [weak self] in
            guard let self else { return }
            let dataConnection = await waitForDataConnection()
            let data = await receiveAll(from: dataConnection)
            server.storeFile(data, at: path)
            server.uploadFinished()
            closePassiveListener()
            send("226 Upload complete\r\n")
        }
    }

    private func waitForDataConnection() async -> NWConnection {
        await withCheckedContinuation { continuation in
            queue.async {
                if let pending = self.pendingDataConnection {
                    self.pendingDataConnection = nil
                    continuation.resume(returning: pending)
                } else {
                    self.dataConnectionWaiter = continuation
                }
            }
        }
    }

    private func receiveAll(from dataConnection: NWConnection) async -> Data {
        await withCheckedContinuation { continuation in
            var bytes = Data()
            func receiveNext() {
                dataConnection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, complete, error in
                    if let data { bytes.append(data) }
                    if complete || error != nil {
                        continuation.resume(returning: bytes)
                    } else {
                        receiveNext()
                    }
                }
            }
            receiveNext()
        }
    }

    private func send(_ connection: NWConnection, data: Data) async {
        await withCheckedContinuation { continuation in
            connection.send(content: data, completion: .contentProcessed { error in
                continuation.resume()
            })
        }
    }

    private func send(_ response: String) {
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in })
    }

    private func closePassiveListener() {
        pendingDataConnection?.cancel()
        pendingDataConnection = nil
        passiveListener?.cancel()
        passiveListener = nil
    }
}
