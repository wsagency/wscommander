import Darwin
import Foundation
import XCTest
@testable import WscommanderCore

/// The reviewed cases of the seventh review, written against the API both commits have, so that the
/// same file can be run at b1ece68 (where each fails) and at the fixed commit.
final class ReviewedCasesTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: "/tmp/wsc-ba-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDown() {
        if root.path.hasPrefix("/tmp/wsc-ba-") {
            chmod(root.appendingPathComponent("locked").path, 0o700)
            try? FileManager.default.removeItem(at: root)
        }
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private func sftp(_ served: URL) throws -> (SFTPClient, PaneFileOperations) {
        let server = URL(fileURLWithPath: "/usr/libexec/sftp-server")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: server.path))
        let profile = RemoteConnectionProfile(id: "r", host: "127.0.0.1", username: "fixture", protocolKind: .sftp, initialPath: served.path)
        let client = SFTPClient(profile: profile, transport: SFTPProcessTransport(executableURL: server, arguments: ["-d", served.path]))
        return (client, PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in client })))
    }

    func testItem1AFileThatTookTheStagedNameDuringAnSFTPMoveIsNotDeleted() async throws {
        let served = try folder("served"), dst = try folder("dst")
        let source = served.appendingPathComponent("remote"), saved = served.appendingPathComponent("original-saved")
        let bytes = Data(repeating: 65, count: 4 * 1_048_576)
        try bytes.write(to: source)
        var original = stat()
        XCTAssertEqual(stat(source.path, &original), 0)
        let modified = Date(timeIntervalSince1970: TimeInterval(original.st_mtimespec.tv_sec))
        let (client, operations) = try sftp(served)
        let once = Flag()
        let report = await operations.perform(.move([.remote(profileID: "r", path: source.path)], to: .local(dst)), progress: { progress in
            guard progress.bytesCopied > 0, once.set() else { return }
            let name = try! FileManager.default.contentsOfDirectory(atPath: served.path).first { $0.hasPrefix(".wscommander-move-") }!
            precondition(rename(served.appendingPathComponent(name).path, saved.path) == 0)
            try! Data(repeating: 66, count: bytes.count).write(to: served.appendingPathComponent(name))
            try! FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: served.appendingPathComponent(name).path)
        })
        await client.disconnect()
        let other = try FileManager.default.contentsOfDirectory(atPath: served.path).filter { $0 != "original-saved" }
        XCTAssertEqual(other.count, 1, "the other client's file was deleted")
        XCTAssertNotEqual(report.items.map(\.outcome), [.completed])
    }

    func testItem2ARunningOverwriteBatchDoesNotOverwriteAfterItsPermissionWasRevoked() async throws {
        let dst = try folder("dst"), target = dst.appendingPathComponent("b")
        try Data("OLD IRREPLACEABLE B".utf8).write(to: target)
        let remote = HoldingRemote(), permission = Flag()
        let profile = RemoteConnectionProfile(id: "r", host: "fixture.invalid", username: "u", protocolKind: .sftp)
        let queue = PaneOperationQueue(executor: PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in remote })),
                                       resolveConflict: { _ in .cancelRemaining })
        let operation = PaneOperation.copy([.remote(profileID: "r", path: "/a"), .remote(profileID: "r", path: "/b")], to: .local(dst))
            .withConflictPolicy(.overwrite)
        _ = await queue.enqueue(operation, id: operation.id, mayStart: { !permission.isSet })
        while await !remote.waiting { try await Task.sleep(nanoseconds: 1_000_000) }
        _ = permission.set()
        await remote.release()
        await queue.waitUntilFinished(operation.id)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "OLD IRREPLACEABLE B")
    }

    func testItem3ADownloadThatCannotBePublishedNamesTheFileItLeaves() async throws {
        let dst = try folder("locked")
        let remote = HoldingRemote(lockingFolderAfterDownload: true)
        let profile = RemoteConnectionProfile(id: "r", host: "fixture.invalid", username: "u", protocolKind: .sftp)
        let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in remote }))
        let report = await operations.perform(.copy([.remote(profileID: "r", path: "/a")], to: .local(dst)))
        chmod(dst.path, 0o700)
        let left = try FileManager.default.contentsOfDirectory(atPath: dst.path)
        guard case .failed(let reason)? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
        XCTAssertTrue(left.allSatisfy { reason.contains(dst.appendingPathComponent($0).path) }, "left \(left), reported: \(reason)")
    }

    func testItem4AMoveOfA230ByteNameCompletes() async throws {
        let served = try folder("served"), dst = try folder("dst")
        let source = served.appendingPathComponent(String(repeating: "x", count: 230))
        try Data("LONG".utf8).write(to: source)
        let (client, operations) = try sftp(served)
        let report = await operations.perform(.move([.remote(profileID: "r", path: source.path)], to: .local(dst)))
        await client.disconnect()
        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
    }

    func testItem5AMetadataOnlyChangeDuringTheQuestionDoesNotFailTheOverwrite() async throws {
        let source = root.appendingPathComponent("in"), target = root.appendingPathComponent("out")
        try Data("NEW".utf8).write(to: source)
        try Data("OLD".utf8).write(to: target)
        let first = Flag()
        let report = await LocalFileOperations().perform(.copyItem(source: source, destination: target), resolveConflict: { _ in
            if first.set() { precondition(chmod(target.path, 0o640) == 0) }
            return .replace
        }, progress: { _ in })
        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "NEW")
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    /// True the first time.
    func set() -> Bool { lock.lock(); defer { lock.unlock() }; let first = !value; value = true; return first }
}

private actor HoldingRemote: RemoteFileSystem {
    var waiting = false
    private var gate: CheckedContinuation<Void, Never>?
    private let lockingFolderAfterDownload: Bool
    init(lockingFolderAfterDownload: Bool = false) { self.lockingFolderAfterDownload = lockingFolderAfterDownload }
    func release() { gate?.resume(); gate = nil }
    func list(path: String) async throws -> [RemoteEntry] {
        ["a", "b"].map { RemoteEntry(name: $0, isDirectory: false, isSymlink: false, size: 5, modified: nil, permissions: nil) }
    }
    func download(from path: String, to url: URL, conflict: RemoteConflictPolicy,
                  progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
        try Data((path == "/a" ? "NEW A" : "NEW B").utf8).write(to: url)
        if lockingFolderAfterDownload { precondition(chmod(url.deletingLastPathComponent().path, 0o500) == 0); return .completed }
        if path == "/a" { waiting = true; await withCheckedContinuation { gate = $0 } }
        return .completed
    }
    func upload(from: URL, to: String, conflict: RemoteConflictPolicy,
                progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome { .completed }
    func makeDirectory(path: String) async throws {}
    func delete(path: String, isDirectory: Bool) async throws {}
    func rename(from: String, to: String) async throws {}
    func disconnect() async {}
}
