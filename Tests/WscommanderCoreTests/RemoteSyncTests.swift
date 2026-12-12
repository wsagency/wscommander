import CryptoKit
import Foundation
import XCTest
@testable import WscommanderCore

final class RemoteSyncTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var local: URL { root.appendingPathComponent("local") }
    private var store: SyncProfileStore { .init(directory: root.appendingPathComponent("profiles")) }
    private var profile: RemoteSyncProfile {
        .init(name: "Reviewed", local: local, profileID: "saved", remotePath: "/", direction: .download)
    }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func provider(_ server: SyncTestServer, kind: RemoteProtocol = .sftp,
                          tls: RemoteTLSMode = .none) async throws -> RemotePaneLocationProvider {
        let connection = RemoteConnectionProfile(id: "saved", host: "fixture.invalid", username: "fixture-user",
                                                 protocolKind: kind, tlsMode: tls)
        let provider = RemotePaneLocationProvider(profiles: [connection], factory: { _ in server })
        try await provider.connect(profileID: "saved")
        return provider
    }

    private func apply(_ plan: RemoteSyncPreview, _ selection: Set<String>,
                       on provider: RemotePaneLocationProvider) async throws -> PaneOperationReport {
        let op = try plan.operation(selecting: selection, validationFailure: "Review again").withSettings(.init())
        let queue = PaneOperationQueue(executor: PaneFileOperations(remote: provider))
        let id = await queue.enqueue(op)
        await queue.waitUntilFinished(id)
        let snapshot = await queue.snapshot()
        return try XCTUnwrap(snapshot.operations.first?.report)
    }

    func testRemoteDocumentIsSeparateFromLocalJobsAndContainsOnlyAnEndpointReference() throws {
        var settings = profile
        settings.include = "*.txt"
        settings.maximumBytes = 200
        settings.direction = .upload
        try store.saveRemote(settings)
        XCTAssertEqual(try store.remoteProfiles(), [settings])
        XCTAssertTrue(try store.profiles().isEmpty)
        XCTAssertThrowsError(try store.uniqueProfile(settings.name))
        let url = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: store.directory, includingPropertiesForKeys: nil).first)
        let json = try String(contentsOf: url, encoding: .utf8)
        for key in ["password", "username", "host", "credential", "port", "generation", "token"] {
            XCTAssertFalse(json.lowercased().contains(key))
        }
        for path in ["../bad", "/../bad", "/a//b", "sftp://invalid/", "/a\nb"] {
            XCTAssertThrowsError(try store.saveRemote(.init(name: "Invalid", local: local, profileID: "saved",
                                                            remotePath: path, direction: .upload)))
        }
    }

    func testSelectedDownloadsPreservePreviousFilesApplyFiltersAndRequireParents() async throws {
        let server = SyncTestServer(["/change.txt": "new", "/keep.txt": "other", "/sub/new.txt": "nested",
                                     "/big.txt": "123456789", "/skip.txt": "skip", "/no.bin": "ignore"])
        let remote = try await provider(server)
        let original = local.appendingPathComponent("change.txt")
        try Data("old".utf8).write(to: original)
        var settings = profile
        settings.include = "*.txt"
        settings.exclude = "skip*"
        settings.maximumBytes = 7
        let plan = try await remote.previewSync(settings, store: store)
        XCTAssertEqual(plan.rows.map(\.path), ["change.txt", "keep.txt", "sub", "sub/new.txt"])
        XCTAssertEqual(plan.filtered, 3)
        XCTAssertThrowsError(try plan.operation(selecting: ["sub/new.txt"], validationFailure: "Review again"))
        XCTAssertEqual(try Data(contentsOf: original), Data("old".utf8))
        let backup = try XCTUnwrap(plan.rows.first?.previousName)
        let result = try await apply(plan, ["change.txt", "sub", "sub/new.txt"], on: remote)
        XCTAssertEqual(result.items.map(\.outcome), [.completed, .completed, .completed])
        XCTAssertEqual(try Data(contentsOf: original), Data("new".utf8))
        XCTAssertEqual(try Data(contentsOf: local.appendingPathComponent(backup)), Data("old".utf8))
        XCTAssertEqual(try Data(contentsOf: local.appendingPathComponent("sub/new.txt")), Data("nested".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: local.appendingPathComponent("keep.txt").path))
    }

    func testUploadsUseNoClobberAndRequireSFTPDigestForReplacements() async throws {
        try Data("added".utf8).write(to: local.appendingPathComponent("add"))
        try Data("new".utf8).write(to: local.appendingPathComponent("change"))
        var settings = profile
        settings.direction = .upload
        for (kind, tls, digest) in [(RemoteProtocol.ftp, RemoteTLSMode.none, true), (.ftp, .explicit, true),
                                    (.ftp, .implicit, false), (.sftp, .none, false), (.sftp, .none, true)] {
            let server = SyncTestServer(["/change": "old", "/extra": "keep"], digest: digest)
            let remote = try await provider(server, kind: kind, tls: tls)
            let plan = try await remote.previewSync(settings, store: store)
            let replace = kind == .sftp && digest
            XCTAssertEqual(plan.rows.map(\.action), [.add, replace ? .replace : .cannotReplace, .keep])
            XCTAssertThrowsError(try plan.operation(selecting: ["extra"], validationFailure: "Review again"))
            if !replace { XCTAssertThrowsError(try plan.operation(selecting: ["change"], validationFailure: "Review again")) }
            let result = try await apply(plan, replace ? ["add", "change"] : ["add"], on: remote)
            XCTAssertTrue(result.items.allSatisfy { $0.outcome == .completed })
            let files = await server.files
            XCTAssertEqual(files["/add"], "added")
            XCTAssertEqual(files["/change"], replace ? "new" : "old")
            XCTAssertEqual(files["/extra"], "keep")
            if replace { XCTAssertEqual(files["/" + (try XCTUnwrap(plan.rows[1].previousName))], "old") }
        }
    }

    func testReconnectionAndChangedContentInvalidateTheReview() async throws {
        let server = SyncTestServer(["/a": "aaa"])
        let remote = try await provider(server)
        let plan = try await remote.previewSync(profile, store: store)
        await server.write("/a", "bbb")
        let changed = try await apply(plan, ["a"], on: remote)
        XCTAssertFalse(changed.succeeded)
        await server.write("/a", "aaa")
        await remote.disconnect(profileID: "saved")
        do {
            _ = try await remote.previewSync(profile, store: store)
            XCTFail("Disconnected preview succeeded")
        } catch RemoteSyncError.disconnected {}
        try await remote.connect(profileID: "saved")
        let stale = try await apply(plan, ["a"], on: remote)
        XCTAssertFalse(stale.succeeded)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: local.path), [])
    }

    func testLateLocalChangeIsNotReplacedAndRemainderIsSkipped() async throws {
        let target = local.appendingPathComponent("a")
        try Data("original".utf8).write(to: target)
        let server = SyncTestServer(["/a": "new", "/b": "second"]) {
            try Data("edited".utf8).write(to: target)
        }
        let remote = try await provider(server)
        let plan = try await remote.previewSync(profile, store: store)
        let result = try await apply(plan, ["a", "b"], on: remote)
        XCTAssertFalse(result.succeeded)
        XCTAssertEqual(result.items.last?.outcome, .skipped)
        XCTAssertEqual(try Data(contentsOf: target), Data("edited".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: local.path), ["a"])
    }

    func testUploadRejectsLateNameOrSourceChangeAndNeverFallsThroughToOrdinaryCopy() async throws {
        var settings = profile
        settings.direction = .upload
        let target = local.appendingPathComponent("file")
        try Data("review".utf8).write(to: target)
        let server = SyncTestServer([:])
        let remote = try await provider(server)
        let plan = try await remote.previewSync(settings, store: store)
        try Data("changed".utf8).write(to: target)
        let stale = try await apply(plan, ["file"], on: remote)
        XCTAssertEqual(stale.items.first?.outcome, .failed("Review again"))
        let second = try await remote.previewSync(settings, store: store)
        await server.write("/file", "occupied")
        let occupied = try await apply(second, ["file"], on: remote)
        XCTAssertFalse(occupied.succeeded)
        let files = await server.files
        XCTAssertEqual(files, ["/file": "occupied"])
    }

    func testNoDigestReadbackAndIdenticalFileAreHandledWithoutRewritingIt() async throws {
        let target = local.appendingPathComponent("same")
        try Data("bytes".utf8).write(to: target)
        let before = try SyncStamp.read(target)
        let remote = try await provider(SyncTestServer(["/same": "bytes", "/new": "fresh"], digest: false),
                                        kind: .ftp, tls: .explicit)
        let plan = try await remote.previewSync(profile, store: store)
        XCTAssertEqual(plan.rows.map(\.action), [.add, .identical])
        let report = try await apply(plan, ["new"], on: remote)
        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(try SyncStamp.read(target), before)
        XCTAssertEqual(try Data(contentsOf: local.appendingPathComponent("new")), Data("fresh".utf8))
    }

    func testUnknownAndUnsafeListingsCannotBecomeActions() async throws {
        let valid = Data("type=file;size=1; file\r\n".utf8)
        XCTAssertEqual(try FTPListingParser.syncListing(valid).first?.name, "file")
        for text in ["type=unknown; x", "size=1; x", "type=file; a/b", "type=file; x\r\nnot a record"] {
            XCTAssertThrowsError(try FTPListingParser.syncListing(Data(text.utf8)))
        }
        XCTAssertThrowsError(try FTPListingParser.syncListing(Data([0xff])))
        for names in [[".."], ["../outside"], ["bad\rname"], ["Bad", "bad"], ["same", "same"]] {
            XCTAssertThrowsError(try RemoteSyncDirectory(local: [], remote: names.map {
                .init(name: $0, isDirectory: false, isSymlink: false, size: 2, modified: nil, permissions: nil)
            }))
        }
        try FileManager.default.createSymbolicLink(at: local.appendingPathComponent("link"), withDestinationURL: root)
        let remote = try await provider(SyncTestServer(["/link": "outside"]))
        let plan = try await remote.previewSync(profile, store: store)
        XCTAssertEqual(plan.rows.map(\.action), [.unsupported])
        XCTAssertThrowsError(try plan.operation(selecting: ["link"], validationFailure: "Review again"))
    }
}

/// No transports, accounts, or credential lookups. The only paths opened belong to the test.
private actor SyncTestServer: RemoteSyncListing {
    private(set) var files: [String: String]
    private let digest: Bool
    private let duringDownload: @Sendable () throws -> Void
    init(_ files: [String: String], digest: Bool = true, duringDownload: @escaping @Sendable () throws -> Void = {}) {
        self.files = files
        self.digest = digest
        self.duringDownload = duringDownload
    }
    func write(_ path: String, _ text: String) { files[path] = text }
    func list(path: String) -> [RemoteEntry] {
        let prefix = path == "/" ? path : path + "/"
        let names = Set(files.keys.filter { $0.hasPrefix(prefix) }.compactMap { $0.dropFirst(prefix.count).split(separator: "/").first })
        return names.map { name in
            let bytes = files[prefix + name]?.utf8.count
            return RemoteEntry(name: String(name), isDirectory: bytes == nil, isSymlink: false,
                               size: bytes.map(UInt64.init), modified: nil, permissions: nil)
        }
    }
    func syncListing(path: String) -> [RemoteEntry] { list(path: path) }
    func contentDigest(of path: String) async throws -> RemoteContentDigest? {
        guard digest, let value = files[path] else { return nil }
        return RemoteContentDigest(algorithm: .sha256, bytes: Data(SHA256.hash(data: Data(value.utf8))))
    }
    func content(of path: String, equals url: URL) async throws -> Bool {
        try String(contentsOf: url, encoding: .utf8) == files[path]
    }
    func download(from path: String, to url: URL, conflict: RemoteConflictPolicy,
                  progress: @escaping @Sendable (RemoteTransferProgress) -> Void) throws -> RemoteTransferOutcome {
        guard conflict == .fail, let value = files[path] else { throw RemoteSyncError.changed }
        try Data(value.utf8).write(to: url, options: .withoutOverwriting)
        try duringDownload()
        return .completed
    }
    func upload(from url: URL, to path: String, conflict: RemoteConflictPolicy,
                progress: @escaping @Sendable (RemoteTransferProgress) -> Void) throws -> RemoteTransferOutcome {
        guard conflict == .fail, files[path] == nil else { throw RemoteSyncError.changed }
        files[path] = try String(contentsOf: url, encoding: .utf8)
        return .completed
    }
    func replaceForSync(_ review: RemoteSyncReplacement, progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws {
        guard try await contentDigest(of: review.target) == review.digest else { throw RemoteSyncError.changed }
        files[review.backup] = files[review.target]
        files[review.target] = try String(contentsOf: review.source, encoding: .utf8)
    }
    func makeDirectory(path: String) throws { throw RemoteSyncError.changed }
    func delete(path: String, isDirectory: Bool) throws { throw RemoteSyncError.changed }
    func rename(from: String, to: String) throws { throw RemoteSyncError.changed }
    func disconnect() {}
}
