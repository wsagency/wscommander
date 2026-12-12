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

    func testRecoveryTreesAreExcludedAsRootsThroughAliasesAndFromListings() async throws {
        let names = [".WSC-SYNC-" + UUID().uuidString, ".Wscommander-Versions",
                     ".wscommander-previous-" + UUID().uuidString + "-file"]
        var files: [String: String] = [:]
        for name in names {
            let folder = local.appendingPathComponent(name)
            let child = folder.appendingPathComponent("nested")
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
            let alias = root.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: folder)
            for url in [folder, child, alias, alias.appendingPathComponent("nested")] {
                XCTAssertThrowsError(try RemoteSyncProfile(name: "Unsafe", local: url, profileID: "saved",
                                                           remotePath: "/", direction: .upload).validate())
            }
            for path in ["/" + name, "/" + name + "/nested"] {
                XCTAssertThrowsError(try RemoteSyncProfile(name: "Unsafe", local: local, profileID: "saved",
                                                           remotePath: path, direction: .download).validate())
            }
            files["/" + name + "/hidden"] = "previous"
        }
        let remote = try await provider(SyncTestServer(files))
        let plan = try await remote.previewSync(profile, store: store)
        XCTAssertTrue(plan.rows.isEmpty)
        XCTAssertEqual(plan.filtered, names.count)
    }

    func testSameSizeChangeWithoutServerDigestStopsBeforeLocalPublication() async throws {
        let target = local.appendingPathComponent("file")
        try Data("old".utf8).write(to: target)
        let server = SyncTestServer(["/file": "ABC"], digest: false)
        let remote = try await provider(server, kind: .ftp, tls: .explicit)
        let plan = try await remote.previewSync(profile, store: store)
        XCTAssertEqual(plan.rows.first?.action, .replace)
        await server.write("/file", "XYZ")
        let result = try await apply(plan, ["file"], on: remote)
        XCTAssertEqual(result.items.first?.outcome, .failed("Review again"))
        XCTAssertEqual(try Data(contentsOf: target), Data("old".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: local.path), ["file"])
    }

    func testFailedSecondDownloadOnlyCountsPublishedBytesAsComplete() async throws {
        let server = SyncTestServer(["/a": "one", "/b": "second"], digest: false)
        let remote = try await provider(server)
        let plan = try await remote.previewSync(profile, store: store)
        await server.write("/b", "edited")
        let op = try plan.operation(selecting: ["a", "b"], validationFailure: "Review again")
        let queue = PaneOperationQueue(executor: PaneFileOperations(remote: remote))
        let id = await queue.enqueue(op)
        await queue.waitUntilFinished(id)
        let snapshot = await queue.snapshot()
        let row = try XCTUnwrap(snapshot.operations.first)
        XCTAssertEqual(row.report?.items.map(\.outcome), [.completed, .failed("Review again")])
        XCTAssertEqual(row.progress.bytesCopied, 9)
        XCTAssertEqual(row.progress.completedBytes, 3)
        XCTAssertEqual(row.progress.completedItems, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: local.path), ["a"])
    }

    func testSFTPAdditionRefusesAnEditDuringDestinationLookup() async throws {
        let file = local.appendingPathComponent("file")
        try Data("new".utf8).write(to: file)
        let wire = SyncWire(editOnLookup: file)
        let remote = try await provider(wire)
        var settings = profile
        settings.direction = .upload
        let plan = try await remote.previewSync(settings, store: store)
        let result = try await apply(plan, ["file"], on: remote)
        XCTAssertFalse(result.succeeded)
        XCTAssertEqual(try Data(contentsOf: file), Data("zzz".utf8))
        let files = await wire.files
        XCTAssertTrue(files.isEmpty)
    }

    func testFTPAndFTPSStageOnlyReviewedBytesDuringAnInPlaceEdit() async throws {
        let file = local.appendingPathComponent("file")
        var settings = profile
        settings.direction = .upload
        for tls in [RemoteTLSMode.none, .explicit, .implicit] {
            try Data("new".utf8).write(to: file)
            let server = SyncTestServer([:], digest: false)
            await server.editDuringUpload(file)
            let remote = try await provider(server, kind: .ftp, tls: tls)
            let plan = try await remote.previewSync(settings, store: store)
            let result = try await apply(plan, ["file"], on: remote)
            let staged = await server.stagedBytes
            let files = await server.files
            XCTAssertEqual(staged, "new")
            XCTAssertEqual(try Data(contentsOf: file), Data("zzz".utf8))
            XCTAssertTrue(files.isEmpty)
            XCTAssertFalse(result.succeeded)
        }
    }

    func testCancellationAfterRenameAsideReportsExactRecoveryPath() async throws {
        try Data("new".utf8).write(to: local.appendingPathComponent("file"))
        let wire = SyncWire()
        let remote = try await provider(wire)
        var settings = profile
        settings.direction = .upload
        let plan = try await remote.previewSync(settings, store: store)
        let backup = "/" + (try XCTUnwrap(plan.rows.first?.previousName))
        let queue = PaneOperationQueue(executor: PaneFileOperations(remote: remote))
        let op = try plan.operation(selecting: ["file"], validationFailure: "Review again")
        await wire.onRename { _ = await queue.cancel(op.id) }
        let id = await queue.enqueue(op)
        await queue.waitUntilFinished(id)
        let snapshot = await queue.snapshot()
        let result = try XCTUnwrap(snapshot.operations.first?.report)
        XCTAssertTrue(result.wasCancelled)
        guard case .failed(let reason) = result.items.first?.outcome else { return XCTFail("Missing recovery note") }
        XCTAssertTrue(reason.contains(backup))
        let files = await wire.files
        XCTAssertEqual(files[backup], Data("old".utf8))
        XCTAssertEqual(files["/file"], Data("other".utf8))
        XCTAssertEqual(snapshot.operations.first?.progress.completedBytes, 0)
    }

    func testPublishedReplacementKeepsProgressAndRecoveryNoteWhenVerificationStops() async throws {
        for cancel in [true, false] {
            let file = local.appendingPathComponent("file")
            try Data("new".utf8).write(to: file)
            let wire = SyncWire()
            let remote = try await provider(wire)
            var settings = profile
            settings.direction = .upload
            let plan = try await remote.previewSync(settings, store: store)
            let backup = "/" + (try XCTUnwrap(plan.rows.first?.previousName))
            let queue = PaneOperationQueue(executor: PaneFileOperations(remote: remote))
            let op = try plan.operation(selecting: ["file"], validationFailure: "Review again")
            await wire.onVerification {
                if cancel { _ = await queue.cancel(op.id) }
                else { try? Data("zzz".utf8).write(to: file) }
            }
            let id = await queue.enqueue(op)
            await queue.waitUntilFinished(id)
            let snapshot = await queue.snapshot()
            let job = try XCTUnwrap(snapshot.operations.first)
            let report = try XCTUnwrap(job.report)
            XCTAssertEqual(report.wasCancelled, cancel)
            XCTAssertTrue(report.hasUnverifiedSyncUpload)
            if cancel {
                XCTAssertEqual(job.state, .cancelled)
            } else {
                guard case .failed = job.state else { return XCTFail("Unverified publication appeared as a completed sync") }
            }
            XCTAssertFalse(report.succeeded)
            XCTAssertEqual(job.progress.completedItems, 1)
            XCTAssertEqual(job.progress.completedBytes, 3)
            let files = await wire.files
            XCTAssertEqual(files["/file"], Data("new".utf8))
            XCTAssertEqual(files[backup], Data("old".utf8))
            XCTAssertEqual(try Data(contentsOf: file), Data((cancel ? "new" : "zzz").utf8))
            guard case .copied(let notice) = report.items.first?.outcome else { return XCTFail("Missing publication note") }
            XCTAssertTrue(notice.contains(backup))
            XCTAssertTrue(notice.contains("/file"))
        }
    }

    private func provider(_ wire: SyncWire) async throws -> RemotePaneLocationProvider {
        let connection = RemoteConnectionProfile(id: "saved", host: "fixture.invalid", username: "fixture", protocolKind: .sftp)
        let client = SFTPClient(profile: connection, transport: wire)
        let provider = RemotePaneLocationProvider(profiles: [connection], factory: { _ in client })
        try await provider.connect(profileID: "saved")
        return provider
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
    private(set) var stagedBytes: String?
    private var edit: URL?
    func editDuringUpload(_ url: URL) { edit = url }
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
        let size = UInt64(value.utf8.count)
        progress(.init(path: path, bytesTransferred: size, totalBytes: size))
        try duringDownload()
        return .completed
    }
    func upload(from url: URL, to path: String, conflict: RemoteConflictPolicy,
                progress: @escaping @Sendable (RemoteTransferProgress) -> Void) throws -> RemoteTransferOutcome {
        guard conflict == .fail, files[path] == nil else { throw RemoteSyncError.changed }
        if let edit {
            let handle = try FileHandle(forWritingTo: edit)
            defer { try? handle.close() }
            try handle.write(contentsOf: Data("zzz".utf8))
        }
        stagedBytes = try String(contentsOf: url, encoding: .utf8)
        try RemoteSyncUpload.current?.validate()
        files[path] = stagedBytes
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

/// In-memory SFTP v3 peer. Schedule edits at wire requests so the real client's
/// descriptor, staged verification, rename, cancellation and recovery paths run.
private actor SyncWire: SFTPByteTransport {
    nonisolated var stderrText: String { "" }
    private(set) var files: [String: Data]
    private let editOnLookup: URL?
    private var packets: [SFTPPacket] = []
    private var listed = false
    private var afterRename: (@Sendable () async -> Void)?
    private var verification: (@Sendable () async -> Void)?

    init(editOnLookup: URL? = nil) {
        self.editOnLookup = editOnLookup
        files = editOnLookup == nil ? ["/file": Data("old".utf8)] : [:]
    }

    func onVerification(_ action: @escaping @Sendable () async -> Void) { verification = action }
    func onRename(_ action: @escaping @Sendable () async -> Void) { afterRename = action }
    func start() async throws {}
    func close() async { packets.removeAll() }
    func readPacket() async throws -> SFTPPacket {
        guard !packets.isEmpty else { throw RemoteSyncError.changed }
        return packets.removeFirst()
    }

    func writePacket(_ packet: Data) async throws {
        var offset = 5
        func number() -> Int {
            defer { offset += 4 }
            return packet[offset..<offset + 4].reduce(0) { $0 * 256 + Int($1) }
        }
        func blob() -> Data {
            let count = number()
            defer { offset += count }
            return Data(packet[offset..<offset + count])
        }
        func string() -> String { String(decoding: blob(), as: UTF8.self) }
        func uint(_ value: Int) -> Data {
            var bytes = UInt32(value).bigEndian
            return withUnsafeBytes(of: &bytes) { Data($0) }
        }
        func field(_ text: String) -> Data { uint(text.utf8.count) + Data(text.utf8) }
        func attributes(_ size: Int) -> Data { uint(5) + uint(0) + uint(size) + uint(0o100644) }
        let id = UInt32(number())
        func send(_ type: UInt8, _ payload: Data) { packets.append(.init(type: type, id: id, payload: payload)) }
        func status(_ code: Int) { send(101, uint(code) + uint(0) + uint(0)) }
        switch packet[4] {
        case 1: // INIT
            send(2, uint(3) + field("check-file") + field("1") + field("posix-rename@openssh.com") + field("1"))
        case 16: send(104, uint(1) + field("/") + field("") + uint(0))
        case 11:
            listed = false
            send(102, field("listing"))
        case 12: // READDIR
            guard !listed, let file = files["/file"] else { status(1); return }
            listed = true
            send(104, uint(1) + field("file") + field("") + attributes(file.count))
        case 7, 17: // LSTAT or STAT, after opening the upload source
            if let editOnLookup, files.isEmpty {
                let handle = try FileHandle(forWritingTo: editOnLookup)
                defer { try? handle.close() }
                try handle.write(contentsOf: Data("zzz".utf8))
            }
            if let data = files[string()] { send(105, attributes(data.count)) } else { status(2) }
        case 3: // OPEN, use the path as handle
            let path = string()
            if number() & 8 != 0 { files[path] = Data() }
            send(102, field(path))
        case 4: status(0)
        case 5:
            let path = string()
            if path == "/file", files[path] == Data("new".utf8), let verification {
                self.verification = nil
                await verification()
            }
            if let data = files[path] { send(103, uint(data.count) + data) } else { status(2) }
        case 6: // WRITE a single chunk
            let path = string()
            offset += 8
            files[path] = blob()
            status(0)
        case 13:
            files[string()] = nil
            status(0)
        case 18: // RENAME, occupy the original name while cancellation is pending
            let from = string(), to = string()
            guard files[to] == nil, let data = files.removeValue(forKey: from) else { status(4); return }
            files[to] = data
            if from == "/file", let afterRename {
                self.afterRename = nil
                files[from] = Data("other".utf8)
                await afterRename()
            }
            status(0)
        case 200:
            guard string() == "check-file-name" else { throw RemoteSyncError.changed }
            guard let data = files[string()] else { status(2); return }
            send(201, field("check-file") + field("sha256") + Data(SHA256.hash(data: data)))
        default: throw RemoteSyncError.changed
        }
    }
}
