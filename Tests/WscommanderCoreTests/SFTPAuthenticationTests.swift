import Darwin
import Foundation
import XCTest
@testable import WscommanderCore

final class SFTPAuthenticationTests: XCTestCase {
    func testAskpassHelperRoundTripsPasswordOverOneShotSocketAndChecksPeerUID() throws {
        let channel = try SSHAskpassChannel(password: "s3cr3t")
        let server = expectation(description: "askpass server consumes one connection")
        DispatchQueue.global().async {
            defer { server.fulfill() }
            do { try channel.serveOnce() }
            catch { XCTFail("Askpass server rejected the current-user helper: \(error)") }
        }
        let environment = channel.environment.merging(["SSH_ASKPASS_REQUIRE": "force"]) { _, new in new }
        let response = try XCTUnwrap(SSHAskpassChannel.helperPassword(
            arguments: ["Wscommander", "Enter password:"], environment: environment, timeout: 2
        ))
        XCTAssertEqual(String(decoding: response, as: UTF8.self), "s3cr3t")
        wait(for: [server], timeout: 3)
    }

    func testAskpassRejectsNonceMismatch() throws {
        let channel = try SSHAskpassChannel(password: "not-returned")
        let server = expectation(description: "nonce mismatch rejected")
        DispatchQueue.global().async {
            defer { server.fulfill() }
            do {
                try channel.serveOnce()
                XCTFail("Askpass server accepted a mismatched nonce.")
            } catch {}
        }
        do {
            _ = try SSHAskpassChannel.helperPassword(
                arguments: ["Wscommander", SSHAskpassChannel.markerArgument],
                environment: [SSHAskpassChannel.pathEnvironmentKey: channel.socketPath,
                              SSHAskpassChannel.nonceEnvironmentKey: String(repeating: "x", count: channel.nonce.count)], timeout: 2
            )
            XCTFail("Askpass helper accepted a mismatched nonce.")
        } catch {}
        wait(for: [server], timeout: 3)
    }

    func testAskpassServerTimesOutWithoutAHelper() throws {
        let channel = try SSHAskpassChannel(password: "unused", timeout: 0.05)
        XCTAssertThrowsError(try channel.serveOnce())
    }

    func testSSHArgumentsSeparateAuthenticationModesAndNeverContainPassword() {
        let password = "private-password-123"
        let keyProfile = makeProfile(auth: .keyOrAgent)
        let passwordProfile = makeProfile(auth: .password)
        let keyArguments = SFTPClient.sshArguments(profile: keyProfile, connectSeconds: 12)
        let passwordArguments = SFTPClient.sshArguments(profile: passwordProfile, connectSeconds: 12)
        XCTAssertTrue(keyArguments.contains("BatchMode=yes"))
        XCTAssertTrue(keyArguments.contains("PreferredAuthentications=publickey"))
        XCTAssertTrue(passwordArguments.contains("BatchMode=no"))
        XCTAssertTrue(passwordArguments.contains("PreferredAuthentications=password"))
        XCTAssertTrue(passwordArguments.contains("StrictHostKeyChecking=yes"))
        XCTAssertTrue(passwordArguments.contains("UserKnownHostsFile=~/.ssh/known_hosts"))
        XCTAssertFalse((keyArguments + passwordArguments).contains(password))
    }

    func testKnownHostsAppendIsPrivateAtomicAndDeduplicated() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let record = SSHScannedHostKey(host: "example.test", port: 2222,
                                       line: "[example.test]:2222 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAItest", fingerprint: "SHA256:test")
        try SSHHostKeySupport.trust(record, homeDirectory: home)
        try SSHHostKeySupport.trust(record, homeDirectory: home)
        let directory = home.appendingPathComponent(".ssh", isDirectory: true)
        let knownHosts = directory.appendingPathComponent("known_hosts")
        XCTAssertEqual(try String(contentsOf: knownHosts, encoding: .utf8), record.line + "\n")
        var directoryInfo = stat()
        XCTAssertEqual(lstat(directory.path, &directoryInfo), 0)
        XCTAssertEqual(directoryInfo.st_mode & 0o777, 0o700)
        var fileInfo = stat()
        XCTAssertEqual(lstat(knownHosts.path, &fileInfo), 0)
        XCTAssertEqual(fileInfo.st_mode & 0o777, 0o600)
    }

    func testSSHFailureMappingDistinguishesAuthenticationUnknownAndChangedKeys() {
        XCTAssertEqual(SSHHostKeySupport.mapSSHFailure("Permission denied (publickey,password).", host: "srv", port: 22), .authenticationFailed)
        XCTAssertEqual(SSHHostKeySupport.mapSSHFailure("No ED25519 host key is known for srv and you have requested strict checking. Host key verification failed.", host: "srv", port: 22), .hostKeyConfirmationRequired(host: "srv", port: 22))
        guard case .hostKeyChanged? = SSHHostKeySupport.mapSSHFailure("@@@@@@@@ REMOTE HOST IDENTIFICATION HAS CHANGED!", host: "srv", port: 22) else {
            return XCTFail("Changed host keys must be refused without replacement.")
        }
    }

    func testFingerprintParserUsesOpenSSHKeygenFormat() throws {
        let keyLine = "[server.test]:2222 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
        let fingerprint = try SSHHostKeySupport.fingerprint(forKeyLine: keyLine)
        XCTAssertTrue(fingerprint.hasPrefix("SHA256:"))
    }

    func testOptInUnprivilegedSSHDIntegration() async throws {
        guard ProcessInfo.processInfo.environment["WSCOMMANDER_SSHD_INTEGRATION"] == "1" else {
            throw XCTSkip("Set WSCOMMANDER_SSHD_INTEGRATION=1 to run the local sshd integration test.")
        }
        guard FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd") else {
            throw XCTSkip("The OpenSSH daemon is not installed.")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let serverKey = root.appendingPathComponent("server-key")
        let clientKey = root.appendingPathComponent("client-key")
        for key in [serverKey, clientKey] {
            let result = try ProcessGroupRunner.runCaptured(executable: "/usr/bin/ssh-keygen",
                                                            arguments: ["-q", "-t", "ed25519", "-N", "", "-f", key.path],
                                                            timeout: 10)
            guard result.exitStatus == 0 else { throw XCTSkip("Could not generate temporary OpenSSH integration keys.") }
        }
        let authorizedKeys = root.appendingPathComponent("authorized_keys")
        try Data(contentsOf: URL(fileURLWithPath: clientKey.path + ".pub")).write(to: authorizedKeys)
        let port = try unusedLocalPort()
        let username = NSUserName()
        let config = root.appendingPathComponent("sshd_config")
        let knownHosts = root.appendingPathComponent("known_hosts")
        let configuration = """
        Port \(port)
        ListenAddress 127.0.0.1
        HostKey \(serverKey.path)
        PidFile \(root.appendingPathComponent("sshd.pid").path)
        AuthorizedKeysFile \(authorizedKeys.path)
        PasswordAuthentication no
        PubkeyAuthentication yes
        UsePAM no
        StrictModes no
        AllowUsers \(username)
        Subsystem sftp internal-sftp
        """
        try Data(configuration.utf8).write(to: config)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path)
        let server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/sbin/sshd")
        server.arguments = ["-D", "-e", "-f", config.path]
        server.standardOutput = FileHandle.nullDevice
        server.standardError = FileHandle.nullDevice
        do { try server.run() } catch { throw XCTSkip("The unprivileged sshd could not start: \(error.localizedDescription)") }
        defer {
            if server.isRunning { server.terminate(); server.waitUntilExit() }
        }
        guard waitForSSHListener(port: port, server: server) else {
            throw XCTSkip("The unprivileged sshd did not bind its loopback port.")
        }
        let scanned = try SSHHostKeySupport.scan(host: "127.0.0.1", port: port)
        try Data((scanned.line + "\n").utf8).write(to: knownHosts)
        var arguments = SFTPClient.sshArguments(
            profile: RemoteConnectionProfile(host: "127.0.0.1", port: port, username: username, protocolKind: .sftp),
            connectSeconds: 5,
            knownHostsURL: knownHosts
        )
        guard let hostIndex = arguments.firstIndex(of: "127.0.0.1") else {
            throw XCTSkip("Could not construct the local SSH command.")
        }
        arguments.insert(contentsOf: ["-o", "IdentitiesOnly=yes", "-i", clientKey.path], at: hostIndex)
        let profile = RemoteConnectionProfile(host: "127.0.0.1", port: port, username: username, protocolKind: .sftp)
        let transport = SFTPProcessTransport(executableURL: URL(fileURLWithPath: "/usr/bin/ssh"),
                                             arguments: arguments, readTimeout: 10, writeTimeout: 10,
                                             profileID: profile.id, credentials: TestCredentialStore())
        let client = SFTPClient(profile: profile, transport: transport)
        _ = try await client.list(path: "/")
        await client.disconnect()
    }

    private func unusedLocalPort() throws -> UInt16 {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw XCTSkip("Could not create a local socket.") }
        defer { _ = close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr = in_addr(s_addr: in_addr_t(INADDR_LOOPBACK).bigEndian)
        let bindResult = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bindResult == 0, listen(descriptor, 1) == 0 else { throw XCTSkip("Could not reserve a local port.") }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        guard nameResult == 0 else { throw XCTSkip("Could not determine an available local port.") }
        return UInt16(bigEndian: address.sin_port)
    }

    private func waitForSSHListener(port: UInt16, server: Process) -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, server.isRunning {
            let descriptor = socket(AF_INET, SOCK_STREAM, 0)
            if descriptor >= 0 {
                var address = sockaddr_in()
                address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                address.sin_family = sa_family_t(AF_INET)
                address.sin_port = port.bigEndian
                address.sin_addr = in_addr(s_addr: in_addr_t(INADDR_LOOPBACK).bigEndian)
                let result = withUnsafePointer(to: &address) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
                }
                _ = close(descriptor)
                if result == 0 { return true }
            }
            usleep(50_000)
        }
        return false
    }
    private func makeProfile(auth: SFTPAuthenticationMethod) -> RemoteConnectionProfile {
        RemoteConnectionProfile(host: "example.test", username: "tester", protocolKind: .sftp,
                                sftpAuthentication: auth)
    }
}

private struct TestCredentialStore: RemoteCredentialStore {
    func password(for profileID: String) async throws -> String? { nil }
    func setPassword(_ password: String, for profileID: String) async throws {}
    func removePassword(for profileID: String) async throws {}
}
