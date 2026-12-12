import CryptoKit
import Darwin
import Foundation
import XCTest
@testable import WscommanderCore

// The thirteenth review: the upload policy the user decided on, row by row, and the reviewed
// cases of the two reviews of 285ebde. What each test did before its fix is said at the test.
// The FTP rows of the policy are in TenthReviewCasesTests.swift, next to the FTP fixture.

/// Counts the SFTP requests a client sends, by type.
private final class Requests: @unchecked Sendable {
    static let open: UInt8 = 3, read: UInt8 = 5, remove: UInt8 = 13, rename: UInt8 = 18, extended: UInt8 = 200
    private let lock = NSLock()
    private var types: [UInt8] = []
    func note(_ type: UInt8) { lock.lock(); types.append(type); lock.unlock() }
    func count(_ type: UInt8) -> Int { lock.lock(); defer { lock.unlock() }; return types.filter { $0 == type }.count }
}

/// Holds a task so that a callback of its own work can cancel it.
private final class Cancelling: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?
    private var requested = false
    func set(_ task: Task<Void, Never>) {
        lock.lock()
        self.task = task
        let cancel = requested
        lock.unlock()
        if cancel { task.cancel() }
    }
    func cancel() {
        lock.lock()
        requested = true
        let task = task
        lock.unlock()
        task?.cancel()
    }
}

/// A server in memory. With `digests` it computes a digest of a file, like an SFTP server
/// with `check-file`; without, it is what OpenSSH's server is to a move. It records whether a
/// file was read back.
private actor MemoryServer: RemoteFileSystem {
    private(set) var files: [String: Data]
    private(set) var readBacks = 0
    private(set) var digestRequests = 0
    private let digests: Bool
    private let missingDigest: String?
    enum UploadInterruption { case fail, cancel, skip }
    private var interruption: UploadInterruption?
    func interruptFirstChild(_ value: UploadInterruption) { interruption = value }
    /// What the server reports in place of an uploaded file's content, to stand for a file
    /// another client put under the name.
    private let reporting: Data?

    init(files: [String: Data] = [:], digests: Bool, reporting: Data? = nil, missingDigest: String? = nil) {
        self.missingDigest = missingDigest
        self.files = files
        self.digests = digests
        self.reporting = reporting
    }

    func list(path: String) async throws -> [RemoteEntry] {
        files.keys.filter { ($0 as NSString).deletingLastPathComponent == path }.sorted().map {
            RemoteEntry(name: ($0 as NSString).lastPathComponent, isDirectory: false, isSymlink: false,
                        size: UInt64(files[$0]?.count ?? 0), modified: nil, permissions: nil)
        }
    }
    func download(from remotePath: String, to localURL: URL, conflict: RemoteConflictPolicy,
                  progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
        readBacks += 1
        guard let data = files[remotePath] else { throw RemoteFileSystemError.notFound(remotePath) }
        try data.write(to: localURL)
        return .completed
    }
    func upload(from localURL: URL, to remotePath: String, conflict: RemoteConflictPolicy,
                progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
        if remotePath == "/retained/a", let interruption {
            switch interruption {
            case .fail: throw RemoteFileSystemError.notFound(remotePath)
            case .cancel: throw CancellationError()
            case .skip: throw RemoteFileSystemError.conflict(remotePath)
            }
        }
        files[remotePath] = try Data(contentsOf: localURL)
        let bytes = UInt64(files[remotePath]!.count)
        progress(.init(path: remotePath, bytesTransferred: bytes, totalBytes: bytes))
        return .completed
    }
    func makeDirectory(path: String) async throws {}
    func delete(path: String, isDirectory: Bool) async throws { files[path] = nil }
    func rename(from sourcePath: String, to destinationPath: String) async throws {}
    func contentDigest(of path: String) async throws -> RemoteContentDigest? {
        digestRequests += 1
        guard digests, path != missingDigest, let data = reporting ?? files[path] else { return nil }
        return RemoteContentDigest(algorithm: .sha256, hexadecimal: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }
    func content(of path: String, equals localURL: URL) async throws -> Bool {
        readBacks += 1
        return try files[path] == Data(contentsOf: localURL)
    }
    func disconnect() async {}
}

final class ThirteenthReviewUploadPolicyTests: XCTestCase {
    private var root: URL!
    private let old = Data("OLD".utf8)
    private static let mebibyte = 1024 * 1024

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: "/tmp/wsc-r13-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDown() {
        guard root.path.hasPrefix("/tmp/wsc-r13-") else { return }
        try? FileManager.default.removeItem(at: root)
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

    private func staged(in served: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: served.path)) ?? []).filter { $0.hasPrefix(".ws-") }
    }

    private let profile = RemoteConnectionProfile(id: "r", host: "example.invalid", username: "u", protocolKind: .sftp)

    private func operations(_ server: MemoryServer) -> PaneFileOperations {
        PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in server }))
    }

    /// The system's `sftp-server` on `served`. As it is, it is what OpenSSH offers: the atomic
    /// `posix-rename@openssh.com`, and no digest of a file. `posixRename: false` hides the
    /// rename, and `digest: true` adds `check-file`.
    private func sftp(_ served: URL, posixRename: Bool = true, digest: Bool = false) throws -> (client: SFTPClient, requests: Requests, operations: PaneFileOperations) {
        let executable = URL(fileURLWithPath: "/usr/libexec/sftp-server")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: executable.path))
        let requests = Requests()
        let transport = FilteringTransport(base: SFTPProcessTransport(executableURL: executable, arguments: ["-d", served.path]),
                                           hidingPosixRename: !posixRename, offeringCheckFile: digest, onRequest: { requests.note($0) })
        let profile = RemoteConnectionProfile(id: "r", host: "127.0.0.1", username: "fixture", protocolKind: .sftp, initialPath: served.path)
        let client = SFTPClient(profile: profile, transport: transport)
        return (client, requests, PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in client })))
    }

    // MARK: A move to a server (the stub)

    func testAnalyticsCountsEveryUploadedArchiveChildOnceInEitherMoveOrder() async throws {
        let first = try file("first.txt", Data("one".utf8))
        let retained = try folder("retained")
        try Data("abcd".utf8).write(to: retained.appendingPathComponent("a"))
        try Data("efghij".utf8).write(to: retained.appendingPathComponent("b"))
        for order in [["first.txt", "retained"], ["retained", "first.txt"]] {
            let directory = try folder(UUID().uuidString)
            let archive = directory.appendingPathComponent("items.zip")
            _ = try ZipArchiveWriter.create(from: [first, retained], at: archive)
            let server = MemoryServer(digests: true, missingDigest: "/retained/a")
            let store = AnalyticsStore(url: directory.appendingPathComponent("analytics.json"))
            let queue = PaneOperationQueue(executor: operations(server), analytics: store)
            let sources = order.map { PaneEntryReference.archive(archiveURL: archive, path: $0) }
            let operation = PaneOperation.move(sources, to: .remote(profileID: "r", path: "/"))
            let id = await queue.enqueue(operation, id: UUID(), mayStart: { true })
            await queue.waitUntilFinished(id)
            let report = store.report(.all)
            XCTAssertEqual(report[.jobs], 1)
            XCTAssertEqual(report.routes["sftpWrite"]?.bytes, 13)
            XCTAssertEqual(report.operations["copy"]?.bytes, 10)
            XCTAssertEqual(report.operations["move"]?.bytes, 3)
            XCTAssertEqual(report[.agentCopyBytes], 10)
            XCTAssertEqual(report[.agentMoveBytes], 3)
        }
    }

    func testArchiveMoveExcludesStagingAndCountsRetainedPartialUploadsAsCopies() async throws {
        let first = try file("first.txt", Data("one".utf8))
        let retained = try folder("retained")
        try Data("abcd".utf8).write(to: retained.appendingPathComponent("a"))
        try Data("efghij".utf8).write(to: retained.appendingPathComponent("b"))
        for interruption in [MemoryServer.UploadInterruption.fail, .cancel, .skip] {
            let directory = try folder(UUID().uuidString)
            let archive = directory.appendingPathComponent("items.zip")
            _ = try ZipArchiveWriter.create(from: [first, retained], at: archive)
            let server = MemoryServer(files: ["/retained/a": old], digests: true)
            await server.interruptFirstChild(interruption)
            let store = AnalyticsStore(url: directory.appendingPathComponent("analytics.json"))
            let queue = PaneOperationQueue(executor: operations(server), analytics: store, resolveConflict: { _ in .skip })
            let sources = ["first.txt", "retained"].map { PaneEntryReference.archive(archiveURL: archive, path: $0) }
            let operation = PaneOperation.move(sources, to: .remote(profileID: "r", path: "/"))
            let id = await queue.enqueue(operation, id: UUID(), mayStart: { true })
            await queue.waitUntilFinished(id)
            let report = store.report(.all)
            let copied = interruption == .skip ? 6 : 0
            let snapshot = await queue.snapshot()
            XCTAssertEqual(snapshot.operations.first?.progress.completedBytes, Int64(3 + copied))
            XCTAssertEqual(report[.agentMoveBytes], 3)
            XCTAssertEqual(report[.agentCopyBytes], copied)
            XCTAssertEqual(report.operations["copy"]?.bytes ?? 0, Int64(copied))
            XCTAssertEqual(report.operations["move"]?.bytes, 3)
            XCTAssertEqual(report[.jobs], 1)
            let files = await server.files
            XCTAssertEqual(files["/retained/a"], old)
            XCTAssertEqual(files["/retained/b"]?.count ?? 0, copied)
        }
    }

    func testAnalyticsSplitMixedMoveByPublishedItemAndKeepOneJob() async throws {
        let first = try file("first.txt", Data("one".utf8))
        let second = try file("second.txt", Data("second".utf8))
        let server = MemoryServer(digests: true, missingDigest: "/second.txt")
        let store = AnalyticsStore(url: root.appendingPathComponent("analytics.json"))
        let queue = PaneOperationQueue(executor: operations(server), analytics: store)
        let operation = PaneOperation.move([.local(first), .local(second)], to: .remote(profileID: "r", path: "/"))
        let id = await queue.enqueue(operation, id: UUID(), mayStart: { true })
        await queue.waitUntilFinished(id)
        let report = store.report(.all)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
        XCTAssertEqual(report[.jobs], 1)
        XCTAssertEqual(report.throughput.count, 1)
        XCTAssertEqual(report.routes["sftpWrite"]?.bytes, 9)
        XCTAssertEqual(report.operations["copy"]?.items, 1)
        XCTAssertEqual(report.operations["move"]?.items, 1)
        XCTAssertEqual(report[.agentMoveBytes], 3)
        XCTAssertEqual(report[.agentCopyBytes], 6)
        XCTAssertEqual(report.operations["copy"]?.bytes, 6)
        XCTAssertEqual(report.operations["move"]?.bytes, 3)
    }

    /// **Move, no digest.** The move copies every item, keeps every source, and says so for
    /// each. Nothing is read back. Before the decision the sources were removed, on the
    /// strength of a read-back of the staged upload.
    func testAMoveToAServerWithoutADigestCopiesKeepsItsSourcesAndGoesOn() async throws {
        let first = try file("first.txt", Data("one".utf8)), second = try file("second.txt", Data("two".utf8))
        let server = MemoryServer(digests: false)

        let report = await operations(server).perform(.move([.local(first), .local(second)], to: .remote(profileID: "r", path: "/")))

        XCTAssertEqual(report.items.count, 2, "the move stopped at its first item: \(report.items)")
        for (item, name) in zip(report.items, ["first.txt", "second.txt"]) {
            guard case .copied(let sentence) = item.outcome else { XCTFail("\(item)"); continue }
            XCTAssertEqual(sentence, "“\(name)” was copied; its source was kept because the server cannot verify the upload.")
            XCTAssertEqual(item.destination, .remote(profileID: "r", path: "/\(name)"))
        }
        let files = await server.files, readBacks = await server.readBacks
        XCTAssertEqual(files, ["/first.txt": Data("one".utf8), "/second.txt": Data("two".utf8)])
        XCTAssertEqual(readBacks, 0, "the upload was read back")
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path), "the source of a move that only copied was removed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
        XCTAssertFalse(report.succeeded, "a move that kept its sources counts as a move")
    }

    /// The same through the automation API's types: the item is `copied`, with the sentence,
    /// and the operation is `completed`.
    func testAnAPIMoveToAServerWithoutADigestReportsCopied() async throws {
        let source = try file("api.txt", Data("api".utf8))
        let server = MemoryServer(digests: false)
        let authority = OperationAuthority(permissions: { AutomationPermissions(mutations: true, unattendedDestructive: false) })
        let operations = operations(server)

        let report = await OperationAuthority.$current.withValue(authority) {
            await operations.perform(.move([.local(source)], to: .remote(profileID: "r", path: "/")))
        }

        let wire = AutomationOperationReport.pane(report)
        XCTAssertEqual(wire.items.map(\.outcome), ["copied"], "\(report.items)")
        XCTAssertEqual(wire.items.first?.message, "“api.txt” was copied; its source was kept because the server cannot verify the upload.")
        XCTAssertEqual(wire.state, "completed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    /// **Move, digest.** The source goes on the server's digest of the published file, and
    /// nothing is read back.
    func testAMoveToAServerWithADigestRemovesItsSourceWithoutAReadBack() async throws {
        let source = try file("moved.txt", Data("content".utf8))
        let server = MemoryServer(digests: true)

        let report = await operations(server).perform(.move([.local(source)], to: .remote(profileID: "r", path: "/")))

        XCTAssertEqual(report.items.map(\.outcome), [.completed], "\(report.items)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        let files = await server.files, readBacks = await server.readBacks, digests = await server.digestRequests
        XCTAssertEqual(files, ["/moved.txt": Data("content".utf8)])
        XCTAssertEqual(readBacks, 0)
        XCTAssertEqual(digests, 1)
    }

    /// A digest that is not the source's keeps the source and fails the item: another file
    /// has the name.
    func testAMoveKeepsItsSourceWhenTheServersDigestIsNotTheSources() async throws {
        let source = try file("moved.txt", Data("content".utf8))
        let server = MemoryServer(digests: true, reporting: Data("ANOTHER CLIENT'S FILE".utf8))

        let report = await operations(server).perform(.move([.local(source)], to: .remote(profileID: "r", path: "/")))

        guard case .failed(let reason)? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
        XCTAssertTrue(reason.contains("was copied, but its source was kept"), reason)
        XCTAssertTrue(reason.contains("no longer have the same content"), reason)
        XCTAssertEqual(try Data(contentsOf: source), Data("content".utf8))
    }

    /// A copy asks for no digest and reads nothing back, on either server.
    func testACopyToAServerAsksForNothing() async throws {
        let source = try file("copied.txt", Data("content".utf8))
        for digests in [false, true] {
            let server = MemoryServer(digests: digests)
            let report = await operations(server).perform(.copy([.local(source)], to: .remote(profileID: "r", path: "/")))
            XCTAssertEqual(report.items.map(\.outcome), [.completed], "\(report.items)")
            let readBacks = await server.readBacks, asked = await server.digestRequests
            XCTAssertEqual(readBacks, 0)
            XCTAssertEqual(asked, 0)
        }
    }

    /// An archive entry that a move uploads is kept on a server without a digest, and removed
    /// on one with.
    func testAMoveOfAnArchiveEntryToAServerFollowsTheSameRule() async throws {
        for digests in [false, true] {
            let packed = try file("entry-\(digests).txt", Data("ENTRY".utf8))
            let archive = root.appendingPathComponent("archive-\(digests).zip")
            _ = try ZipArchiveWriter.create(from: [packed], at: archive)
            let server = MemoryServer(digests: digests)

            let report = await operations(server).perform(.move([.archive(archiveURL: archive, path: packed.lastPathComponent)],
                                                              to: .remote(profileID: "r", path: "/")))

            let files = await server.files, readBacks = await server.readBacks
            XCTAssertEqual(files, ["/\(packed.lastPathComponent)": Data("ENTRY".utf8)])
            XCTAssertEqual(readBacks, 0)
            let entries = try ZipArchive(url: archive).entries.map(\.path)
            if digests {
                XCTAssertEqual(report.items.map(\.outcome), [.completed], "\(report.items)")
                XCTAssertEqual(entries, [], "the entry of a verified move stayed")
            } else {
                guard case .copied(let sentence)? = report.items.first?.outcome else { XCTFail("\(report.items)"); continue }
                XCTAssertTrue(sentence.contains("cannot verify the upload"), sentence)
                XCTAssertEqual(entries, [packed.lastPathComponent], "the entry of a move that only copied was removed")
            }
        }
    }

    // MARK: OpenSSH's server: posix-rename, no digest

    /// **Non-replacing copy, no digest.** One open, the writes, one rename: nothing is read
    /// back. Before the decision every upload was read back in full (one more OPEN, and a
    /// READ for every 32 KiB).
    func testOpenSSHAnUploadToANewNameIsNotReadBack() async throws {
        let served = try folder("served"), content = Data(repeating: 0x41, count: Self.mebibyte)
        let local = try file("input", content)
        let (client, requests, _) = try sftp(served)

        let outcome = try await client.upload(from: local, to: served.appendingPathComponent("new.bin").path, conflict: .fail)
        await client.disconnect()

        XCTAssertEqual(outcome, .completed)
        XCTAssertEqual(try Data(contentsOf: served.appendingPathComponent("new.bin")), content)
        XCTAssertEqual(requests.count(Requests.read), 0, "the upload was read back")
        XCTAssertEqual(requests.count(Requests.open), 1, "the staged file was opened again")
        XCTAssertEqual(requests.count(Requests.rename), 1)
        XCTAssertEqual(staged(in: served), [])
    }

    /// **Replacing copy, no digest, `posix-rename`.** The staged file is read back and
    /// compared, and then takes the name in one request.
    func testOpenSSHAReplacingUploadIsReadBackAndRenamedInOneRequest() async throws {
        let served = try folder("served"), content = Data(repeating: 0x42, count: Self.mebibyte)
        let final = served.appendingPathComponent("final")
        try old.write(to: final)
        let local = try file("input", content)
        let (client, requests, _) = try sftp(served)

        let outcome = try await client.upload(from: local, to: final.path, conflict: .replace)
        await client.disconnect()

        XCTAssertEqual(outcome, .completed)
        XCTAssertEqual(try Data(contentsOf: final), content)
        XCTAssertGreaterThan(requests.count(Requests.read), 0, "the replacement was not read back")
        XCTAssertEqual(requests.count(Requests.rename), 0, "the old file was renamed aside")
        XCTAssertEqual(requests.count(Requests.extended), 1, "one posix-rename")
        XCTAssertEqual(staged(in: served), [])
    }

    /// **Replacing copy, no digest, no `posix-rename`.** Refused before anything is sent.
    func testAServerWithNeitherPosixRenameNorADigestGetsNoReplacingUpload() async throws {
        let served = try folder("served"), final = served.appendingPathComponent("final")
        try old.write(to: final)
        let local = try file("input", Data("NEW".utf8))
        let (client, requests, _) = try sftp(served, posixRename: false)

        var failure = ""
        do { _ = try await client.upload(from: local, to: final.path, conflict: .replace) } catch { failure = error.localizedDescription }
        await client.disconnect()

        XCTAssertTrue(failure.contains("cannot replace a file safely"), failure)
        XCTAssertEqual(try Data(contentsOf: final), old)
        XCTAssertEqual(requests.count(Requests.open), 0, "a staged file was created")
        XCTAssertEqual(staged(in: served), [])
    }

    /// **Move, no digest**, through the pane operations and the real client: copied, the
    /// source kept, nothing read back. Before the decision the move read every file back and
    /// removed its source.
    func testOpenSSHAMoveCopiesAndKeepsItsSource() async throws {
        let served = try folder("served"), content = Data(repeating: 0x43, count: Self.mebibyte)
        let source = try file("moved.bin", content)
        let (client, requests, operations) = try sftp(served)

        let report = await operations.perform(.move([.local(source)], to: .remote(profileID: "r", path: served.path)))
        await client.disconnect()

        guard case .copied(let sentence)? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
        XCTAssertEqual(sentence, "“moved.bin” was copied; its source was kept because the server cannot verify the upload.")
        XCTAssertEqual(try Data(contentsOf: served.appendingPathComponent("moved.bin")), content)
        XCTAssertEqual(try Data(contentsOf: source), content, "the source of a move that only copied was removed")
        XCTAssertEqual(requests.count(Requests.read), 0, "the upload was read back")
    }

    /// **Cleanup, no digest.** A cancelled upload's staged file is read back, found to be a
    /// beginning of the local file, and deleted.
    func testOpenSSHACancelledUploadIsReadBackAndDeleted() async throws {
        let served = try folder("served")
        let local = try file("input", Data(repeating: 0x44, count: 16 * Self.mebibyte))
        let (client, requests, _) = try sftp(served)
        let cancelling = Cancelling()

        let task = Task {
            _ = try? await client.upload(from: local, to: served.appendingPathComponent("new.bin").path, conflict: .fail) { progress in
                if progress.bytesTransferred >= UInt64(Self.mebibyte) { cancelling.cancel() }
            }
        }
        cancelling.set(task)
        await task.value
        await client.disconnect()

        XCTAssertFalse(FileManager.default.fileExists(atPath: served.appendingPathComponent("new.bin").path), "the upload was not interrupted")
        XCTAssertEqual(staged(in: served), [], "the staged upload stayed")
        XCTAssertGreaterThan(requests.count(Requests.read), 0, "the staged file was deleted without being compared")
        XCTAssertEqual(requests.count(Requests.remove), 1)
    }

    // MARK: A server with a digest (check-file)

    /// **Non-replacing and replacing copy, digest.** The staged file is compared by the
    /// server's digest, and nothing is read back, with and without `posix-rename`.
    func testADigestServerComparesByDigestAndReadsNothingBack() async throws {
        for posixRename in [true, false] {
            let served = try folder("served-\(posixRename)"), final = served.appendingPathComponent("final")
            let content = Data(repeating: 0x45, count: Self.mebibyte)
            let local = try file("input-\(posixRename)", content)
            let (client, requests, _) = try sftp(served, posixRename: posixRename, digest: true)

            let created = try await client.upload(from: local, to: served.appendingPathComponent("new.bin").path, conflict: .fail)
            XCTAssertEqual(created, .completed)
            XCTAssertEqual(try Data(contentsOf: served.appendingPathComponent("new.bin")), content)
            XCTAssertGreaterThanOrEqual(requests.count(Requests.extended), 1, "no digest was asked for")

            try old.write(to: final)
            let replaced = try await client.upload(from: local, to: final.path, conflict: .replace)
            await client.disconnect()

            XCTAssertEqual(replaced, .completed)
            XCTAssertEqual(try Data(contentsOf: final), content, "posix-rename: \(posixRename)")
            XCTAssertEqual(requests.count(Requests.read), 0, "posix-rename: \(posixRename): a file was read back")
            XCTAssertEqual(staged(in: served), [], "posix-rename: \(posixRename)")
        }
    }

    /// **Move, digest**, through the pane operations and the real client: the source goes,
    /// and nothing is read back.
    func testADigestServerMoveRemovesItsSourceWithoutAReadBack() async throws {
        let served = try folder("served"), content = Data(repeating: 0x46, count: Self.mebibyte)
        let source = try file("moved.bin", content)
        let (client, requests, operations) = try sftp(served, digest: true)

        let report = await operations.perform(.move([.local(source)], to: .remote(profileID: "r", path: served.path)))
        await client.disconnect()

        XCTAssertEqual(report.items.map(\.outcome), [.completed], "\(report.items)")
        XCTAssertEqual(try Data(contentsOf: served.appendingPathComponent("moved.bin")), content)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(requests.count(Requests.read), 0, "the upload was read back")
    }

    /// **Cleanup, digest.** A cancelled upload's staged file is a beginning of the local file:
    /// the server's digest of it is compared with the digest of the local file over that
    /// length, and the file is deleted. Before the fix an interrupted upload was read back
    /// also on a server that computes digests.
    func testADigestServerCleansUpAnInterruptedUploadByDigest() async throws {
        let served = try folder("served")
        let local = try file("input", Data((0..<(16 * Self.mebibyte)).map { UInt8(truncatingIfNeeded: $0 / 4099) }))
        let (client, requests, _) = try sftp(served, digest: true)
        let cancelling = Cancelling()

        let task = Task {
            _ = try? await client.upload(from: local, to: served.appendingPathComponent("new.bin").path, conflict: .fail) { progress in
                if progress.bytesTransferred >= UInt64(Self.mebibyte) { cancelling.cancel() }
            }
        }
        cancelling.set(task)
        await task.value
        await client.disconnect()

        XCTAssertFalse(FileManager.default.fileExists(atPath: served.appendingPathComponent("new.bin").path), "the upload was not interrupted")
        XCTAssertEqual(staged(in: served), [], "the staged upload stayed")
        XCTAssertEqual(requests.count(Requests.read), 0, "the interrupted upload was read back on a server that computes digests")
        XCTAssertGreaterThanOrEqual(requests.count(Requests.extended), 1, "no digest was asked for")
        XCTAssertEqual(requests.count(Requests.remove), 1)
    }

    /// The digest of a beginning: what the cleanup compares.
    func testADigestMatchesABeginningOfTheLocalFile() throws {
        let content = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let local = try file("input", content)
        func digest(_ data: Data) -> RemoteContentDigest {
            RemoteContentDigest(algorithm: .sha256, hexadecimal: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())!
        }
        XCTAssertTrue(try digest(content).matches(local))
        XCTAssertTrue(try digest(content.prefix(70_000)).matches(local, first: 70_000))
        XCTAssertTrue(try digest(Data()).matches(local, first: 0))
        XCTAssertFalse(try digest(content.prefix(70_000)).matches(local, first: 70_001))
        XCTAssertFalse(try digest(content).matches(local, first: 70_000))
        XCTAssertThrowsError(try digest(content).matches(local, first: 200_001), "the file is shorter than the length that was asked for")
    }
}

// MARK: - QA-A: the session of a Connect, and who moved the cursor

final class ThirteenthReviewSessionTests: XCTestCase {
    private actor Signal {
        private var fired = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        func wait() async {
            if fired { return }
            await withCheckedContinuation { waiters.append($0) }
        }
        func fire() {
            fired = true
            let waiting = waiters
            waiters = []
            waiting.forEach { $0.resume() }
        }
    }

    /// A server whose first listing can be held open, and then refuses the client or lets it in.
    private actor Server: RemoteFileSystem {
        let entered = Signal(), release = Signal()
        private let holdsListing: Bool, refuses: Bool
        private(set) var writes: [String] = []
        private(set) var closes = 0

        init(holdsListing: Bool, refuses: Bool) {
            self.holdsListing = holdsListing
            self.refuses = refuses
        }

        func list(path: String) async throws -> [RemoteEntry] {
            await entered.fire()
            if holdsListing { await release.wait() }
            if refuses { throw RemoteFileSystemError.authenticationFailed }
            return []
        }
        func makeDirectory(path: String) async throws { writes.append("mkdir \(path)") }
        func download(from remotePath: String, to localURL: URL, conflict: RemoteConflictPolicy,
                      progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome { .completed }
        func upload(from localURL: URL, to remotePath: String, conflict: RemoteConflictPolicy,
                    progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
            writes.append("upload \(remotePath)")
            return .completed
        }
        func delete(path: String, isDirectory: Bool) async throws { writes.append("delete \(path)") }
        func rename(from sourcePath: String, to destinationPath: String) async throws { writes.append("rename \(sourcePath)") }
        func disconnect() async { closes += 1 }
    }

    private let profile = RemoteConnectionProfile(id: "r13", host: "example.invalid", username: "fixture", protocolKind: .sftp)

    /// Runs an API client's `mkdir` on the profile through the queue, and returns its outcome.
    private func queuedMakeDirectory(_ registry: RemotePaneSessionRegistry, server: Server) async -> PaneOperationOutcome? {
        let provider = RemotePaneLocationProvider(profiles: [profile], sessions: registry) { _ in server }
        let queue = PaneOperationQueue(executor: PaneFileOperations(remote: provider))
        await queue.pause()
        let operation = PaneOperation.createDirectory(named: "queued-api-write", in: .remote(profileID: profile.id, path: "/"))
        let authority = OperationAuthority(permissions: { AutomationPermissions(mutations: true, unattendedDestructive: true) })
        let id = await queue.enqueue(operation, id: operation.id, mayStart: { true }, authority: authority)
        await queue.resume()
        await queue.waitUntilFinished(id)
        return await queue.snapshot().operations.first { $0.id == id }?.report?.items.first?.outcome
    }

    /// The reviewer's sequence (A1): Disconnect; a Connect whose first listing is held open;
    /// an API client's queued `mkdir` runs meanwhile; the Connect then fails. The session was
    /// published as connected when it was created, so the `mkdir` reached the server through
    /// a connection that never got in. Now the profile is "connecting" until the first listing
    /// has worked, and no lookup is given the session before that.
    func testAConnectThatHasNotGotInGivesAQueuedOperationNoSession() async throws {
        let registry = RemotePaneSessionRegistry()
        await registry.disconnect(profileID: profile.id)
        let server = Server(holdsListing: true, refuses: true), profile = profile
        let connect = Task { try await registry.connect(profileID: profile.id, profile: profile, factory: { _ in server }) }
        await server.entered.wait()

        let pending = await registry.state(profileID: profile.id)
        XCTAssertEqual(pending, .connecting, "a Connect whose first listing has not come back counts as connected")
        let outcome = await queuedMakeDirectory(registry, server: server)
        guard case .failed(let reason)? = outcome else { return XCTFail("the queued operation ran: \(String(describing: outcome))") }
        XCTAssertTrue(reason.contains("Remote location disconnected."), reason)
        var writes = await server.writes
        XCTAssertEqual(writes, [], "a queued operation changed the server before the Connect got in")

        await server.release.fire()
        let result = await connect.result
        XCTAssertThrowsError(try result.get())
        let state = await registry.state(profileID: profile.id), closes = await server.closes
        XCTAssertEqual(state, .failed(RemoteFileSystemError.authenticationFailed.localizedDescription))
        XCTAssertEqual(closes, 1, "the session of the failed Connect was not closed")
        let after = await queuedMakeDirectory(registry, server: server)
        guard case .failed? = after else { return XCTFail("\(String(describing: after))") }
        writes = await server.writes
        XCTAssertEqual(writes, [])
    }

    /// A Connect that gets in is the user's decision: operations run again, on its session.
    func testAConnectThatGotInLetsQueuedOperationsRun() async throws {
        let registry = RemotePaneSessionRegistry()
        await registry.disconnect(profileID: profile.id)
        let server = Server(holdsListing: false, refuses: false)
        try await registry.connect(profileID: profile.id, profile: profile, factory: { _ in server })

        let state = await registry.state(profileID: profile.id)
        XCTAssertEqual(state, .connected)
        let outcome = await queuedMakeDirectory(registry, server: server)
        XCTAssertEqual(outcome, .completed)
        let writes = await server.writes
        XCTAssertEqual(writes, ["mkdir /queued-api-write"])
    }

    /// The reviewer's sequence (A3): Connect A's listing is held open; Disconnect; Connect B
    /// gets in; A's listing fails. A's failure removed and closed whatever session the profile
    /// had by then, which was B's, and marked the profile failed. A Connect now closes only
    /// the session it made, and changes the profile's state only while it is the newest.
    func testAStaleConnectFailureLeavesANewerSessionAlone() async throws {
        let registry = RemotePaneSessionRegistry()
        let stale = Server(holdsListing: true, refuses: true), fresh = Server(holdsListing: false, refuses: false), profile = profile
        let staleConnect = Task { try await registry.connect(profileID: profile.id, profile: profile, factory: { _ in stale }) }
        await stale.entered.wait()
        await registry.disconnect(profileID: profile.id)
        try await registry.connect(profileID: profile.id, profile: profile, factory: { _ in fresh })
        var state = await registry.state(profileID: profile.id)
        XCTAssertEqual(state, .connected)

        await stale.release.fire()
        _ = await staleConnect.result

        state = await registry.state(profileID: profile.id)
        XCTAssertEqual(state, .connected, "a Connect that was overtaken changed the state of the newer one")
        let freshCloses = await fresh.closes, staleCloses = await stale.closes
        XCTAssertEqual(freshCloses, 0, "a Connect that was overtaken closed the newer session")
        XCTAssertEqual(staleCloses, 1, "the overtaken Connect left its own session open")
        let outcome = await queuedMakeDirectory(registry, server: fresh)
        XCTAssertEqual(outcome, .completed, "the newer session no longer serves operations")
        let staleWrites = await stale.writes
        XCTAssertEqual(staleWrites, [])
    }

    /// A Disconnect while a Connect is under way wins: the Connect's session is closed, and
    /// the profile stays disconnected also when that Connect's listing then succeeds.
    func testADisconnectOvertakesAConnectThatIsUnderWay() async throws {
        let registry = RemotePaneSessionRegistry()
        let server = Server(holdsListing: true, refuses: false), profile = profile
        let connect = Task { try await registry.connect(profileID: profile.id, profile: profile, factory: { _ in server }) }
        await server.entered.wait()
        await registry.disconnect(profileID: profile.id)
        await server.release.fire()
        let result = await connect.result

        XCTAssertThrowsError(try result.get())
        let state = await registry.state(profileID: profile.id), closes = await server.closes
        XCTAssertEqual(state, .disconnected)
        XCTAssertEqual(closes, 1)
        let outcome = await queuedMakeDirectory(registry, server: server)
        guard case .failed? = outcome else { return XCTFail("\(String(describing: outcome))") }
    }
}

/// A2: a preview the user opened does not follow a cursor an automation client moved. The
/// app's part (the Quick View pane) is in the `api` smoke; this is the rule it asks.
final class ThirteenthReviewPreviewProvenanceTests: XCTestCase {
    /// After a client moved the cursor the preview is paused, and it stays paused through
    /// changes that are nobody's, until the user moves the cursor.
    func testThePreviewIsPausedByAutomationUntilTheUserActs() {
        var provenance = PreviewProvenance()
        XCTAssertFalse(provenance.isPausedByAutomation)
        provenance.record(.ambient)
        XCTAssertFalse(provenance.isPausedByAutomation, "a folder that changed paused the preview")
        provenance.record(.automation)
        XCTAssertTrue(provenance.isPausedByAutomation, "the preview follows a cursor a client moved")
        provenance.record(.ambient)
        XCTAssertTrue(provenance.isPausedByAutomation, "a listing that arrived by itself resumed the preview")
        provenance.record(.user)
        XCTAssertFalse(provenance.isPausedByAutomation, "the user's own cursor move did not resume the preview")
    }

    /// Whose a change is: a client's turn, and what a client started earlier, count before
    /// the user's turn. A deferred step of a client's navigation is therefore not taken for
    /// the user's because a key was pressed meanwhile. A change that is nobody's is the
    /// client's while an operation it queued has not finished.
    func testADeferredStepCarriesTheOriginItWasStartedWith() {
        func resolve(automation: Bool = false, user: Bool = false, pending: PaneViewChangeOrigin? = nil, operation: Bool = false) -> PaneViewChangeOrigin {
            ViewChangeTurn.resolve(automationTurn: automation, userTurn: user, pending: pending, automationOperationUnfinished: operation)
        }
        XCTAssertEqual(resolve(), .ambient)
        XCTAssertEqual(resolve(user: true), .user)
        XCTAssertEqual(resolve(automation: true), .automation)
        XCTAssertEqual(resolve(automation: true, user: true), .automation)
        XCTAssertEqual(resolve(user: true, pending: .automation), .automation, "a key press made a client's pending navigation the user's")
        XCTAssertEqual(resolve(pending: .automation), .automation)
        XCTAssertEqual(resolve(pending: .user), .user)
        XCTAssertEqual(resolve(pending: .user, operation: true), .user)
        XCTAssertEqual(resolve(operation: true), .automation, "a listing while a client's operation changes files is nobody's")
        XCTAssertEqual(resolve(pending: .ambient), .ambient)
    }

    @MainActor
    func testBackgroundListingKeepsQuickViewPausedDuringUserInput() {
        var provenance = PreviewProvenance()
        provenance.record(.automation)

        ViewChangeTurn.user {
            provenance.record(ViewChangeTurn.origin(ofPendingWork: .ambient))
            XCTAssertTrue(provenance.isPausedByAutomation)

            provenance.record(ViewChangeTurn.origin())
            XCTAssertFalse(provenance.isPausedByAutomation)
        }
    }

    @MainActor
    func testATurnIsMarkedForWhatRunsInIt() {
        XCTAssertEqual(ViewChangeTurn.origin(), .ambient)
        ViewChangeTurn.automation {
            XCTAssertEqual(ViewChangeTurn.origin(), .automation)
            ViewChangeTurn.user { XCTAssertEqual(ViewChangeTurn.origin(), .automation, "a command a client ran counts as the user's") }
        }
        ViewChangeTurn.user { XCTAssertEqual(ViewChangeTurn.origin(), .user) }
        XCTAssertEqual(ViewChangeTurn.origin(), .ambient)
        XCTAssertEqual(ViewChangeTurn.origin(ofPendingWork: .automation), .automation)
    }

    /// The commands that open a preview stay refused for a client: only the user opens one.
    func testAClientStillCannotOpenAPreview() {
        for command in ["view.quickLook", "view.quickViewPane", "lister.modePreview", "lister.modeWeb"] {
            XCTAssertFalse(AutomationCommandPolicy.allowedCommands.contains(command), command)
        }
    }
}

// MARK: - QA-B: what an archive expands to

final class ThirteenthReviewArchiveBudgetTests: XCTestCase {
    private var root: URL!
    private static let mebibyte = 1024 * 1024

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: "/tmp/wsc-r13-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDown() {
        guard root.path.hasPrefix("/tmp/wsc-r13-") else { return }
        try? FileManager.default.removeItem(at: root)
    }

    private func run(_ executable: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw POSIXError(.EIO) }
    }

    private func reason(_ outcome: PaneOperationOutcome?) -> String {
        if case .failed(let reason)? = outcome { return reason }
        return ""
    }

    private func names(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    private func size(_ url: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.intValue ?? -1
    }

    /// As an automation API operation's task, with `budget` in place of the app's.
    private func automated<T>(_ budget: ExpansionBudget, _ work: () throws -> T) rethrows -> T {
        try ExpansionBudget.$replacement.withValue(budget) { try PathWritingTool.$startedByAutomation.withValue(true, operation: work) }
    }

    private let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: []))
    private let authority = OperationAuthority(permissions: { AutomationPermissions(mutations: true, unattendedDestructive: true) })

    /// As an automation API client's operation, with `budget` in place of the app's.
    private func perform(_ operation: PaneOperation, budget: ExpansionBudget) async -> PaneOperationReport {
        let operations = operations, authority = authority
        return await ExpansionBudget.$replacement.withValue(budget) {
            await OperationAuthority.$current.withValue(authority) { await operations.perform(operation) }
        }
    }

    /// A ZIP of one deflated entry, `zeros.bin`, of `mebibytes` of zeros: a few kilobytes.
    private func zeroZip(_ name: String, mebibytes: Int) throws -> URL {
        let packed = root.appendingPathComponent("packed-\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: packed, withIntermediateDirectories: true)
        let source = packed.appendingPathComponent("zeros.bin")
        try Data(repeating: 0, count: mebibytes * Self.mebibyte).write(to: source)
        let archive = root.appendingPathComponent(name)
        _ = try ZipArchiveWriter.create(from: [source], at: archive)
        try FileManager.default.removeItem(at: packed)
        return archive
    }

    // MARK: B1. ZIP

    /// The reviewer's case: an API client extracts a small ZIP that inflates to 6 MiB, with a
    /// budget that admits nothing (no room, no free space). The ZIP reader wrote every piece
    /// without asking, and the item completed. Now every piece is asked for before it is
    /// written: the item fails, nothing is written, and nothing stays held.
    func testB1AnAutomationExtractionOfAZipIsHeldToTheBudget() async throws {
        let archive = try zeroZip("bomb.zip", mebibytes: 6)
        XCTAssertLessThan(size(archive), Self.mebibyte)
        let destination = root.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let nothing = ExpansionBudget(limit: 0, reserve: .max, freeSpace: { _ in 0 })

        let report = await perform(.copy([.archive(archiveURL: archive, path: "")], to: .local(destination)), budget: nothing)

        XCTAssertTrue(reason(report.items.first?.outcome).contains("expands beyond the allowed size"), "\(report.items)")
        XCTAssertEqual(names(in: destination), [], "something was extracted, or the extraction's folder stayed")
        XCTAssertEqual(nothing.held, 0)

        // The limit, with room on the volume: 4 MiB do not hold 6.
        let small = ExpansionBudget(limit: UInt64(4 * Self.mebibyte), reserve: 0)
        let refused = await perform(.copy([.archive(archiveURL: archive, path: "")], to: .local(destination)), budget: small)
        XCTAssertTrue(reason(refused.items.first?.outcome).contains("expands beyond the allowed size"), "\(refused.items)")
        XCTAssertEqual(names(in: destination), [])
        XCTAssertEqual(small.held, 0)

        // A budget that has room extracts it, and gives everything back when the folder went.
        let roomy = ExpansionBudget(limit: UInt64(16 * Self.mebibyte), reserve: 0)
        let extracted = await perform(.copy([.archive(archiveURL: archive, path: "")], to: .local(destination)), budget: roomy)
        XCTAssertEqual(extracted.items.map(\.outcome), [.completed], "\(extracted.items)")
        XCTAssertEqual(size(destination.appendingPathComponent("zeros.bin")), 6 * Self.mebibyte)
        XCTAssertEqual(roomy.held, 0, "the extraction's data still counts after its folder was removed")
    }

    /// The reader itself: a piece that does not fit is not written, also where the volume
    /// would drop below its reserve, and a stored entry is asked for like a deflated one. An
    /// operation the user started is not asked.
    func testB1TheZipReaderAsksBeforeEveryPieceItWrites() throws {
        let deflated = try zeroZip("deflated.zip", mebibytes: 3)
        let packed = root.appendingPathComponent("stored-source", isDirectory: true)
        try FileManager.default.createDirectory(at: packed, withIntermediateDirectories: false)
        try Data(repeating: 7, count: 3 * Self.mebibyte).write(to: packed.appendingPathComponent("zeros.bin"))
        let stored = root.appendingPathComponent("stored.zip")
        _ = try ZipArchiveWriter.create(from: [packed.appendingPathComponent("zeros.bin")], at: stored, method: .store)

        for (label, archive) in [("deflated", deflated), ("stored", stored)] {
            let reader = try ZipArchive(url: archive)
            let limited = ExpansionBudget(limit: UInt64(Self.mebibyte), reserve: 0)
            let first = root.appendingPathComponent("\(label)-limited", isDirectory: true)
            XCTAssertThrowsError(try automated(limited) { try reader.extract(nil, to: first, conflict: .fail, progress: nil) }, label) {
                XCTAssertTrue($0 is ExpansionBudget.Exceeded, "\(label): \($0)")
            }
            XCTAssertLessThanOrEqual(size(first.appendingPathComponent("zeros.bin")), Self.mebibyte, "\(label): more than the budget was written")
            XCTAssertEqual(limited.held, 0, label)

            let reserve = UInt64(Self.mebibyte)
            let full = ExpansionBudget(limit: .max, reserve: reserve, freeSpace: { _ in reserve })
            let second = root.appendingPathComponent("\(label)-full", isDirectory: true)
            XCTAssertThrowsError(try automated(full) { try reader.extract(nil, to: second, conflict: .fail, progress: nil) }, label) {
                XCTAssertTrue($0 is ExpansionBudget.Exceeded, "\(label): \($0)")
            }
            XCTAssertLessThanOrEqual(size(second.appendingPathComponent("zeros.bin")), 0, "\(label): the reserve was written into")

            // The user's own extraction has no budget.
            let mine = root.appendingPathComponent("\(label)-mine", isDirectory: true)
            _ = try ExpansionBudget.$replacement.withValue(limited) { try reader.extract(nil, to: mine, conflict: .fail, progress: nil) }
            XCTAssertEqual(size(mine.appendingPathComponent("zeros.bin")), 3 * Self.mebibyte, label)
        }
    }

    /// The reviewer's second case: the central directory states a size of 1 byte for an entry
    /// that inflates to 6 MiB. The mismatch was noticed after all 6 MiB had been written. Now
    /// the piece that goes past the stated size is not written.
    func testB1AZipEntryThatHoldsMoreThanItStatesIsNotWrittenPastThat() throws {
        // Written by the system's zip, whose central directory has the classic 32-bit sizes.
        let packed = root.appendingPathComponent("packed-lying", isDirectory: true)
        try FileManager.default.createDirectory(at: packed, withIntermediateDirectories: false)
        try Data(repeating: 0, count: 6 * Self.mebibyte).write(to: packed.appendingPathComponent("zeros.bin"))
        let archive = root.appendingPathComponent("lying.zip")
        try run("/usr/bin/zip", ["-q", "-j", archive.path, packed.appendingPathComponent("zeros.bin").path])
        var bytes = try Data(contentsOf: archive)
        // The central directory's file header: signature, then the uncompressed size at offset 24.
        let header = try XCTUnwrap(bytes.range(of: Data([0x50, 0x4b, 0x01, 0x02])))
        bytes.replaceSubrange((header.lowerBound + 24)..<(header.lowerBound + 28), with: [1, 0, 0, 0])
        try bytes.write(to: archive)
        let reader = try ZipArchive(url: archive)
        XCTAssertEqual(reader.entries.map(\.uncompressedSize), [1])
        let written = Counter()
        let destination = root.appendingPathComponent("lying-out", isDirectory: true)

        XCTAssertThrowsError(try reader.extract(nil, to: destination, conflict: .fail, progress: { _, done, _ in written.raise(to: Int(done)) })) {
            XCTAssertTrue("\($0)".contains("uncompressed size mismatch"), "\($0)")
        }
        XCTAssertLessThanOrEqual(written.value, 1, "\(written.value) bytes were written for an entry of 1 byte")
        XCTAssertLessThanOrEqual(size(destination.appendingPathComponent("zeros.bin")), 1)
    }

    // MARK: B2. Compressed TAR

    /// A TAR with one entry of `mebibytes` of zeros, compressed with gzip.
    private func zeroTarGzip(_ name: String, mebibytes: Int) throws -> URL {
        let packed = root.appendingPathComponent("packed-\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: packed, withIntermediateDirectories: true)
        try Data(repeating: 0, count: mebibytes * Self.mebibyte).write(to: packed.appendingPathComponent("zeros.bin"))
        let archive = root.appendingPathComponent(name)
        try run("/usr/bin/tar", ["-czf", archive.path, "--disable-copyfile", "-C", packed.path, "zeros.bin"])
        try FileManager.default.removeItem(at: packed)
        return archive
    }

    /// The reviewer's case: a compressed TAR whose decompressed archive fits a budget of
    /// 7 MiB. The volume then has exactly its reserve left. Extracting the 6 MiB entry, a
    /// second copy of the data, succeeded, and the budget still showed only the decompressed
    /// archive. Now the entries are asked for as they are written: the extraction is refused,
    /// and with room it counts next to the decompressed archive until the reader goes.
    func testB2TheEntriesOfACompressedTarAreAskedForNextToItsDecompressedArchive() throws {
        let archive = try zeroTarGzip("six.tar.gz", mebibytes: 6)
        let reserve = UInt64(Self.mebibyte)
        let full = Flag()
        let budget = ExpansionBudget(limit: UInt64(7 * Self.mebibyte), reserve: reserve,
                                     freeSpace: { _ in full.isSet ? reserve : UInt64(100 * Self.mebibyte) })
        try automated(budget) {
            let reader = try CompressedTarReader(url: archive, format: .tarGzip)
            let decompressed = budget.held
            XCTAssertGreaterThanOrEqual(decompressed, UInt64(6 * Self.mebibyte))
            full.set()
            let destination = root.appendingPathComponent("reserve-out", isDirectory: true)
            XCTAssertThrowsError(try reader.extract(nil, to: destination, progress: nil), "the volume's reserve was written into") {
                XCTAssertTrue($0 is ExpansionBudget.Exceeded, "\($0)")
            }
            XCTAssertLessThanOrEqual(size(destination.appendingPathComponent("zeros.bin")), 0)
            XCTAssertEqual(budget.held, decompressed)
        }
        XCTAssertEqual(budget.held, 0)

        // With room on the volume, 7 MiB do not hold the archive twice.
        let tight = ExpansionBudget(limit: UInt64(7 * Self.mebibyte), reserve: 0)
        try automated(tight) {
            let reader = try CompressedTarReader(url: archive, format: .tarGzip)
            XCTAssertThrowsError(try reader.extract(nil, to: root.appendingPathComponent("tight-out", isDirectory: true), progress: nil)) {
                XCTAssertTrue($0 is ExpansionBudget.Exceeded, "\($0)")
            }
        }
        XCTAssertEqual(tight.held, 0)

        // 16 MiB do: both copies count while the reader lives.
        let roomy = ExpansionBudget(limit: UInt64(16 * Self.mebibyte), reserve: 0)
        try automated(roomy) {
            let reader = try CompressedTarReader(url: archive, format: .tarGzip)
            let decompressed = roomy.held
            let destination = root.appendingPathComponent("roomy-out", isDirectory: true)
            _ = try reader.extract(nil, to: destination, progress: nil)
            XCTAssertEqual(size(destination.appendingPathComponent("zeros.bin")), 6 * Self.mebibyte)
            XCTAssertEqual(roomy.held, decompressed + UInt64(6 * Self.mebibyte), "the extracted entries are not counted")
        }
        XCTAssertEqual(roomy.held, 0)
    }

    /// Through the operation: the extraction of a compressed TAR needs room for its data
    /// twice, fails without it, and gives everything back either way.
    func testB2AnAutomationExtractionOfACompressedTarCountsBothCopies() async throws {
        let archive = try zeroTarGzip("six.tar.gz", mebibytes: 6)
        let destination = root.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)

        let tight = ExpansionBudget(limit: UInt64(7 * Self.mebibyte), reserve: 0)
        let refused = await perform(.copy([.archive(archiveURL: archive, path: "")], to: .local(destination)), budget: tight)
        XCTAssertTrue(reason(refused.items.first?.outcome).contains("expands beyond the allowed size"), "\(refused.items)")
        XCTAssertEqual(names(in: destination), [])
        XCTAssertEqual(tight.held, 0)

        let roomy = ExpansionBudget(limit: UInt64(16 * Self.mebibyte), reserve: 0)
        let extracted = await perform(.copy([.archive(archiveURL: archive, path: "")], to: .local(destination)), budget: roomy)
        XCTAssertEqual(extracted.items.map(\.outcome), [.completed], "\(extracted.items)")
        XCTAssertEqual(size(destination.appendingPathComponent("zeros.bin")), 6 * Self.mebibyte)
        XCTAssertEqual(roomy.held, 0)
    }

    func testArchiveDeliveryWithoutCloningChecksTheDestinationReserve() async throws {
        let archive = try zeroZip("delivery.zip", mebibytes: 1)
        let destination = root.appendingPathComponent("delivery", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let operation = PaneOperation.copy([.archive(archiveURL: archive, path: "")], to: .local(destination))
            .withSettings(OperationSettings(cloneEnabled: false))
        let payloadSize = UInt64(Self.mebibyte)
        let reserve = payloadSize
        let limited = ExpansionBudget(limit: 3 * payloadSize, reserve: reserve, freeSpace: { descriptor in
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard fcntl(descriptor, F_GETPATH, &path) == 0 else { return nil }
            let inExtractionFolder = String(cString: path).contains("/.wscommander-extract-")
            return inExtractionFolder ? reserve + payloadSize : reserve
        })

        let refused = await perform(operation, budget: limited)
        XCTAssertTrue(reason(refused.items.first?.outcome).contains("expands beyond the allowed size"), "\(refused.items)")
        XCTAssertEqual(names(in: destination), [])
        XCTAssertEqual(limited.held, 0)

        let oneCopy = ExpansionBudget(limit: payloadSize, reserve: reserve, freeSpace: { _ in reserve + payloadSize })
        let overBudget = await perform(operation, budget: oneCopy)
        XCTAssertTrue(reason(overBudget.items.first?.outcome).contains("expands beyond the allowed size"), "\(overBudget.items)")
        XCTAssertEqual(names(in: destination), [])
        XCTAssertEqual(oneCopy.held, 0)

        let roomy = ExpansionBudget(limit: 3 * payloadSize, reserve: reserve, freeSpace: { _ in reserve + payloadSize })
        let delivered = await perform(operation, budget: roomy)
        XCTAssertEqual(delivered.items.map(\.outcome), [.completed], "\(delivered.items)")
        let target = destination.appendingPathComponent("zeros.bin")
        XCTAssertEqual(size(target), Self.mebibyte)
        XCTAssertEqual(roomy.held, 0)

        let previousContents = Data("existing file".utf8)
        try previousContents.write(to: target)
        let replacement = await perform(operation.withConflictPolicy(.overwrite), budget: limited)
        XCTAssertTrue(reason(replacement.items.first?.outcome).contains("expands beyond the allowed size"), "\(replacement.items)")
        XCTAssertEqual(try Data(contentsOf: target), previousContents)
        XCTAssertEqual(names(in: destination), ["zeros.bin"])
        XCTAssertEqual(limited.held, 0)
    }

    /// A plain TAR's entries are asked for as well, in an automation API operation.
    func testB2AnAutomationExtractionOfATarIsHeldToTheBudget() throws {
        let packed = root.appendingPathComponent("packed", isDirectory: true)
        try FileManager.default.createDirectory(at: packed, withIntermediateDirectories: false)
        try Data(repeating: 0, count: 3 * Self.mebibyte).write(to: packed.appendingPathComponent("zeros.bin"))
        let archive = root.appendingPathComponent("plain.tar")
        try run("/usr/bin/tar", ["-cf", archive.path, "--disable-copyfile", "-C", packed.path, "zeros.bin"])
        let reader = try TarArchive(url: archive)

        let limited = ExpansionBudget(limit: UInt64(Self.mebibyte), reserve: 0)
        let refused = root.appendingPathComponent("limited-out", isDirectory: true)
        XCTAssertThrowsError(try automated(limited) { try reader.extract(nil, to: refused, conflict: .fail, progress: nil) }) {
            XCTAssertTrue($0 is ExpansionBudget.Exceeded, "\($0)")
        }
        XCTAssertLessThanOrEqual(size(refused.appendingPathComponent("zeros.bin")), Self.mebibyte)
        XCTAssertEqual(limited.held, 0)

        let mine = root.appendingPathComponent("mine-out", isDirectory: true)
        _ = try ExpansionBudget.$replacement.withValue(limited) { try reader.extract(nil, to: mine, conflict: .fail, progress: nil) }
        XCTAssertEqual(size(mine.appendingPathComponent("zeros.bin")), 3 * Self.mebibyte)
    }

    /// Room that was read for one volume is not room on another: a lease that is asked for a
    /// file on a second volume reads that volume's free space. Before the fix the credit of
    /// the first reading (up to 16 MiB) was spent on whatever file came next.
    func testB2FreeSpaceIsReadForTheVolumeThatIsWrittenTo() throws {
        let here = open(root.path, O_RDONLY), elsewhere = open("/dev/null", O_RDONLY)
        defer { close(here); close(elsewhere) }
        var info = stat()
        XCTAssertEqual(fstat(elsewhere, &info), 0)
        let other = info.st_dev
        XCTAssertEqual(fstat(here, &info), 0)
        XCTAssertNotEqual(info.st_dev, other, "the two descriptors are on one volume")
        let budget = ExpansionBudget(limit: .max, reserve: 0, freeSpace: { descriptor in
            var info = stat()
            return fstat(descriptor, &info) == 0 && info.st_dev == other ? 0 : UInt64(100 * Self.mebibyte)
        })
        let lease = budget.lease(for: root.appendingPathComponent("archive"))

        try lease.admit(Self.mebibyte, into: here)
        XCTAssertThrowsError(try lease.admit(Self.mebibyte, into: elsewhere), "a full volume was written to on the first volume's room") {
            XCTAssertTrue($0 is ExpansionBudget.Exceeded, "\($0)")
        }
        try lease.admit(Self.mebibyte, into: here)
        XCTAssertEqual(budget.held, UInt64(2 * Self.mebibyte))
    }

    // MARK: B3. The index of a TAR

    private static func header(name: String, size: UInt64, type: UInt8 = 48) -> Data {
        var block = [UInt8](repeating: 0, count: 512)
        block.replaceSubrange(0..<min(100, name.utf8.count), with: Array(name.utf8.prefix(100)))
        func putOctal(_ value: UInt64, offset: Int, length: Int) {
            let digits = String(value, radix: 8)
            let text = String(repeating: "0", count: length - 1 - digits.count) + digits + "\0"
            block.replaceSubrange(offset..<(offset + length), with: Array(text.utf8))
        }
        putOctal(0o644, offset: 100, length: 8)
        putOctal(size, offset: 124, length: 12)
        putOctal(0, offset: 136, length: 12)
        block.replaceSubrange(148..<156, with: [UInt8](repeating: 32, count: 8))
        block[156] = type
        block.replaceSubrange(257..<263, with: Array("ustar\0".utf8))
        putOctal(block.reduce(0) { $0 + UInt64($1) }, offset: 148, length: 7)
        block[155] = 32
        return Data(block)
    }

    private static func padded(_ data: Data) -> Data { data + Data(repeating: 0, count: (512 - data.count % 512) % 512) }

    /// One PAX record, "<length> key=value\n", whose length counts itself.
    private static func paxRecord(_ key: String, _ value: String) -> Data {
        let body = " \(key)=\(value)\n"
        var length = body.utf8.count + 1
        while "\(length)".utf8.count + body.utf8.count != length { length = "\(length)".utf8.count + body.utf8.count }
        return Data("\(length)\(body)".utf8)
    }

    private func archive(_ name: String, _ blocks: [Data]) throws -> URL {
        let url = root.appendingPathComponent(name)
        try (blocks.reduce(Data(), +) + Data(repeating: 0, count: 1024)).write(to: url)
        return url
    }

    /// The reviewer's case: a global PAX header gives one `path` of 522,599 bytes, and 256
    /// empty entries follow. Every entry was given a copy of that path: a gzip of 4 KB made
    /// 134 MB of path text in the index, below every limit there was. A path no file can have
    /// is now refused where the record is read, before a copy of it is kept.
    func testB3APathNoFileCanHaveIsRefusedBeforeItIsKept() throws {
        let record = Self.paxRecord("path", String(repeating: "a", count: 522_599))
        XCTAssertLessThan(UInt64(record.count), TarArchive.paxHeaderLimit)
        var blocks = [Self.header(name: "pax_global_header", size: UInt64(record.count), type: 103), Self.padded(record)]
        blocks += (0..<256).map { Self.header(name: "entry-\($0)", size: 0) }
        let plain = try archive("globalpath.tar", blocks)
        let compressed = root.appendingPathComponent("globalpath.tar.gz")
        try run("/bin/sh", ["-c", "/usr/bin/gzip -c \"$1\" > \"$2\"", "sh", plain.path, compressed.path])
        XCTAssertLessThan(size(compressed), 16 * 1024, "the archive is not small")

        for (label, index) in [("plain", { _ = try TarArchive(url: plain) }),
                               ("compressed", { _ = try CompressedTarReader(url: compressed, format: .tarGzip) })] {
            let started = Date()
            XCTAssertThrowsError(try index(), label) { XCTAssertTrue("\($0)".contains("entry path is too long"), "\(label): \($0)") }
            XCTAssertLessThan(Date().timeIntervalSince(started), 2, "\(label): the index was built first")
        }

        // The limit itself, for a path from each of its sources.
        let longest = String(repeating: "d/", count: 2047) + "ab"
        XCTAssertEqual(longest.utf8.count, TarArchive.pathLimit)
        for (label, path, accepted) in [("at the limit", longest, true), ("one byte more", longest + "c", false)] {
            let local = Self.paxRecord("path", path)
            let pax = try archive("pax-\(accepted).tar", [Self.header(name: "PaxHeader", size: UInt64(local.count), type: 120), Self.padded(local),
                                                           Self.header(name: "short", size: 0)])
            let name = Data(path.utf8) + Data([0])
            let gnu = try archive("gnu-\(accepted).tar", [Self.header(name: "././@LongLink", size: UInt64(name.count), type: 76), Self.padded(name),
                                                           Self.header(name: "short", size: 0)])
            let link = Self.paxRecord("linkpath", path)
            let linked = try archive("link-\(accepted).tar", [Self.header(name: "PaxHeader", size: UInt64(link.count), type: 120), Self.padded(link),
                                                              Self.header(name: "link", size: 0, type: 50)])
            for (kind, url) in [("pax", pax), ("gnu", gnu), ("linkpath", linked)] {
                if accepted {
                    XCTAssertEqual(try TarArchive(url: url).entries.count, 1, "\(kind) \(label)")
                } else {
                    XCTAssertThrowsError(try TarArchive(url: url), "\(kind) \(label)") {
                        XCTAssertTrue("\($0)".contains("entry path is too long"), "\(kind) \(label): \($0)")
                    }
                }
            }
        }
        XCTAssertEqual(TarArchive.pathLimit, 4096)
    }

    /// What the index keeps of all paths together has a limit of its own: many entries with
    /// paths that each may be are refused once their text is more than the index may hold.
    func testB3TheNamesOfAnIndexHaveALimitTogether() throws {
        var blocks: [Data] = []
        for index in 0..<40 {
            let record = Self.paxRecord("path", String(repeating: "p", count: 3990) + "/\(index)")
            blocks += [Self.header(name: "PaxHeader", size: UInt64(record.count), type: 120), Self.padded(record),
                       Self.header(name: "short-\(index)", size: 0)]
        }
        let url = try archive("many.tar", blocks)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        XCTAssertThrowsError(try TarArchive(reading: handle, url: url, indexPathBytesLimit: 64 * 1024)) {
            XCTAssertTrue("\($0)".contains("the entry names are too long together"), "\($0)")
        }
        let indexed = try TarArchive(reading: handle, url: url, indexPathBytesLimit: 256 * 1024)
        XCTAssertEqual(indexed.entries.count, 40)
        XCTAssertEqual(try TarArchive(url: url).entries.count, 40)
        XCTAssertEqual(TarArchive.indexPathBytesLimit, 256 * 1024 * 1024)
        // A million entries of the longest name a folder takes fit.
        XCTAssertGreaterThanOrEqual(TarArchive.indexPathBytesLimit, CompressedTarReader.entryLimit * 255)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var maximum = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return maximum }
    func raise(to value: Int) { lock.lock(); maximum = max(maximum, value); lock.unlock() }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}
