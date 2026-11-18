import CryptoKit
import Darwin
import Foundation
import XCTest
@testable import WscommanderCore

/// The reviewed cases of the ninth review, written against the API both commits have, so that
/// the same file can be run at 0a7378c (where each fails) and at the fixed commit.
final class NinthReviewCasesTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: "/tmp/wsc-r9-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDown() {
        guard root.path.hasPrefix("/tmp/wsc-r9-") else { return }
        try? FileManager.default.removeItem(at: root)
    }

    private func client(_ server: LoopbackFTPServer) -> (FTPClient, RemoteConnectionProfile) {
        let profile = RemoteConnectionProfile(id: "r", host: "127.0.0.1", port: server.port, username: "fake",
                                              tlsMode: RemoteTLSMode.none, allowsInsecureFTP: true)
        return (FTPClient(profile: profile, credentials: FixtureCredential()), profile)
    }

    private func input(_ text: String = "UPLOAD", named name: String = "input") throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    // MARK: 1. Cleanup removes only what the operation created

    /// A copy over an existing file, with cloning off. While the data is being copied, the
    /// staged file is renamed away and another file is put under its name; then the permission
    /// is turned off. The copy is not published, and its cleanup deleted the other file.
    func testItem1ALocalCleanupKeepsAFileThatTookTheStagedName() async throws {
        let source = root.appendingPathComponent("source"), target = root.appendingPathComponent("target")
        let saved = root.appendingPathComponent("saved-stage")
        try Data(repeating: 65, count: 4 * 1024 * 1024).write(to: source)
        try Data("KEEP TARGET".utf8).write(to: target)
        let allowed = Switch(), swapped = Names(), folder = root!
        let authority = OperationAuthority(permissions: { AutomationPermissions(mutations: allowed.isOn, unattendedDestructive: true) })
        let engine = LocalFileOperations().withSettings(OperationSettings(cloneEnabled: false))

        let report = await OperationAuthority.$current.withValue(authority) {
            await engine.perform(.copyItem(source: source, destination: target), resolveConflict: { _ in .replace }, progress: { progress in
                guard progress.bytesCopied > 0, swapped.all.isEmpty,
                      let stage = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?
                        .first(where: { $0.lastPathComponent.hasPrefix(".wscommander-replace-") }) else { return }
                swapped.append(stage.path)
                try? FileManager.default.moveItem(at: stage, to: saved)
                try? Data("IRREPLACEABLE NEW FILE".utf8).write(to: stage)
                allowed.turnOff()
            })
        }

        let stage = try XCTUnwrap(swapped.all.first, "the staged file was never seen: \(report.items)")
        XCTAssertEqual(try? String(contentsOfFile: stage, encoding: .utf8), "IRREPLACEABLE NEW FILE",
                       "the file that took the staged name was deleted: \(report.items)")
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "KEEP TARGET")
        guard case .failed(let reason)? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
        XCTAssertTrue(reason.contains("Stopped: permission revoked"), reason)
        XCTAssertTrue(reason.contains((stage as NSString).lastPathComponent), "the entry that stayed is not named: \(reason)")
    }

    /// An upload to an FTP server, told to replace. After its data has arrived, another client
    /// renames the staged upload away and puts its own file under that name; the publication is
    /// refused. The cleanup deleted the other client's file by its name.
    func testItem1AnFTPCleanupKeepsAFileThatTookTheStagedName() async throws {
        let server = try LoopbackFTPServer(files: ["/final": Data("OLD".utf8)], intercept: { server, command, argument in
            command == "RNFR" && argument == server.stagedPath ? "550 denied" : nil
        }, afterStore: { server, staged in
            server.rename(staged, to: "/saved-stage")
            server.store(Data("IRREPLACEABLE STAGE REPLACEMENT".utf8), at: staged)
        })
        defer { server.stop() }
        let (ftp, _) = client(server), local = try input()

        var failure = ""
        do { _ = try await ftp.upload(from: local, to: "/final", conflict: .replace) } catch { failure = error.localizedDescription }
        await ftp.disconnect()

        let staged = try XCTUnwrap(server.stagedPath, "\(server.commands)")
        XCTAssertEqual(server.files[staged], Data("IRREPLACEABLE STAGE REPLACEMENT".utf8),
                       "the file that took the staged name was deleted: \(server.commands)")
        XCTAssertEqual(server.files["/final"], Data("OLD".utf8))
        XCTAssertEqual(server.files["/saved-stage"], Data("UPLOAD".utf8))
        XCTAssertTrue(failure.contains(staged), "the entry that stayed is not named: \(failure)")
    }

    // MARK: 2. Putting a file back replaces nothing

    /// An upload to an FTP server whose `/final` exists. The server refuses to give the staged
    /// upload that name. When the old file has been set aside, another client creates a new
    /// `/final`. The rollback renamed the old file over it.
    func testItem2AnFTPRollbackDoesNotReplaceANewerDestination() async throws {
        let newer = Data("IRREPLACEABLE NEW DESTINATION".utf8)
        let server = try LoopbackFTPServer(files: ["/final": Data("OLD".utf8)], intercept: { server, command, argument in
            guard command == "RNTO", let source = server.renameSource else { return nil }
            if source == server.stagedPath { return "550 publication refused" }
            if source == "/final" {
                server.rename(source, to: argument)
                server.store(newer, at: "/final")
                return "250 renamed"
            }
            return nil
        })
        defer { server.stop() }
        let (ftp, _) = client(server), local = try input()

        var failure = ""
        do { _ = try await ftp.upload(from: local, to: "/final", conflict: .replace) } catch { failure = error.localizedDescription }
        await ftp.disconnect()

        XCTAssertEqual(server.files["/final"], newer, "the newer destination was replaced: \(server.commands)")
        let backups = server.files.filter { $0.value == Data("OLD".utf8) }.map(\.key)
        XCTAssertEqual(backups.count, 1, "the file that was set aside is gone: \(server.files.keys.sorted())")
        XCTAssertTrue(backups.allSatisfy { failure.contains($0) }, "the file that was set aside is not named: \(failure)")
    }

    // MARK: 3. An Overwrite nobody gave for the file is asked for again before each step that rests on it

    /// A copy to an FTP server through the pane operations, with the request's `overwrite`
    /// policy. "Allow destructive operations without confirmation" is turned off while the
    /// first RNFR after the transfer awaits its reply. The old file was replaced and deleted,
    /// and the user was not asked.
    func testItem3ARevokedOverwriteGrantDoesNotCompleteAnFTPReplacement() async throws {
        let allowed = Switch(), asked = Names()
        let server = try LoopbackFTPServer(files: ["/final": Data("OLD".utf8)], intercept: { server, command, _ in
            if command == "RNFR", server.stagedPath != nil { allowed.turnOff() }
            return nil
        })
        defer { server.stop() }
        let (ftp, profile) = client(server), local = try input(named: "final")
        let authority = OperationAuthority(permissions: { AutomationPermissions(mutations: true, unattendedDestructive: allowed.isOn) })
        let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in ftp }))
        let operation = PaneOperation.copy([.local(local)], to: .remote(profileID: "r", path: "/")).withConflictPolicy(.overwrite)

        let report = await OperationAuthority.$current.withValue(authority) {
            await operations.perform(operation, resolveConflict: { conflict in
                asked.append("\(conflict.destination)")
                return .skip
            })
        }
        await ftp.disconnect()

        let commands = server.commands, afterRevoke = commands.drop { !$0.hasPrefix("RNFR") }.dropFirst()
        XCTAssertFalse(allowed.isOn, "the switch was not turned off inside the publication: \(commands)")
        XCTAssertEqual(server.files["/final"], Data("OLD".utf8), "the file was replaced on a grant that was withdrawn: \(commands)")
        XCTAssertFalse(afterRevoke.contains { $0.hasPrefix("RNTO") }, "a rename followed the withdrawal: \(commands)")
        XCTAssertEqual(asked.all.count, 1, "the user was not asked about the file: \(report.items)")
        XCTAssertEqual(report.items.map(\.outcome), [PaneOperationOutcome.skipped], "\(report.items)")
    }

    // MARK: 4. The permission is asked directly before every command that changes the server

    /// "Allow file changes" is turned off while the reply to EPSV is awaited, which is after the
    /// upload's own check. STOR still created and wrote a staged file.
    func testItem4AnFTPUploadSendsNoSTOROnceThePermissionWentDuringPassiveSetup() async throws {
        let allowed = Switch()
        let server = try LoopbackFTPServer(files: ["/final": Data("OLD".utf8)], intercept: { _, command, _ in
            if command == "EPSV" { allowed.turnOff() }
            return nil
        })
        defer { server.stop() }
        let (ftp, _) = client(server), local = try input()
        let authority = OperationAuthority(permissions: { AutomationPermissions(mutations: allowed.isOn, unattendedDestructive: true) })
        authority.noteUnattendedAnswer(for: "/final")

        do {
            _ = try await OperationAuthority.$current.withValue(authority) { try await ftp.upload(from: local, to: "/final", conflict: .replace) }
            XCTFail("the upload was carried out after the permission was turned off")
        } catch {
            XCTAssertTrue(error is OperationAuthority.Revoked, "\(error)")
        }
        await ftp.disconnect()

        XCTAssertFalse(allowed.isOn)
        XCTAssertFalse(server.commands.contains { $0.hasPrefix("STOR") }, "STOR was sent: \(server.commands)")
        XCTAssertEqual(server.files, ["/final": Data("OLD".utf8)])
    }

    /// The server refuses the first exclusive OPEN of an upload's staged file, and the
    /// permission is turned off while that reply is awaited. The next name was tried, and the
    /// staged file created, without the permission.
    func testItem4AnSFTPUploadDoesNotTryTheNextStagedNameOnceThePermissionWent() async throws {
        let executable = URL(fileURLWithPath: "/usr/libexec/sftp-server")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: executable.path))
        let served = root.appendingPathComponent("served", isDirectory: true)
        try FileManager.default.createDirectory(at: served, withIntermediateDirectories: false)
        let local = try input(), allowed = Switch(), opens = Names()
        let transport = RefusingFirstOpenTransport(base: SFTPProcessTransport(executableURL: executable, arguments: ["-d", served.path]),
                                                   onOpen: { opens.append(allowed.isOn ? "allowed" : "revoked") },
                                                   onRefusal: { allowed.turnOff() })
        let profile = RemoteConnectionProfile(id: "r", host: "127.0.0.1", username: "fixture", protocolKind: .sftp, initialPath: served.path)
        let sftp = SFTPClient(profile: profile, transport: transport)
        let authority = OperationAuthority(permissions: { AutomationPermissions(mutations: allowed.isOn, unattendedDestructive: true) })

        do {
            _ = try await OperationAuthority.$current.withValue(authority) {
                try await sftp.upload(from: local, to: served.appendingPathComponent("final").path, conflict: .fail)
            }
            XCTFail("the upload was carried out after the permission was turned off")
        } catch {
            XCTAssertTrue(error is OperationAuthority.Revoked, "\(error)")
        }
        await sftp.disconnect()

        XCTAssertEqual(opens.all, ["allowed"], "an OPEN that creates a file was sent without the permission")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: served.path), [])
    }

    // MARK: 5. SHA-384 is asked for before the legacy digests

    /// A server that offers `HASH SHA-384;MD5`, and one that offers SHA-384 alone. MD5 was
    /// chosen from the first, and nothing from the second.
    func testItem5AnFTPServerThatOffersSHA384IsAskedForIt() async throws {
        let content = Data("UPLOAD".utf8), scratch = try input()
        for offered in ["SHA-384;MD5", "SHA-384"] {
            let chosen = Names()
            let server = try LoopbackFTPServer(files: ["/source": content], features: [" HASH \(offered)"], intercept: { _, command, argument in
                if command == "OPTS", argument.uppercased().hasPrefix("HASH ") {
                    chosen.append(String(argument.dropFirst(5)))
                    return "200 \(argument.dropFirst(5))"
                }
                guard command == "HASH", let name = chosen.all.last else { return nil }
                let algorithm: ChecksumAlgorithm = name == "SHA-384" ? .sha384 : .md5
                guard let digest = try? FileChecksums.digest(scratch, algorithm: algorithm) else { return "550 no digest" }
                return "213 \(name) 0-\(content.count - 1) \(digest) \(argument)"
            })
            defer { server.stop() }
            let (ftp, _) = client(server)

            let digest = try await ftp.contentDigest(of: "/source")
            await ftp.disconnect()

            XCTAssertEqual(chosen.all, ["SHA-384"], "offered \(offered): \(server.commands)")
            XCTAssertEqual(digest?.algorithm, .sha384, "offered \(offered)")
            XCTAssertEqual(digest?.hexadecimal, try FileChecksums.digest(scratch, algorithm: .sha384), "offered \(offered)")
        }
    }
}

private final class Switch: @unchecked Sendable {
    private let lock = NSLock()
    private var on = true
    var isOn: Bool { lock.lock(); defer { lock.unlock() }; return on }
    func turnOff() { lock.lock(); on = false; lock.unlock() }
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
/// command before it is answered and may answer it itself; `afterStore` runs when the data of
/// a STOR has arrived, before its 226. RNTO replaces an existing file, as common servers do.
private final class LoopbackFTPServer: @unchecked Sendable {
    typealias Intercept = @Sendable (_ server: LoopbackFTPServer, _ command: String, _ argument: String) -> String?

    let port: UInt16
    private let listener: Int32
    private let lock = NSLock()
    private var stored: [String: Data]
    private var received: [String] = []
    private var staged: String?
    private var renaming: String?
    private let features: [String]
    private let intercept: Intercept
    private let afterStore: @Sendable (LoopbackFTPServer, String) -> Void

    init(files: [String: Data], features: [String] = [], intercept: @escaping Intercept = { _, _, _ in nil },
         afterStore: @escaping @Sendable (LoopbackFTPServer, String) -> Void = { _, _ in }) throws {
        stored = files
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
                reply(answer)
                continue
            }
            switch command {
            case "USER": reply("331 password")
            case "PASS": reply("230 ok")
            case "FEAT": reply((["211-Features"] + features + ["211 End"]).joined(separator: "\r\n"))
            case "TYPE", "OPTS": reply("200 ok")
            case "MLST":
                if let file = files[argument] { reply("250-Listing\r\n type=file;size=\(file.count); \(argument)\r\n250 End") }
                else { reply("550 absent") }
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
            case "QUIT":
                reply("221 bye")
                return
            default: reply("502 unsupported")
            }
        }
    }
}

/// An SFTP transport that answers the first OPEN itself, with a failure, and tells when that
/// answer is read; everything else goes to the server.
private actor RefusingFirstOpenTransport: SFTPByteTransport {
    private let base: any SFTPByteTransport
    private let onOpen: @Sendable () -> Void
    private let onRefusal: @Sendable () -> Void
    private var refused = false
    private var pending: SFTPPacket?
    nonisolated var stderrText: String { "" }

    init(base: any SFTPByteTransport, onOpen: @escaping @Sendable () -> Void, onRefusal: @escaping @Sendable () -> Void) {
        self.base = base
        self.onOpen = onOpen
        self.onRefusal = onRefusal
    }

    func start() async throws { try await base.start() }
    func close() async { await base.close() }

    func writePacket(_ packet: Data) async throws {
        // length (4), type (1), request id (4). SSH_FXP_OPEN is 3; SSH_FXP_STATUS is 101, SSH_FX_FAILURE 4.
        if packet.count >= 9, packet[packet.startIndex + 4] == 3 {
            onOpen()
            if !refused {
                refused = true
                let id = packet[(packet.startIndex + 5)..<(packet.startIndex + 9)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                pending = SFTPPacket(type: 101, id: id, payload: Data([0, 0, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0]))
                return
            }
        }
        try await base.writePacket(packet)
    }

    func readPacket() async throws -> SFTPPacket {
        if let refusal = pending {
            pending = nil
            onRefusal()
            return refusal
        }
        return try await base.readPacket()
    }
}

/// What the fixes of the ninth review add beyond the reviewed cases; these use what only the
/// fixed commit has.
final class NinthReviewFollowUpTests: XCTestCase {
    private var root: URL!
    private let old = Data("OLD".utf8), upload = Data("UPLOAD".utf8)

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: "/tmp/wsc-r9-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDown() {
        guard root.path.hasPrefix("/tmp/wsc-r9-") else { return }
        try? FileManager.default.removeItem(at: root)
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private func file(_ name: String, _ data: Data) throws -> URL {
        let url = root.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func reason(_ outcome: PaneOperationOutcome?) -> String {
        if case .failed(let reason)? = outcome { return reason }
        return ""
    }

    private func ftp(_ server: LoopbackFTPServer) -> FTPClient {
        FTPClient(profile: RemoteConnectionProfile(id: "r", host: "127.0.0.1", port: server.port, username: "fake",
                                                   tlsMode: RemoteTLSMode.none, allowsInsecureFTP: true), credentials: FixtureCredential())
    }

    /// The first entry of `folder` whose name starts with `prefix`, renamed to `saved`, with
    /// `replacement` put under its name. Nil when there is none yet.
    private static func swap(in folder: URL, prefix: String, saved: URL, replacement: (URL) throws -> Void) -> String? {
        guard let staged = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?
            .first(where: { $0.lastPathComponent.hasPrefix(prefix) }),
              (try? FileManager.default.moveItem(at: staged, to: saved)) != nil, (try? replacement(staged)) != nil else { return nil }
        return staged.lastPathComponent
    }

    // MARK: Local: every staged entry is removed, and published, only while it is the one that was created

    /// The staged entry is swapped while the data is written, and nothing is revoked: what took
    /// the staged name is neither put in the destination's place nor removed.
    func testALocalReplacementDoesNotPublishOrRemoveWhatTookItsStagedName() async throws {
        let source = try file("source", Data(repeating: 65, count: 4 * 1024 * 1024)), target = try file("target", Data("KEEP TARGET".utf8))
        let swapped = Names(), folder = root!
        let report = await LocalFileOperations().withSettings(OperationSettings(cloneEnabled: false))
            .perform(.copyItem(source: source, destination: target), resolveConflict: { _ in .replace }, progress: { progress in
                guard progress.bytesCopied > 0, swapped.all.isEmpty,
                      let name = Self.swap(in: folder, prefix: ".wscommander-replace-", saved: folder.appendingPathComponent("saved"),
                                           replacement: { try Data("IRREPLACEABLE".utf8).write(to: $0) }) else { return }
                swapped.append(name)
            })

        let name = try XCTUnwrap(swapped.all.first, "\(report.items)")
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "KEEP TARGET", "\(report.items)")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8), "IRREPLACEABLE")
        guard case .failed(let reason)? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
        XCTAssertTrue(reason.contains(name), reason)
    }

    /// The same inside a folder that is merged: the clash's staged copy is swapped.
    func testAMergeDoesNotRemoveWhatTookAStagedChildsName() async throws {
        let from = try folder("from"), into = try folder("into"), merged = into.appendingPathComponent("from")
        try FileManager.default.createDirectory(at: merged, withIntermediateDirectories: false)
        try Data(repeating: 65, count: 4 * 1024 * 1024).write(to: from.appendingPathComponent("big"))
        try Data("KEEP".utf8).write(to: merged.appendingPathComponent("big"))
        let allowed = Switch(), swapped = Names()
        let authority = OperationAuthority(permissions: { AutomationPermissions(mutations: allowed.isOn, unattendedDestructive: true) })

        let report = await OperationAuthority.$current.withValue(authority) {
            await LocalFileOperations().withSettings(OperationSettings(cloneEnabled: false))
                .perform(.copy(sources: [from], destinationDirectory: into), resolveConflict: { _ in .replace }, progress: { progress in
                    guard progress.bytesCopied > 0, swapped.all.isEmpty,
                          let name = Self.swap(in: merged, prefix: ".wscommander-replace-", saved: merged.appendingPathComponent("saved"),
                                               replacement: { try Data("IRREPLACEABLE".utf8).write(to: $0) }) else { return }
                    swapped.append(name)
                    allowed.turnOff()
                })
        }

        let name = try XCTUnwrap(swapped.all.first, "\(report.items)")
        XCTAssertEqual(try String(contentsOf: merged.appendingPathComponent(name), encoding: .utf8), "IRREPLACEABLE", "\(report.items)")
        XCTAssertEqual(try String(contentsOf: merged.appendingPathComponent("big"), encoding: .utf8), "KEEP")
        XCTAssertTrue("\(report.items)".contains(name), "\(report.items)")
    }

    /// Pack onto a new name: the staged archive is swapped while it is written.
    func testPackDoesNotPublishOrRemoveWhatTookTheStagedArchivesName() async throws {
        let source = try file("payload.bin", Data((0..<(4 * 1024 * 1024)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 9) }))
        let out = try folder("out"), swapped = Names()
        let operation = PaneOperation.pack([.local(source)], named: "packed", into: .local(out))

        let report = await PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [])).perform(operation, progress: { progress in
            guard progress.bytesCopied > 0, swapped.all.isEmpty,
                  let name = Self.swap(in: out, prefix: ".wscommander-pack-", saved: out.appendingPathComponent("saved"),
                                       replacement: { try Data("IRREPLACEABLE".utf8).write(to: $0) }) else { return }
            swapped.append(name)
        })

        let name = try XCTUnwrap(swapped.all.first, "\(report.items)")
        XCTAssertEqual(try String(contentsOf: out.appendingPathComponent(name), encoding: .utf8), "IRREPLACEABLE", "\(report.items)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.appendingPathComponent("packed.zip").path), "\(report.items)")
        XCTAssertTrue(reason(report.items.first?.outcome).contains(name), "\(report.items)")
    }

    /// An extraction's staging folder is renamed away and another folder is put under its name.
    func testAnExtractionDoesNotRemoveAFolderThatTookItsStagingFoldersName() async throws {
        let payload = try file("payload.bin", Data(repeating: 65, count: 1_048_576)), archive = root.appendingPathComponent("a.zip")
        _ = try ZipArchiveWriter.create(from: [payload], at: archive)
        let out = try folder("out"), swapped = Names()

        let report = await PaneFileOperations(remote: RemotePaneLocationProvider(profiles: []))
            .perform(.copy([.archive(archiveURL: archive, path: "payload.bin")], to: .local(out)), progress: { _ in
                guard swapped.all.isEmpty,
                      let name = Self.swap(in: out, prefix: ".wscommander-extract-", saved: out.appendingPathComponent("saved"), replacement: {
                          try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: false)
                          try Data("IRREPLACEABLE".utf8).write(to: $0.appendingPathComponent("theirs"))
                      }) else { return }
                swapped.append(name)
            })

        let name = try XCTUnwrap(swapped.all.first, "\(report.items)")
        XCTAssertEqual(try String(contentsOf: out.appendingPathComponent(name).appendingPathComponent("theirs"), encoding: .utf8), "IRREPLACEABLE",
                       "\(report.items)")
        XCTAssertTrue(reason(report.items.first?.outcome).contains(name), "\(report.items)")
    }

    /// The staged file of a download is swapped while its data arrives: the client neither
    /// publishes nor removes what took its name.
    func testAnFTPDownloadDoesNotPublishOrRemoveWhatTookItsStagedName() async throws {
        let server = try LoopbackFTPServer(files: ["/source": Data(repeating: 65, count: 300_000)])
        defer { server.stop() }
        let client = ftp(server), out = try folder("out"), swapped = Names()

        var failure = ""
        do {
            _ = try await client.download(from: "/source", to: out.appendingPathComponent("source"), conflict: .fail) { _ in
                guard swapped.all.isEmpty,
                      let name = Self.swap(in: out, prefix: ".wscommander-download-", saved: out.appendingPathComponent("saved"),
                                           replacement: { try Data("IRREPLACEABLE".utf8).write(to: $0) }) else { return }
                swapped.append(name)
            }
        } catch { failure = error.localizedDescription }
        await client.disconnect()

        let name = try XCTUnwrap(swapped.all.first, failure)
        XCTAssertEqual(try String(contentsOf: out.appendingPathComponent(name), encoding: .utf8), "IRREPLACEABLE", failure)
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.appendingPathComponent("source").path))
        XCTAssertTrue(failure.contains(name), failure)
    }

    // MARK: FTP: a server that does not replace with RNTO

    /// RNTO refuses a name that is in use, so a replacing upload sets the old file aside.
    /// `reportsUnique`: MLST has a `unique` fact, here the content in hexadecimal.
    private func serverRefusingReplacement(reportsUnique: Bool, _ more: @escaping LoopbackFTPServer.Intercept = { _, _, _ in nil }) throws -> LoopbackFTPServer {
        try LoopbackFTPServer(files: ["/final": old], intercept: { server, command, argument in
            if let answer = more(server, command, argument) { return answer }
            if command == "RNTO", server.files[argument] != nil { return "550 name is in use" }
            if reportsUnique, command == "MLST", let file = server.files[argument] {
                return "250-Listing\r\n type=file;size=\(file.count);unique=\(file.map { String(format: "%02x", $0) }.joined()); \(argument)\r\n250 End"
            }
            return nil
        })
    }

    /// The old file is deleted under its backup name only while the server shows that the name
    /// still holds it: by its `unique` fact here. Without one it stays, and the error names it.
    func testAnFTPBackupIsDeletedOnlyWhileTheServerShowsItToBeTheFileThatWasSetAside() async throws {
        let local = try file("input", upload)
        for reportsUnique in [true, false] {
            let server = try serverRefusingReplacement(reportsUnique: reportsUnique)
            defer { server.stop() }
            let client = ftp(server)
            var failure = ""
            do { _ = try await client.upload(from: local, to: "/final", conflict: .replace) } catch { failure = error.localizedDescription }
            await client.disconnect()

            XCTAssertEqual(server.files["/final"], upload, "\(server.commands)")
            let backups = server.files.filter { $0.value == old }.map(\.key)
            if reportsUnique {
                XCTAssertEqual(failure, "", "\(server.commands)")
                XCTAssertEqual(server.files.count, 1, "\(server.files.keys.sorted())")
            } else {
                XCTAssertEqual(backups.count, 1, "the old file was deleted without proof: \(server.commands)")
                XCTAssertTrue(backups.allSatisfy { failure.contains($0) }, failure)
            }
        }
    }

    /// Another client renames the backup away and puts its own file under that name, after the
    /// staged upload was published: it is not deleted.
    func testAnFTPBackupNameThatHoldsAnotherFileIsNotDeleted() async throws {
        let local = try file("input", upload), theirs = Data("IRREPLACEABLE".utf8), old = old
        let server = try serverRefusingReplacement(reportsUnique: true) { server, command, argument in
            guard command == "RNTO", argument == "/final", server.files["/final"] == nil, let staged = server.renameSource else { return nil }
            server.rename(staged, to: "/final")
            if let backup = server.files.first(where: { $0.value == old })?.key {
                server.rename(backup, to: "/saved-old")
                server.store(theirs, at: backup)
            }
            return "250 renamed"
        }
        defer { server.stop() }
        let client = ftp(server)

        var failure = ""
        do { _ = try await client.upload(from: local, to: "/final", conflict: .replace) } catch { failure = error.localizedDescription }
        await client.disconnect()

        let kept = server.files.filter { $0.value == theirs }.map(\.key)
        XCTAssertEqual(kept.count, 1, "the other client's file was deleted: \(server.commands)")
        XCTAssertEqual(server.files["/final"], upload)
        XCTAssertEqual(server.files["/saved-old"], old)
        XCTAssertTrue(kept.allSatisfy { failure.contains($0) }, failure)
    }

    /// The Overwrite nobody gave for the file is asked for again before every command of the
    /// longer replacement: while the RNFR that sets the old file aside awaits its reply, and
    /// before the old file is deleted.
    func testAWithdrawnOverwriteStopsTheLongerFTPReplacementBeforeItsNextCommand() async throws {
        let local = try file("input", upload)
        // Withdrawn while RNFR /final awaits its reply: the old file is not renamed.
        var allowed = Switch()
        var server = try serverRefusingReplacement(reportsUnique: true) { [allowed] _, command, argument in
            if command == "RNFR", argument == "/final" { allowed.turnOff() }
            return nil
        }
        var client = ftp(server)
        var authority = OperationAuthority(permissions: { [allowed] in AutomationPermissions(mutations: true, unattendedDestructive: allowed.isOn) })
        authority.noteUnattendedAnswer(for: "/final")
        do {
            _ = try await OperationAuthority.$current.withValue(authority) { try await client.upload(from: local, to: "/final", conflict: .replace) }
            XCTFail("the replacement was carried out on an answer that was withdrawn")
        } catch {
            XCTAssertTrue(error is OperationAuthority.AnswerWithdrawn, "\(error)")
        }
        await client.disconnect()
        server.stop()
        XCTAssertFalse(allowed.isOn)
        XCTAssertEqual(server.files, ["/final": old], "\(server.commands)")
        XCTAssertFalse(server.commands.drop { $0 != "RNFR /final" }.contains { $0.hasPrefix("RNTO") }, "\(server.commands)")

        // Withdrawn while the RNTO that publishes awaits its reply: the old file is not deleted.
        allowed = Switch()
        server = try serverRefusingReplacement(reportsUnique: true) { [allowed] server, command, argument in
            if command == "RNTO", argument == "/final", server.files["/final"] == nil { allowed.turnOff() }
            return nil
        }
        client = ftp(server)
        authority = OperationAuthority(permissions: { [allowed] in AutomationPermissions(mutations: true, unattendedDestructive: allowed.isOn) })
        authority.noteUnattendedAnswer(for: "/final")
        var failure = ""
        do {
            _ = try await OperationAuthority.$current.withValue(authority) { try await client.upload(from: local, to: "/final", conflict: .replace) }
        } catch { failure = error.localizedDescription }
        await client.disconnect()
        server.stop()
        XCTAssertFalse(allowed.isOn)
        XCTAssertEqual(server.files["/final"], upload, "\(server.commands)")
        let backups = server.files.filter { $0.value == old }.map(\.key)
        XCTAssertEqual(backups.count, 1, "the old file was deleted on an answer that was withdrawn: \(server.commands)")
        XCTAssertTrue(backups.allSatisfy { failure.contains($0) }, failure)
        XCTAssertFalse(server.commands.contains { $0.hasPrefix("DELE") }, "\(server.commands)")
    }

    /// The staged upload cannot be published after the old file was set aside. The old file
    /// gets its name back when the server shows the name to be unused; on a server that cannot
    /// show it, the file stays under its backup name and the error names it. (The server
    /// identifies the backup as the file that was set aside, by its `unique` fact.)
    func testAnFTPRollbackNeedsProofThatTheNameIsUnused() async throws {
        let local = try file("input", upload)
        for provesNames in [true, false] {
            let server = try serverRefusingReplacement(reportsUnique: true) { server, command, _ in
                if command == "RNTO", server.renameSource == server.stagedPath { return "550 publication refused" }
                if !provesNames, command == "MLSD" { return "502 unsupported" }
                return nil
            }
            defer { server.stop() }
            let client = ftp(server)
            var failure = ""
            do { _ = try await client.upload(from: local, to: "/final", conflict: .replace) } catch { failure = error.localizedDescription }
            await client.disconnect()

            if provesNames {
                XCTAssertEqual(server.files, ["/final": old], "\(server.commands)")
            } else {
                XCTAssertNil(server.files["/final"], "the name was written without proof that it is unused: \(server.commands)")
                let backups = server.files.filter { $0.value == old }.map(\.key)
                XCTAssertEqual(backups.count, 1, "\(server.files.keys.sorted())")
                XCTAssertTrue(backups.allSatisfy { failure.contains($0) }, failure)
            }
        }
    }

    // MARK: SFTP

    private func sftp(_ served: URL, hidingPosixRename: Bool = false, offeringCheckFile: Bool = false,
                      onRequest: @escaping @Sendable (UInt8) -> Void = { _ in }) throws -> SFTPClient {
        let executable = URL(fileURLWithPath: "/usr/libexec/sftp-server")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: executable.path))
        let profile = RemoteConnectionProfile(id: "r", host: "127.0.0.1", username: "fixture", protocolKind: .sftp, initialPath: served.path)
        let transport = FilteringTransport(base: SFTPProcessTransport(executableURL: executable, arguments: ["-d", served.path]),
                                           hidingPosixRename: hidingPosixRename, offeringCheckFile: offeringCheckFile, onRequest: onRequest)
        return SFTPClient(profile: profile, transport: transport)
    }

    /// The staged upload is renamed away on the server and another file is put under its name
    /// while the data arrives; then the permission is turned off. The other file is not deleted.
    func testAnSFTPCleanupKeepsAFileThatTookTheStagedName() async throws {
        let served = try folder("served"), local = try file("big.bin", Data(repeating: 65, count: 2 * 1_048_576))
        let client = try sftp(served), allowed = Switch(), swapped = Names()
        let authority = OperationAuthority(permissions: { AutomationPermissions(mutations: allowed.isOn, unattendedDestructive: true) })

        var failure = ""
        do {
            _ = try await OperationAuthority.$current.withValue(authority) {
                try await client.upload(from: local, to: served.appendingPathComponent("final").path, conflict: .fail) { progress in
                    guard progress.bytesTransferred > 0, swapped.all.isEmpty,
                          let name = Self.swap(in: served, prefix: ".ws-", saved: served.appendingPathComponent("saved"),
                                               replacement: { try Data("IRREPLACEABLE".utf8).write(to: $0) }) else { return }
                    swapped.append(name)
                    allowed.turnOff()
                }
            }
        } catch { failure = error.localizedDescription }
        await client.disconnect()

        let name = try XCTUnwrap(swapped.all.first, failure)
        XCTAssertEqual(try String(contentsOf: served.appendingPathComponent(name), encoding: .utf8), "IRREPLACEABLE", failure)
        XCTAssertFalse(FileManager.default.fileExists(atPath: served.appendingPathComponent("final").path))
        XCTAssertTrue(failure.contains(name), failure)
    }

    /// A server without `posix-rename@openssh.com` and without a digest: the old file is set
    /// aside, the upload takes its name, and the old file stays under its backup name, because
    /// nothing shows that the name still holds it.
    func testAnSFTPBackupIsKeptWhereNothingShowsItToBeTheFileThatWasSetAside() async throws {
        let served = try folder("served"), local = try file("input", upload), final = served.appendingPathComponent("final")
        try old.write(to: final)
        let client = try sftp(served, hidingPosixRename: true)

        var failure = ""
        do { _ = try await client.upload(from: local, to: final.path, conflict: .replace) } catch { failure = error.localizedDescription }
        await client.disconnect()

        XCTAssertEqual(try Data(contentsOf: final), upload, failure)
        let others = try FileManager.default.contentsOfDirectory(atPath: served.path).filter { $0 != "final" }
        XCTAssertEqual(others.count, 1, "\(others)")
        XCTAssertEqual(try others.map { try Data(contentsOf: served.appendingPathComponent($0)) }, [old])
        XCTAssertTrue(others.allSatisfy { failure.contains($0) }, failure)
    }

    /// On a server without `posix-rename@openssh.com` the permission is turned off while the
    /// request that sets the old file aside awaits its reply: the upload is not published. The
    /// old file gets its name back where the server's digest shows that the backup name still
    /// holds it; on a server without a digest it stays under that name, and the error names it.
    func testAnSFTPReplacementThatIsStoppedGivesTheOldFileItsNameBack() async throws {
        for offeringCheckFile in [true, false] {
            let served = try folder("served-\(offeringCheckFile)"), final = served.appendingPathComponent("final")
            let local = root.appendingPathComponent("input")
            try upload.write(to: local)
            try old.write(to: final)
            let allowed = Switch()
            // SSH_FXP_RENAME is 18: the first one sets the old file aside.
            let client = try sftp(served, hidingPosixRename: true, offeringCheckFile: offeringCheckFile) { if $0 == 18 { allowed.turnOff() } }
            let authority = OperationAuthority(permissions: { AutomationPermissions(mutations: allowed.isOn, unattendedDestructive: true) })

            var failure = ""
            do {
                _ = try await OperationAuthority.$current.withValue(authority) { try await client.upload(from: local, to: final.path, conflict: .replace) }
                XCTFail("the upload was published after the permission was turned off")
            } catch {
                failure = error.localizedDescription
                if offeringCheckFile { XCTAssertTrue(error is OperationAuthority.Revoked, "\(error)") }
            }
            await client.disconnect()

            XCTAssertFalse(allowed.isOn)
            XCTAssertTrue(failure.contains("Stopped: permission revoked"), failure)
            let names = try FileManager.default.contentsOfDirectory(atPath: served.path)
            XCTAssertEqual(names.count, 1, "\(names)")
            XCTAssertEqual(try names.map { try Data(contentsOf: served.appendingPathComponent($0)) }, [old])
            if offeringCheckFile {
                XCTAssertEqual(names, ["final"])
            } else {
                XCTAssertTrue(names.allSatisfy { $0 != "final" && failure.contains($0) }, "\(names): \(failure)")
            }
        }
    }
}

/// Reports the type of every SFTP request before it is sent, and can take
/// `posix-rename@openssh.com` out of the server's VERSION packet. With `offeringCheckFile` the
/// VERSION packet names `check-file`, and this transport answers that request itself, with the
/// SHA-256 of the served file (a failure when there is none).
private final class FilteringTransport: SFTPByteTransport, @unchecked Sendable {
    private let base: any SFTPByteTransport
    private let hidingPosixRename: Bool
    private let offeringCheckFile: Bool
    private let onRequest: @Sendable (UInt8) -> Void
    private let lock = NSLock()
    private var answers: [SFTPPacket] = []
    var stderrText: String { base.stderrText }

    init(base: any SFTPByteTransport, hidingPosixRename: Bool, offeringCheckFile: Bool = false, onRequest: @escaping @Sendable (UInt8) -> Void) {
        self.base = base
        self.hidingPosixRename = hidingPosixRename
        self.offeringCheckFile = offeringCheckFile
        self.onRequest = onRequest
    }

    func start() async throws { try await base.start() }
    func close() async { await base.close() }

    private static func string(_ value: Data) -> Data {
        withUnsafeBytes(of: UInt32(value.count).bigEndian) { Data($0) } + value
    }

    func writePacket(_ packet: Data) async throws {
        // length (4), type (1), request id (4), then the request.
        if packet.count > 4 { onRequest(packet[packet.startIndex + 4]) }
        // SSH_FXP_EXTENDED is 200; its reply is 201, a failure is SSH_FXP_STATUS (101) with SSH_FX_FAILURE (4).
        if offeringCheckFile, packet.count > 13, packet[packet.startIndex + 4] == 200 {
            let bytes = Data(packet)
            func field(at offset: inout Int) -> Data {
                let length = bytes.subdata(in: offset..<(offset + 4)).reduce(0) { ($0 << 8) | Int($1) }
                defer { offset += 4 + length }
                return bytes.subdata(in: (offset + 4)..<(offset + 4 + length))
            }
            var offset = 9
            if String(decoding: field(at: &offset), as: UTF8.self) == "check-file-name" {
                let id = bytes.subdata(in: 5..<9).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                let path = String(decoding: field(at: &offset), as: UTF8.self)
                let answer: SFTPPacket
                if let content = try? Data(contentsOf: URL(fileURLWithPath: path)) {
                    answer = SFTPPacket(type: 201, id: id, payload: Self.string(Data("check-file".utf8)) + Self.string(Data("sha256".utf8))
                                        + Data(SHA256.hash(data: content)))
                } else {
                    answer = SFTPPacket(type: 101, id: id, payload: Data([0, 0, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0]))
                }
                lock.withLock { answers.append(answer) }
                return
            }
        }
        try await base.writePacket(packet)
    }

    func readPacket() async throws -> SFTPPacket {
        if let answer = lock.withLock({ answers.isEmpty ? nil : answers.removeFirst() }) { return answer }
        let packet = try await base.readPacket()
        // SSH_FXP_VERSION is 2. The name keeps its length, so the packet stays well-formed.
        guard packet.type == 2 else { return packet }
        var payload = packet.payload
        if hidingPosixRename, let name = payload.range(of: Data("posix-rename@openssh.com".utf8)) {
            payload.replaceSubrange(name, with: Data("posix-hidden@openssh.com".utf8))
        }
        if offeringCheckFile { payload += Self.string(Data("check-file".utf8)) + Self.string(Data("1".utf8)) }
        return SFTPPacket(type: packet.type, id: packet.id, payload: payload)
    }
}

/// The one helper every cleanup goes through.
final class StagedEntryTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: "/tmp/wsc-r9-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDown() {
        guard root.path.hasPrefix("/tmp/wsc-r9-") else { return }
        try? FileManager.default.removeItem(at: root)
    }

    func testAFileIsRemovedOnlyWhileItsNameHoldsTheFileThatWasCreated() throws {
        let staged = root.appendingPathComponent("staged")
        let (descriptor, created) = try StagedEntry.createFile(at: staged)
        close(descriptor)
        XCTAssertThrowsError(try StagedEntry.createFile(at: staged), "a staged file is created only under an unused name")

        // Nothing recorded: nothing is removed.
        XCTAssertEqual(StagedEntry.remove(staged, created: nil), StagedEntry.kept(at: staged.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged.path))

        // Another file under the name stays.
        try FileManager.default.moveItem(at: staged, to: root.appendingPathComponent("saved"))
        try Data("THEIRS".utf8).write(to: staged)
        XCTAssertEqual(StagedEntry.remove(staged, created: created), StagedEntry.kept(at: staged.path))
        XCTAssertEqual(try String(contentsOf: staged, encoding: .utf8), "THEIRS")

        // The file itself goes, and a name that holds nothing is nothing to report.
        try FileManager.default.removeItem(at: staged)
        try FileManager.default.moveItem(at: root.appendingPathComponent("saved"), to: staged)
        XCTAssertNil(StagedEntry.remove(staged, created: created))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))
        XCTAssertNil(StagedEntry.remove(staged, created: created))
    }

    func testAFolderIsEmptiedThroughItselfAndALinkInItIsNotFollowed() throws {
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
        try Data("KEEP".utf8).write(to: outside.appendingPathComponent("kept"))
        let staged = root.appendingPathComponent("staging", isDirectory: true)
        let folder = try StagedEntry.createFolder(at: staged)
        // What the operation puts into its folder is recorded as it is created.
        try folder.createFolders(to: staged.appendingPathComponent("a/b"))
        close(try folder.createFile(at: staged.appendingPathComponent("a/b/file")).descriptor)
        try folder.copy(outside, to: staged.appendingPathComponent("a/copy"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: outside)
        try folder.copy(root.appendingPathComponent("link"), to: staged.appendingPathComponent("a/link"))

        // A folder that took the name stays, with what is in it.
        let saved = root.appendingPathComponent("saved", isDirectory: true)
        try FileManager.default.moveItem(at: staged, to: saved)
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: false)
        try Data("THEIRS".utf8).write(to: staged.appendingPathComponent("theirs"))
        XCTAssertEqual(folder.remove(), StagedEntry.kept(at: staged.path))
        XCTAssertEqual(try String(contentsOf: staged.appendingPathComponent("theirs"), encoding: .utf8), "THEIRS")

        try FileManager.default.removeItem(at: staged)
        try FileManager.default.moveItem(at: saved, to: staged)
        XCTAssertNil(folder.remove())
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))
        XCTAssertEqual(try String(contentsOf: outside.appendingPathComponent("kept"), encoding: .utf8), "KEEP")
    }

    func testAWorkshopHandsItsOutputOverWithoutReplacingAnything() throws {
        let staged = root.appendingPathComponent(".staged")
        var work = try StagedEntry.Workshop(for: staged)
        try work.work.recording { try Self.write("OUTPUT", to: work.output) }
        let file = try work.deliver()
        XCTAssertEqual(StagedEntry.identity(at: staged), file)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [".staged"])

        // The staged name is taken: nothing is replaced, and nothing of the workshop stays.
        work = try StagedEntry.Workshop(for: staged)
        try work.work.recording { try Self.write("SECOND", to: work.output) }
        XCTAssertThrowsError(try work.deliver())
        XCTAssertEqual(try String(contentsOf: staged, encoding: .utf8), "OUTPUT")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [".staged"])
    }

    /// Creates a file the way the operation's own code does: under an unused name, through a
    /// descriptor, recorded in the work folder that is recording.
    private static func write(_ text: String, to url: URL) throws {
        let descriptor = try StagedEntry.createFile(at: url).descriptor
        defer { close(descriptor) }
        let bytes = Array(text.utf8)
        guard Darwin.write(descriptor, bytes, bytes.count) == bytes.count else { throw POSIXError(.EIO) }
    }
}
