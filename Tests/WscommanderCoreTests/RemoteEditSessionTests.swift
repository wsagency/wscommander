import CryptoKit
import Foundation
import XCTest
@testable import WscommanderCore

final class RemoteEditSessionTests: XCTestCase {
    private let profile = RemoteConnectionProfile(id: "edit", host: "fixture.invalid", username: "test", protocolKind: .sftp)
    private let location = PaneLocation.remote(profileID: "edit", path: "/docs")
    private let fs = EditFileSystem()
    private lazy var provider = RemotePaneLocationProvider(profiles: [profile]) { [fs] _ in fs }
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func open() async throws -> RemoteEditSession {
        let listing = try await provider.list(location)
        return try await RemoteEditSession.open(XCTUnwrap(listing.entries.first), in: location, provider: provider, root: root)
    }

    private func run(_ upload: RemoteEditUpload) async throws -> PaneOperationReport {
        let queue = PaneOperationQueue(executor: .init(remote: provider))
        let id = await queue.enqueue(upload.operation.withSettings(.init()))
        await queue.waitUntilFinished(id)
        let completed = await queue.snapshot()
        return try XCTUnwrap(completed.operations.first?.report)
    }

    func testOwnerOnlyAtomicSavesAndQueuedSnapshot() async throws {
        let session = try await open()
        XCTAssertFalse(session.requiresLocalSave)
        let folder = session.fileURL.deletingLastPathComponent()
        for (url, mode) in [(folder, 0o700), (session.fileURL, 0o600)] {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, mode)
        }
        let original = try Data(contentsOf: session.fileURL)
        XCTAssertEqual(original, Data("original".utf8))
        _ = try await run(.init(session: session, expected: session.version, bytes: original))
        let noChange = await fs.writes
        XCTAssertEqual(noChange, [])
        let first = Data("saved".utf8), second = Data("saved again".utf8)
        try session.recordSave(TextDocumentFile.write(first, to: session.fileURL))
        let upload = RemoteEditUpload(session: session, expected: session.version, bytes: first)
        try session.recordSave(TextDocumentFile.write(second, to: session.fileURL))
        let report = try await run(upload)
        XCTAssertEqual(report.items.first?.outcome, .completed)
        guard case .uploaded(let version) = upload.result else { return XCTFail("No new baseline") }
        _ = try await run(.init(session: session, expected: version, bytes: second))
        let writes = await fs.writes
        XCTAssertEqual(writes, [first, second])
        XCTAssertNil(session.cleanup())
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testSameSizeSameTimeConflictAndRecheckAfterApproval() async throws {
        let session = try await open()
        defer { XCTAssertNil(session.cleanup()) }
        let data = Data("edited".utf8)
        await fs.change("external")
        let upload = RemoteEditUpload(session: session, expected: session.version, bytes: data)
        _ = try await run(upload)
        guard case .conflict(let seen) = upload.result else { return XCTFail("Same metadata concealed changed bytes") }
        await fs.change("new edit")
        let retry = RemoteEditUpload(session: session, expected: seen, bytes: data)
        _ = try await run(retry)
        guard case .conflict(let current) = retry.result else { return XCTFail("Stale approval replaced another version") }
        let before = await fs.writes
        XCTAssertTrue(before.isEmpty)
        _ = try await run(.init(session: session, expected: current, bytes: data))
        let after = await fs.writes
        XCTAssertEqual(after, [data])
    }

    func testDisconnectReconnectAndUnsupportedReplacementNeverUpload() async throws {
        let session = try await open()
        defer { XCTAssertNil(session.cleanup()) }
        let data = Data("pending".utf8)
        await fs.disallowReplacement()
        let unsupported = try await run(.init(session: session, expected: session.version, bytes: data))
        XCTAssertFalse(unsupported.succeeded)
        await fs.allowReplacement()
        await provider.disconnect(profileID: profile.id)
        try await provider.connect(profileID: profile.id)
        let replaced = try await run(.init(session: session, expected: session.version, bytes: data))
        XCTAssertFalse(replaced.succeeded)
        let writes = await fs.writes
        XCTAssertTrue(writes.isEmpty)
    }

    func testCancellationAndFailedUploadKeepRecoveryBytes() async throws {
        let session = try await open()
        let data = Data("only saved copy".utf8)
        try session.recordSave(TextDocumentFile.write(data, to: session.fileURL))
        let queue = PaneOperationQueue(executor: .init(remote: provider))
        await queue.pause()
        let upload = RemoteEditUpload(session: session, expected: session.version, bytes: data)
        let id = await queue.enqueue(upload.operation)
        let cancelled = await queue.cancel(id)
        XCTAssertTrue(cancelled)
        XCTAssertNil(upload.result)
        await fs.failUploads()
        let failed = try await run(.init(session: session, expected: session.version, bytes: data))
        XCTAssertFalse(failed.succeeded)
        XCTAssertEqual(try Data(contentsOf: session.fileURL), data)
        let recovered = try session.recover(data, in: root)
        XCTAssertNil(session.cleanup())
        XCTAssertEqual(try Data(contentsOf: recovered), data)
    }

    func testFTPConnectionOffersOnlyLocalSaveThroughPaneSession() async throws {
        let ftp = RemoteConnectionProfile(id: profile.id, host: "fixture.invalid", username: "test", protocolKind: .ftp)
        provider = RemotePaneLocationProvider(profiles: [ftp]) { [fs] _ in fs }
        let session = try await open()
        defer { XCTAssertNil(session.cleanup()) }
        XCTAssertTrue(session.requiresLocalSave)
        let report = try await run(.init(session: session, expected: session.version, bytes: Data("new".utf8)))
        XCTAssertFalse(report.succeeded)
        let writes = await fs.writes
        XCTAssertTrue(writes.isEmpty)
    }

    func testOversizedEncodedSaveIsRefusedBeforeUpload() async throws {
        let session = try await open()
        defer { XCTAssertNil(session.cleanup()) }
        let bytes = Data(repeating: 65, count: Int(TextDocumentCodec.maximumEditableFileSize) + 1)
        XCTAssertThrowsError(try RemoteEditSession.validateEncodedSize(bytes))
        let report = try await run(.init(session: session, expected: session.version, bytes: bytes))
        guard case .failed = report.items.first?.outcome else { return XCTFail("Oversize save succeeded") }
        let writes = await fs.writes
        XCTAssertTrue(writes.isEmpty)
    }

    func testRecoveryFallbackRequiresPrivateOriginalAndExactSavedBytes() async throws {
        let session = try await open()
        let url = session.fileURL
        let saved = Data("saved".utf8)
        try session.recordSave(TextDocumentFile.write(saved, to: url))
        let missing = root.appendingPathComponent("missing")
        XCTAssertEqual(try session.recoverOrKeepWorkingCopy(saved, in: missing), url)
        XCTAssertThrowsError(try session.recoverOrKeepWorkingCopy(Data("other".utf8), in: missing))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        XCTAssertThrowsError(try session.recoverOrKeepWorkingCopy(saved, in: missing))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let other = root.appendingPathComponent("other")
        try FileManager.default.moveItem(at: url, to: other)
        XCTAssertThrowsError(try session.recoverOrKeepWorkingCopy(saved, in: missing))
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: other)
        XCTAssertThrowsError(try session.recoverOrKeepWorkingCopy(saved, in: missing))
        try FileManager.default.removeItem(at: url)
        try saved.write(to: url)
        XCTAssertThrowsError(try session.recoverOrKeepWorkingCopy(saved, in: missing))
        let recovered = try session.recoverOrKeepWorkingCopy(saved, in: root)
        XCTAssertNotEqual(recovered, url)
        XCTAssertEqual(try Data(contentsOf: recovered), saved)
        XCTAssertNotNil(session.cleanup())
    }

    func testUntrustedEntryAndReplacementNeverAdopted() async throws {
        await fs.changeName("../outside")
        do { _ = try await open(); XCTFail("Traversal was accepted") } catch { }
        await fs.changeName("a.txt")
        let session = try await open()
        let saved = try TextDocumentFile.write(Data("new".utf8), to: session.fileURL)
        let other = root.appendingPathComponent("unrelated")
        try Data("keep".utf8).write(to: other)
        try FileManager.default.removeItem(at: session.fileURL)
        try FileManager.default.createSymbolicLink(at: session.fileURL, withDestinationURL: other)
        XCTAssertThrowsError(try session.recordSave(saved))
        XCTAssertNotNil(session.cleanup())
        XCTAssertEqual(try Data(contentsOf: other), Data("keep".utf8))
    }
}

private actor EditFileSystem: RemoteFileSystem {
    private var data = Data("original".utf8)
    private var name = "a.txt"
    private var replace = true
    private var fail = false
    private(set) var writes: [Data] = []
    func change(_ text: String) { data = Data(text.utf8) }
    func changeName(_ name: String) { self.name = name }
    func disallowReplacement() { replace = false }
    func allowReplacement() { replace = true }
    func failUploads() { fail = true }
    func canReplaceUploadedFile() -> Bool { replace }
    func contentDigest(of path: String) -> RemoteContentDigest? {
        RemoteContentDigest(algorithm: .sha256, bytes: Data(SHA256.hash(data: data)))
    }
    func list(path: String) -> [RemoteEntry] {
        [.init(name: name, isDirectory: false, isSymlink: false, size: UInt64(data.count),
               modified: Date(timeIntervalSince1970: 123), permissions: nil)]
    }
    func download(from path: String, to url: URL, conflict: RemoteConflictPolicy,
                  progress: @escaping @Sendable (RemoteTransferProgress) -> Void) throws -> RemoteTransferOutcome {
        XCTAssertEqual(path, "/docs/a.txt")
        XCTAssertEqual(conflict, .fail)
        try data.write(to: url, options: .withoutOverwriting)
        return .completed
    }
    func upload(from url: URL, to path: String, conflict: RemoteConflictPolicy,
                progress: @escaping @Sendable (RemoteTransferProgress) -> Void) throws -> RemoteTransferOutcome {
        XCTAssertEqual(path, "/docs/a.txt")
        XCTAssertEqual(conflict, .replace)
        guard !fail else { throw RemoteFileSystemError.permissionDenied(path) }
        data = try Data(contentsOf: url)
        writes.append(data)
        return .completed
    }
    func makeDirectory(path: String) { XCTFail() }
    func delete(path: String, isDirectory: Bool) { XCTFail() }
    func rename(from: String, to: String) { XCTFail() }
    func disconnect() {}
}
