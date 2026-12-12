import Darwin

import Foundation
import XCTest
@testable import WscommanderCore

final class SFTPClientTests: XCTestCase {
    func testSFTPProfileDefaultsToSSHPort() {
        let profile = RemoteConnectionProfile(host: "example.test", username: "user", protocolKind: .sftp)
        XCTAssertEqual(profile.port, 22)
    }
    func testSFTPProcessTransportAppliesReadTimeout() async throws {
        let executable = URL(fileURLWithPath: "/bin/sleep")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw XCTSkip("/bin/sleep is unavailable")
        }
        let transport = SFTPProcessTransport(executableURL: executable, arguments: ["5"], readTimeout: 1)
        try await transport.start()
        do {
            _ = try await transport.readPacket()
            XCTFail("A silent SFTP transport exceeded its configured read timeout.")
        } catch {
            XCTAssertTrue(error.localizedDescription.localizedCaseInsensitiveContains("timed out"))
        }
        await transport.close()
    }

    func testSFTPProcessTransportAppliesWriteTimeout() async throws {
        let executable = URL(fileURLWithPath: "/bin/sh")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw XCTSkip("/bin/sh is unavailable")
        }
        let transport = SFTPProcessTransport(executableURL: executable,
                                             arguments: ["-c", "/bin/sleep 3; /bin/cat >/dev/null"],
                                             writeTimeout: 1)
        try await transport.start()
        let startedAt = DispatchTime.now().uptimeNanoseconds
        do {
            try await transport.writePacket(Data(repeating: 0, count: 1_048_576))
            XCTFail("A stalled SFTP subprocess exceeded its configured write timeout.")
        } catch {
            XCTAssertTrue(error.localizedDescription.localizedCaseInsensitiveContains("timed out"))
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - startedAt) / 1_000_000_000
            XCTAssertLessThan(elapsed, 2.5)
        }
        await transport.close()
    }
    func testSFTPProcessTransportAllowsSlowButProgressingWrites() async throws {
        let transport = SFTPProcessTransport(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "while /bin/dd if=/dev/stdin of=/dev/null bs=4096 count=1 2>/dev/null; do /bin/sleep 0.1; done"],
            writeTimeout: 1
        )
        try await transport.start()
        do {
            try await transport.writePacket(Data(repeating: 0x53, count: 256 * 1024))
        } catch {
            await transport.close()
            throw error
        }
        await transport.close()
    }
    func testSFTPRenameDeleteAndListingUnderCPUContention() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let processCount = try cpuCount()
        let nullDescriptor = open("/dev/null", O_WRONLY)
        XCTAssertGreaterThanOrEqual(nullDescriptor, 0)
        defer { _ = close(nullDescriptor) }

        var loadGroups: [pid_t] = []
        defer {
            for processGroup in loadGroups {
                _ = ProcessGroupRunner.terminateAndWait(processGroup, gracePeriod: 0.1)
            }
        }
        for _ in 0..<processCount {
            let processGroup = try ProcessGroupRunner.spawnProcess(
                executable: "/usr/bin/yes",
                arguments: [],
                stdinDescriptor: nullDescriptor,
                stdoutDescriptor: nullDescriptor,
                stderrDescriptor: nullDescriptor,
                closeInChild: []
            )
            loadGroups.append(processGroup)
        }

        let transport = SFTPProcessTransport(
            executableURL: URL(fileURLWithPath: "/usr/libexec/sftp-server"),
            arguments: ["-d", root.path],
            writeTimeout: 1
        )
        let client = SFTPClient(profile: makeProfile(root: root), transport: transport)
        defer { Task { await client.disconnect() } }
        let source = root.appendingPathComponent("source.txt")
        try Data(repeating: 0x53, count: 2 * 1024 * 1024).write(to: source)
        for index in 0..<20 {
            let original = "source-\(index).txt"
            let renamed = "renamed-\(index).txt"
            _ = try await client.upload(from: source, to: original)
            try await client.rename(from: original, to: renamed)
            let entries = try await client.list(path: "")
            XCTAssertTrue(entries.contains { $0.name == renamed })
            try await client.delete(path: renamed, isDirectory: false)
            let remaining = try await client.list(path: "")
            XCTAssertFalse(remaining.contains { $0.name == renamed })
        }
        await client.disconnect()
    }

    private func cpuCount() throws -> Int {
        let result = try ProcessGroupRunner.runCaptured(
            executable: "/usr/sbin/sysctl",
            arguments: ["-n", "hw.ncpu"],
            outputLimit: 64
        )
        guard let count = Int(String(decoding: result.standardOutput, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)),
              count > 0 else {
            throw XCTSkip("Unable to determine the CPU count for the SFTP contention test.")
        }
        return count
    }

    func testListStatLstatAndRealPath() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("entry.txt")
        try Data("entry".utf8).write(to: file)
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let (client, _) = try makeClient(root: root)
        defer { Task { await client.disconnect() } }

        let entries = try await client.list(path: "")
        XCTAssertTrue(entries.contains { $0.name == "sub" && $0.isDirectory })
        XCTAssertTrue(entries.contains { $0.name == "link" && $0.isSymlink })
        let stat = try await client.stat(path: "sub/entry.txt")
        XCTAssertEqual(stat.size, 5)
        XCTAssertFalse(stat.isSymlink)
        let linkMetadata = try await client.lstat(path: "link")
        XCTAssertTrue(linkMetadata.isSymlink)
        let canonicalDirectory = try await client.realPath(path: "sub")
        XCTAssertEqual(URL(fileURLWithPath: canonicalDirectory).lastPathComponent, "sub")
    }

    func testRemoteEditChecksDestinationAgainAfterSendingBytes() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (client, _) = try makeClient(root: root)
        defer { Task { await client.disconnect() } }
        let before = root.appendingPathComponent("before")
        let destination = root.appendingPathComponent("document")
        let saved = root.appendingPathComponent("saved")
        try Data("original".utf8).write(to: before)
        try Data("original".utf8).write(to: destination)
        try Data("mine".utf8).write(to: saved)
        let other = Data("external".utf8)
        do {
            _ = try await RemoteEditUpload.$replacing.withValue(before) {
                try await client.upload(from: saved, to: destination.path, conflict: .replace) { _ in
                    try? other.write(to: destination)
                }
            }
            XCTFail("Published over a file changed while the upload was in flight")
        } catch { }
        XCTAssertEqual(try Data(contentsOf: destination), other)
    }

    func testRemoteEditRejectsChangeDuringStagedReadback() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let before = root.appendingPathComponent("before")
        let destination = root.appendingPathComponent("document")
        let saved = root.appendingPathComponent("saved")
        try Data("original".utf8).write(to: before)
        try Data("original".utf8).write(to: destination)
        try Data("mine".utf8).write(to: saved)
        let other = Data("external".utf8)
        let transport = EditTransport(base: try makeTransport(root: root)) { stage in
            try other.write(to: destination)
        }
        let client = SFTPClient(profile: makeProfile(root: root), transport: transport)
        defer { Task { await client.disconnect() } }
        do {
            _ = try await RemoteEditUpload.$replacing.withValue(before) {
                try await client.upload(from: saved, to: destination.path, conflict: .replace)
            }
            XCTFail("Published over a file changed during staged readback")
        } catch { }
        XCTAssertEqual(try Data(contentsOf: destination), other)
    }

    func testRemoteEditRefusesToSendBytesWithoutHandlePermissions() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("document")
        let saved = root.appendingPathComponent("saved")
        try Data("original".utf8).write(to: destination)
        try Data("mine".utf8).write(to: saved)
        let transport = EditTransport(base: try makeTransport(root: root), omitHandleAttributes: true) { _ in }
        let client = SFTPClient(profile: makeProfile(root: root), transport: transport)
        defer { Task { await client.disconnect() } }
        do {
            _ = try await RemoteEditUpload.$replacing.withValue(destination) {
                try await client.upload(from: saved, to: destination.path, conflict: .replace)
            }
            XCTFail("Unverified permissions accepted")
        } catch { }
        let sent = await transport.sentBytes
        XCTAssertFalse(sent)
        XCTAssertEqual(try Data(contentsOf: destination), Data("original".utf8))
    }

    func testRemoteEditStagesPrivatelyAndPreservesMode() async throws {
        for mode in [0o600, 0o755] {
            let root = try temporaryRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            let destination = root.appendingPathComponent("document")
            try Data("original".utf8).write(to: destination)
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: destination.path)
            let transport = EditTransport(base: try makeTransport(root: root)) { stage in
                let attributes = try FileManager.default.attributesOfItem(atPath: stage)
                XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
            }
            let profile = makeProfile(root: root)
            let client = SFTPClient(profile: profile, transport: transport)
            defer { Task { await client.disconnect() } }
            let provider = RemotePaneLocationProvider(profiles: [profile]) { _ in client }
            let location = PaneLocation.remote(profileID: profile.id, path: root.path)
            let listing = try await provider.list(location)
            let session = try await RemoteEditSession.open(XCTUnwrap(listing.entries.first), in: location,
                                                           provider: provider, root: root)
            defer { XCTAssertNil(session.cleanup()) }
            let upload = RemoteEditUpload(session: session, expected: session.version, bytes: Data("mine".utf8))
            let report = await PaneFileOperations(remote: provider).perform(upload.operation)
            XCTAssertFalse(report.succeeded)
            guard case .unconfirmed = upload.result, case .uploadUnconfirmed = report.items.first?.outcome else {
                return XCTFail("Readback without a server checksum cannot confirm the upload")
            }
            XCTAssertTrue(upload.needsLocalRecovery)
            let backup = try XCTUnwrap(upload.retainedBackup)
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: backup)), Data("original".utf8))
            let attributes = try FileManager.default.attributesOfItem(atPath: destination.path)
            XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, mode)
            XCTAssertEqual(try Data(contentsOf: destination), Data("mine".utf8))
            let checked = await transport.checked
            XCTAssertTrue(checked)
        }
    }

    func testPipelinedMultiChunkUploadAndDownloadAreByteIdentical() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = try makeTransport(root: root)
        let profile = makeProfile(root: root)
        let client = SFTPClient(profile: profile, transport: transport)
        defer { Task { await client.disconnect() } }

        let source = root.appendingPathComponent("local.bin")
        let bytes = Data((0..<(3 * 1024 * 1024)).map { UInt8($0 % 251) })
        try bytes.write(to: source)
        let upload = try await client.upload(from: source, to: "uploaded.bin")
        let replacementDestination = root.appendingPathComponent("replace-upload.bin")
        try Data("old remote content".utf8).write(to: replacementDestination)
        let replacedUpload = try await client.upload(
            from: source,
            to: "replace-upload.bin",
            conflict: .replace
        )
        XCTAssertEqual(replacedUpload, .completed)
        XCTAssertEqual(try Data(contentsOf: replacementDestination), bytes)
        XCTAssertEqual(upload, .completed)
        let remoteMetadata = try await client.stat(path: "uploaded.bin")
        XCTAssertEqual(remoteMetadata.size, UInt64(bytes.count))

        let destination = root.appendingPathComponent("downloaded.bin")
        let download = try await client.download(from: "uploaded.bin", to: destination)
        XCTAssertEqual(download, .completed)
        let downloadedBytes = try Data(contentsOf: destination)
        XCTAssertEqual(downloadedBytes, bytes)
        let existingDestination = root.appendingPathComponent("preserved.bin")
        try Data("keep".utf8).write(to: existingDestination)
        do {
            _ = try await client.download(from: "uploaded.bin", to: existingDestination)
            XCTFail("Expected the default SFTP download conflict.")
        } catch RemoteFileSystemError.conflict {
            let preservedBytes = try Data(contentsOf: existingDestination)
            XCTAssertEqual(preservedBytes, Data("keep".utf8))
        }
    }

    func testNoOverwriteRenameAndFileDirectoryOperations() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (client, _) = try makeClient(root: root)
        defer { Task { await client.disconnect() } }
        let source = root.appendingPathComponent("source.txt")
        try Data("source".utf8).write(to: source)
        let first = try await client.upload(from: source, to: "first.txt")
        XCTAssertEqual(first, .completed)
        do {
            _ = try await client.upload(from: source, to: "first.txt")
            XCTFail("Expected default SFTP upload conflict.")
        } catch RemoteFileSystemError.conflict {
            let existingBytes = try Data(contentsOf: root.appendingPathComponent("first.txt"))
            XCTAssertEqual(existingBytes, Data("source".utf8))
        }
        _ = try await client.upload(from: source, to: "existing.txt")
        do {
            try await client.rename(from: "first.txt", to: "existing.txt")
            XCTFail("Expected SFTP RENAME not to overwrite an existing file.")
        } catch RemoteFileSystemError.conflict {
            let firstBytes = try Data(contentsOf: root.appendingPathComponent("first.txt"))
            let existingBytes = try Data(contentsOf: root.appendingPathComponent("existing.txt"))
            XCTAssertEqual(firstBytes, Data("source".utf8))
            XCTAssertEqual(existingBytes, Data("source".utf8))
        }

        try await client.makeDirectory(path: "folder")
        try await client.rename(from: "first.txt", to: "folder/renamed.txt")
        let renamedBytes = try Data(contentsOf: root.appendingPathComponent("folder/renamed.txt"))
        XCTAssertEqual(renamedBytes, Data("source".utf8))
        try await client.delete(path: "folder/renamed.txt", isDirectory: false)
        try await client.delete(path: "folder", isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("folder").path))
    }

    func testNonexistentPathMapsToNotFound() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (client, _) = try makeClient(root: root)
        defer { Task { await client.disconnect() } }

        do {
            _ = try await client.stat(path: "missing.txt")
            XCTFail("Expected a missing SFTP path to fail.")
        } catch RemoteFileSystemError.notFound {
        }
    }

    func testCancellationClosesProcessAndRemovesPartialDownload() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("large.bin")
        try Data(repeating: 0x53, count: 16 * 1024 * 1024).write(to: source)
        let (client, transport) = try makeClient(root: root)
        let destination = root.appendingPathComponent("partial.bin")
        let original = Data("previous SFTP destination".utf8)
        try original.write(to: destination)
        let started = AsyncSignal()
        let release = DispatchSemaphore(value: 0)
        let transfer = Task {
            try await client.download(from: "large.bin", to: destination, conflict: .replace) { _ in
                Task { await started.signal() }
                release.wait()
            }
        }
        await started.wait()
        transfer.cancel()
        release.signal()
        do {
            _ = try await transfer.value
            XCTFail("Expected an SFTP transfer cancellation.")
        } catch is CancellationError {
            XCTAssertEqual(try Data(contentsOf: destination), original)
            let leftovers = try FileManager.default.contentsOfDirectory(atPath: root.path)
                .filter { $0.hasPrefix(".wscommander-download-") }
            XCTAssertTrue(leftovers.isEmpty)
            XCTAssertTrue(transport.isTerminated)
        }
    }
    func testCancelledUploadReplacementPreservesRemoteDestinationAndRemovesStage() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (client, _) = try makeClient(root: root)
        let source = root.appendingPathComponent("replacement-source.bin")
        try Data(repeating: 0x57, count: 16 * 1024 * 1024).write(to: source)
        let destination = root.appendingPathComponent("replace.bin")
        let original = Data("previous remote SFTP file".utf8)
        try original.write(to: destination)
        let started = AsyncSignal()
        let release = DispatchSemaphore(value: 0)
        let transfer = Task {
            try await client.upload(from: source, to: "replace.bin", conflict: .replace) { _ in
                Task { await started.signal() }
                release.wait()
            }
        }

        await started.wait()
        transfer.cancel()
        release.signal()
        do {
            _ = try await transfer.value
            XCTFail("Expected the SFTP upload to be cancelled.")
        } catch is CancellationError {
            XCTAssertEqual(try Data(contentsOf: destination), original)
            let leftovers = try FileManager.default.contentsOfDirectory(atPath: root.path)
                .filter { $0.hasPrefix(".ws-") }
            XCTAssertTrue(leftovers.isEmpty)
        }
        await client.disconnect()
    }


    func testSFTPServerExitMapsToConnectionLost() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (client, transport) = try makeClient(root: root)
        _ = try await client.stat(path: ".")
        await transport.close()
        do {
            _ = try await client.stat(path: ".")
            XCTFail("Expected a terminated sftp-server to be reported.")
        } catch RemoteFileSystemError.connectionLost {
        }
    }
    func testInjectedProcessSpawnerFailureReleasesAskpassAndTransport() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let posixError = NSError(domain: NSPOSIXErrorDomain, code: Int(EAGAIN),
                                 userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(EAGAIN))])
        let processError = NSError(domain: NSCocoaErrorDomain,
                                   code: CocoaError.Code.executableLoad.rawValue,
                                   userInfo: [NSUnderlyingErrorKey: posixError])
        let askpassPath = AskpassSocketPathProbe()
        let transport = SFTPProcessTransport(
            executableURL: URL(fileURLWithPath: "/usr/libexec/sftp-server"),
            arguments: ["BatchMode=no"],
            password: "injected-test-password",
            processSpawner: { _, _, _, _, _, _, environment in
                askpassPath.record(environment[SSHAskpassChannel.pathEnvironmentKey])
                throw processError
            }
        )
        let client = SFTPClient(profile: makeProfile(root: root), transport: transport)

        do {
            _ = try await client.stat(path: ".")
            XCTFail("Expected the injected SSH process launch failure to be reported.")
        } catch RemoteFileSystemError.processLaunchFailed(let reason) {
            XCTAssertTrue(reason.localizedCaseInsensitiveContains(posixError.localizedDescription), reason)
            XCTAssertTrue(reason.contains(String(EAGAIN)), reason)
        }
        XCTAssertTrue(transport.isTerminated, "A failed launch must release the SFTP transport.")
        guard let socketPath = askpassPath.value() else {
            await client.disconnect()
            XCTFail("The injected launcher did not receive the askpass socket path.")
            return
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: URL(fileURLWithPath: socketPath).deletingLastPathComponent().path))
        await client.disconnect()
    }


    func testPaneProviderAndQueueTransferThroughSFTPServer() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let remoteRoot = root.appendingPathComponent("remote", isDirectory: true)
        try FileManager.default.createDirectory(at: remoteRoot, withIntermediateDirectories: true)
        let profile = makeProfile(root: remoteRoot)
        let transport = try makeTransport(root: remoteRoot)
        let provider = RemotePaneLocationProvider(profiles: [profile]) { profile in
            SFTPClient(profile: profile, transport: transport)
        }
        let listing = try await provider.list(.remote(profileID: profile.id, path: profile.initialPath))
        XCTAssertTrue(listing.entries.isEmpty)
        XCTAssertEqual(listing.connectionState, .connected)
        let localSource = root.appendingPathComponent("upload.bin")
        let bytes = Data((0..<600_000).map { UInt8($0 % 251) })
        try bytes.write(to: localSource)
        let queue = FileOperationQueue(paneOperations: PaneFileOperations(remote: provider))
        let upload = PaneOperation.copy([.local(localSource)], to: .remote(profileID: profile.id, path: profile.initialPath))
            .withSettings(OperationSettings(verifyCopiesWithChecksum: true))
        let uploadID = await queue.enqueue(upload)
        await queue.waitUntilFinished(uploadID)
        let uploaded = await queue.paneSnapshot()?.operations.first { $0.id == uploadID }
        XCTAssertEqual(uploaded?.state, .completed)
        XCTAssertEqual(uploaded?.progress.totalBytes, Int64(bytes.count))
        XCTAssertEqual(uploaded?.progress.completedBytes, Int64(bytes.count))
        XCTAssertEqual(uploaded?.progress.bytesCopied, Int64(bytes.count))
        XCTAssertEqual(try Data(contentsOf: remoteRoot.appendingPathComponent("upload.bin")), bytes)

        let output = root.appendingPathComponent("download", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let download = PaneOperation.copy([.remote(profileID: profile.id, path: profile.initialPath + "/upload.bin")], to: .local(output))
            .withSettings(OperationSettings(verifyCopiesWithChecksum: true))
        let downloadID = await queue.enqueue(download)
        await queue.waitUntilFinished(downloadID)
        let downloadState = await queue.paneSnapshot()?.operations.first { $0.id == downloadID }?.state
        XCTAssertEqual(downloadState, .completed)
        XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent("upload.bin")), bytes)

        // A normal background transfer can use the current browse listing for files that
        // have yet to start, including a known empty file alongside the large one.
        try Data().write(to: remoteRoot.appendingPathComponent("empty"))
        let contents = try await provider.list(.remote(profileID: profile.id, path: profile.initialPath))
        let secondOutput = root.appendingPathComponent("second-download", isDirectory: true)
        try FileManager.default.createDirectory(at: secondOutput, withIntermediateDirectories: false)
        let samples = ByteProgressSamples()
        let report = await PaneFileOperations(remote: provider).perform(.copy(contents.entries.map(\.reference), to: .local(secondOutput)),
            progress: { samples.record($0) })
        XCTAssertEqual(report.items.map(\.outcome), [.completed, .completed])
        XCTAssertEqual(samples.values.first?.totalBytes, Int64(bytes.count))
        XCTAssertEqual(samples.values.last?.totalBytes, Int64(bytes.count))
        XCTAssertEqual(samples.values.last?.completedBytes, Int64(bytes.count))
        XCTAssertEqual(try Data(contentsOf: secondOutput.appendingPathComponent("empty")).count, 0)
        await provider.disconnect(profileID: profile.id)
    }

    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func makeProfile(root: URL) -> RemoteConnectionProfile {
        RemoteConnectionProfile(
            id: UUID().uuidString,
            host: "127.0.0.1",
            port: 22,
            username: "test-user",
            protocolKind: .sftp,
            initialPath: root.path
        )
    }

    private func makeTransport(root: URL) throws -> SFTPProcessTransport {
        let executable = URL(fileURLWithPath: "/usr/libexec/sftp-server")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw XCTSkip("/usr/libexec/sftp-server is unavailable")
        }
        return SFTPProcessTransport(executableURL: executable, arguments: ["-d", root.path])
    }

    private func makeClient(root: URL) throws -> (SFTPClient, SFTPProcessTransport) {
        let transport = try makeTransport(root: root)
        return (SFTPClient(profile: makeProfile(root: root), transport: transport), transport)
    }
}


/// Intercepts the first read OPEN of the file that the injected local server just staged.
private actor EditTransport: SFTPByteTransport {
    let base: SFTPProcessTransport
    let onRead: @Sendable (String) throws -> Void
    private var stage: String?
    private let omitHandleAttributes: Bool
    private var awaitingAttributes = false
    private(set) var sentBytes = false
    private(set) var checked = false
    nonisolated var stderrText: String { base.stderrText }

    init(base: SFTPProcessTransport, omitHandleAttributes: Bool = false,
         onRead: @escaping @Sendable (String) throws -> Void) {
        self.base = base
        self.omitHandleAttributes = omitHandleAttributes
        self.onRead = onRead
    }

    func start() async throws { try await base.start() }
    func close() async { await base.close() }
    func readPacket() async throws -> SFTPPacket {
        let answer = try await base.readPacket()
        if awaitingAttributes {
            awaitingAttributes = false
            return SFTPPacket(type: 105, id: answer.id, payload: Data(repeating: 0, count: 4))
        }
        return answer
    }
    func writePacket(_ packet: Data) async throws {
        if packet[4] == 8, omitHandleAttributes { awaitingAttributes = true }
        if packet[4] == 6 { sentBytes = true }
        if packet[4] == 3 {
            let length = packet[9..<13].reduce(0) { ($0 << 8) | Int($1) }
            let path = String(decoding: packet[13..<(13 + length)], as: UTF8.self)
            if packet[16 + length] & 2 != 0 { stage = path }
            else if path == stage, !checked {
                checked = true
                try onRead(path)
            }
        }
        try await base.writePacket(packet)
    }
}

private final class AskpassSocketPathProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var socketPath: String?

    func record(_ socketPath: String?) {
        lock.lock()
        self.socketPath = socketPath
        lock.unlock()
    }

    func value() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return socketPath
    }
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
