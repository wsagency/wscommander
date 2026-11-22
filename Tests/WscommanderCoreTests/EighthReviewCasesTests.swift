import CryptoKit
import Darwin
import Foundation
import XCTest
@testable import WscommanderCore

/// The reviewed cases of the eighth review, written against the API both commits have, so that
/// the same file can be run at f5dbfcb (where each fails) and at the fixed commit.
final class EighthReviewCasesTests: XCTestCase {
    private var root: URL!
    private let profile = RemoteConnectionProfile(id: "r", host: "fixture.invalid", username: "u", protocolKind: .sftp)

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: "/tmp/wsc-r8-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDown() {
        guard root.path.hasPrefix("/tmp/wsc-r8-") else { return }
        for name in ["local-overwrite", "archive-mutation"] { chmod(root.appendingPathComponent(name).path, 0o700) }
        try? FileManager.default.removeItem(at: root)
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private func operations(_ remote: any RemoteFileSystem) -> PaneFileOperations {
        PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in remote }))
    }

    private func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    private func reason(_ outcome: PaneOperationOutcome?) -> String {
        if case .failed(let reason)? = outcome { return reason }
        return ""
    }

    // MARK: 1. A CRC is no evidence for deleting a move's source

    /// Two files of the same length and the same CRC-32. The server offers a CRC only. While the
    /// move downloads A from its staged name, another client renames A away and puts B there.
    /// The server's honest CRC of B matched the local copy of A, and B was deleted.
    func testItem1ACRCThatMatchesDoesNotDeleteAnotherFileUnderTheStagedName() async throws {
        let a = Data("29dee7902f2a0712144c930d".utf8), b = Data("2729fe81580289d014e984cf".utf8)
        let scratchA = root.appendingPathComponent("a"), scratchB = root.appendingPathComponent("b")
        try a.write(to: scratchA)
        try b.write(to: scratchB)
        XCTAssertEqual(try FileChecksums.digest(scratchA, algorithm: .crc32), try FileChecksums.digest(scratchB, algorithm: .crc32),
                       "the fixture is two files with one CRC-32")
        let dst = try folder("dst")
        let remote = ProbeRemote(files: ["/source": a], digest: .crc32, replacingStagedFileDuringDownload: b)

        let report = await operations(remote).perform(.move([.remote(profileID: "r", path: "/source")], to: .local(dst)))

        let files = await remote.files
        XCTAssertEqual(Set(files.values), [a, b], "a file was deleted on the strength of a CRC: \(files.keys.sorted())")
        XCTAssertEqual(try Data(contentsOf: dst.appendingPathComponent("source")), a)
        XCTAssertTrue(reason(report.items.first?.outcome).contains("was copied, but its source was kept"), "\(report.items)")
    }

    // MARK: 2. An "apply to all" Overwrite does not outlast the permission it was given under

    /// The user answers Overwrite All at `a`. `b` takes that answer and is held inside its
    /// download. "Allow destructive operations without confirmation" is turned off, as Settings
    /// does it, and the download is released. `b` was overwritten without a question.
    func testItem2ARememberedOverwriteAllIsAskedAgainForTheFileThatWasInTransit() async throws {
        let dst = try folder("dst")
        for name in ["a", "b", "c"] { try Data("OLD \(name)".utf8).write(to: dst.appendingPathComponent(name)) }
        let allowed = Switch(), asked = Names()
        let remote = ProbeRemote(files: ["/a": Data("NEW a".utf8), "/b": Data("NEW b".utf8), "/c": Data("NEW c".utf8)], holdingDownloadOf: "/b")
        let authority = OperationAuthority(permissions: { AutomationPermissions(mutations: true, unattendedDestructive: allowed.isOn) })
        let operation = PaneOperation.copy(["a", "b", "c"].map { .remote(profileID: "r", path: "/" + $0) }, to: .local(dst))
        let queue = PaneOperationQueue(executor: operations(remote), resolveConflict: { conflict in
            guard case .local(let url) = conflict.destination else { return .cancelRemaining }
            asked.append(url.lastPathComponent)
            return url.lastPathComponent == "a" ? .replaceAll : .skip
        })

        _ = await queue.enqueue(operation, id: operation.id, authority: authority)
        while await !remote.isHolding { try await Task.sleep(nanoseconds: 1_000_000) }
        allowed.turnOff()
        _ = authority.mayActUnattended()
        await remote.release()
        await queue.waitUntilFinished(operation.id)

        XCTAssertEqual(["a", "b", "c"].map { read(dst.appendingPathComponent($0)) }, ["NEW a", "OLD b", "OLD c"],
                       "b was replaced on an answer that was no longer allowed")
        XCTAssertEqual(asked.all, ["a", "b", "c"], "b was not asked about again")
    }

    // MARK: 3. The permission is asked again after every wait, immediately before the change

    /// The switches are turned off while the move compares the staged file with its copy,
    /// through the server's digest and by reading the file back. The source was deleted.
    func testItem3AMoveDoesNotDeleteItsSourceWhenThePermissionIsWithdrawnDuringTheComparison() async throws {
        for (label, digest) in [("digest", ChecksumAlgorithm.sha256 as ChecksumAlgorithm?), ("read back", nil)] {
            let dst = try folder("move-\(digest == nil ? "stream" : "digest")"), allowed = Switch()
            let remote = ProbeRemote(files: ["/source": Data("ORIGINAL".utf8)], digest: digest, allowed: allowed, turningOffIn: "compare")
            let authority = OperationAuthority(permissions: { AutomationPermissions(mutations: allowed.isOn, unattendedDestructive: allowed.isOn) })

            let report = await OperationAuthority.$current.withValue(authority) {
                await operations(remote).perform(.move([.remote(profileID: "r", path: "/source")], to: .local(dst)))
            }

            let files = await remote.files, changes = await remote.changesAfterTheSwitchWasOff
            XCTAssertEqual(files, ["/source": Data("ORIGINAL".utf8)], "\(label): the source was deleted or left under its staged name")
            XCTAssertEqual(changes.filter { $0.hasPrefix("delete") }, [], label)
            XCTAssertEqual(read(dst.appendingPathComponent("source")), "ORIGINAL", label)
            let why = reason(report.items.first?.outcome)
            XCTAssertTrue(why.contains("was copied, but its source was kept") && why.contains("Stopped: permission revoked"), "\(label): \(report.items)")
        }
    }

    /// The switches are turned off while a remote delete lists the folder. The file was deleted.
    func testItem3ARemoteDeleteDoesNotDeleteWhenThePermissionIsWithdrawnDuringItsListing() async throws {
        let allowed = Switch()
        let remote = ProbeRemote(files: ["/source": Data("ORIGINAL".utf8)], allowed: allowed, turningOffIn: "list")
        let authority = OperationAuthority(permissions: { AutomationPermissions(mutations: allowed.isOn, unattendedDestructive: allowed.isOn) },
                                           removesUnattended: true)

        let report = await OperationAuthority.$current.withValue(authority) {
            await operations(remote).perform(.delete([.remote(profileID: "r", path: "/source")]))
        }

        let files = await remote.files, changes = await remote.changesAfterTheSwitchWasOff
        XCTAssertEqual(files, ["/source": Data("ORIGINAL".utf8)])
        XCTAssertEqual(changes, [])
        XCTAssertTrue(reason(report.items.first?.outcome).contains("Stopped: permission revoked"), "\(report.items)")
    }

    /// The switches are turned off while the warning before an unproven FTP rename is open, and
    /// the user answers Continue. The rename was carried out.
    func testItem3AnUnprovenRenameIsNotCarriedOutWhenThePermissionIsWithdrawnWhileItsWarningIsOpen() async throws {
        let allowed = Switch()
        let remote = ProbeRemote(files: ["/source": Data("ORIGINAL".utf8)], allowed: allowed, cannotProveNames: true)
        let authority = OperationAuthority(permissions: { AutomationPermissions(mutations: allowed.isOn, unattendedDestructive: allowed.isOn) })

        let report = await OperationAuthority.$current.withValue(authority) {
            await operations(remote).perform(.rename(.remote(profileID: "r", path: "/source"), to: "renamed"), confirmUnconfirmedName: { _ in
                allowed.turnOff()
                _ = authority.mayActUnattended()
                return true
            })
        }

        let files = await remote.files, changes = await remote.changesAfterTheSwitchWasOff
        XCTAssertEqual(files, ["/source": Data("ORIGINAL".utf8)])
        XCTAssertEqual(changes, [])
        XCTAssertTrue(reason(report.items.first?.outcome).contains("Stopped: permission revoked"), "\(report.items)")
    }

    /// The switches are turned off while the connection to the server is made. The folder was created.
    func testItem3ANewRemoteFolderIsNotCreatedWhenThePermissionIsWithdrawnWhileTheSessionIsMade() async throws {
        let allowed = Switch()
        let remote = ProbeRemote(files: [:], allowed: allowed)
        let authority = OperationAuthority(permissions: { AutomationPermissions(mutations: allowed.isOn, unattendedDestructive: allowed.isOn) })
        let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in
            allowed.turnOff()
            return remote
        }))

        let report = await OperationAuthority.$current.withValue(authority) {
            await operations.perform(.createDirectory(named: "new", in: .remote(profileID: "r", path: "/")))
        }

        let changes = await remote.changesAfterTheSwitchWasOff
        XCTAssertEqual(changes, [])
        XCTAssertTrue(reason(report.items.first?.outcome).contains("Stopped: permission revoked"), "\(report.items)")
    }

    // MARK: 4. A staged file that stays is named

    /// A copy onto an existing local file: once the copy has begun, the destination folder
    /// becomes read-only. The replacement cannot be put in place, its staged file cannot be
    /// removed, and the failure named only the destination.
    func testItem4ALocalOverwriteThatCannotBePublishedNamesTheStagedFileItLeaves() async throws {
        let dir = try folder("local-overwrite")
        let incoming = root.appendingPathComponent("incoming"), target = dir.appendingPathComponent("target")
        try Data(repeating: 65, count: 1_048_576).write(to: incoming)
        try Data("KEEP".utf8).write(to: target)

        let report = await LocalFileOperations().perform(.copyItem(source: incoming, destination: target), resolveConflict: { _ in .replace },
                                                         progress: { if $0.completedBytes > 0 { chmod(dir.path, 0o500) } })

        XCTAssertEqual(chmod(dir.path, 0o700), 0)
        XCTAssertEqual(read(target), "KEEP")
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0 != "target" }
        guard case .failed(let reason)? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
        XCTAssertFalse(left.isEmpty, "the fixture no longer leaves a staged file")
        XCTAssertTrue(left.allSatisfy { reason.contains(dir.appendingPathComponent($0).path) }, "left \(left), reported: \(reason)")
    }

    /// A file added to a ZIP archive: once the rewritten archive exists under its staged name,
    /// the archive's folder becomes read-only. The staged archive stayed and was not mentioned.
    func testItem4AnArchiveRewriteThatCannotBePublishedNamesTheStagedFileItLeaves() async throws {
        let dir = try folder("archive-mutation")
        let incoming = root.appendingPathComponent("incoming"), seed = root.appendingPathComponent("seed")
        try Data(repeating: 65, count: 1_048_576).write(to: incoming)
        try Data("seed".utf8).write(to: seed)
        let archive = dir.appendingPathComponent("test.zip")
        _ = try ZipArchiveWriter.create(from: [seed], at: archive)
        let before = try Data(contentsOf: archive)

        let report = await PaneFileOperations(remote: RemotePaneLocationProvider(profiles: []))
            .perform(.copy([.local(incoming)], to: .archive(archiveURL: archive, innerPath: "")), progress: { _ in
                if ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).contains(where: { $0 != "test.zip" }) {
                    chmod(dir.path, 0o500)
                }
            })

        XCTAssertEqual(chmod(dir.path, 0o700), 0)
        XCTAssertEqual(try Data(contentsOf: archive), before)
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0 != "test.zip" }
        guard case .failed(let reason)? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
        XCTAssertFalse(left.isEmpty, "the fixture no longer leaves a staged file")
        XCTAssertTrue(left.allSatisfy { reason.contains(dir.appendingPathComponent($0).path) }, "left \(left), reported: \(reason)")
    }

    // MARK: 5. A staged name fits where the file's own path fits

    /// A file named `x` at a path of 1,000 bytes, which is valid here. Its staged name made the
    /// path 1,035 bytes, the server refused it, and the move copied the file and failed. At
    /// 1,010 bytes a staged name of ten bytes does not fit either, and a shorter one does.
    func testItem5AMoveOfAShortNameAtALongPathCompletes() async throws {
        let server = URL(fileURLWithPath: "/usr/libexec/sftp-server")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: server.path))
        for length in [1000, 1010] {
            let dst = try folder("dst-\(length)")
            let servedRoot = try folder("served-\(length)")
            let served = try deepFolder(in: servedRoot, pathLength: length - 2)
            let source = served.appendingPathComponent("x")
            XCTAssertEqual(source.path.utf8.count, length)
            try Data("KEEP".utf8).write(to: source)
            let profile = RemoteConnectionProfile(id: "r", host: "127.0.0.1", username: "fixture", protocolKind: .sftp, initialPath: servedRoot.path)
            let client = SFTPClient(profile: profile, transport: SFTPProcessTransport(executableURL: server, arguments: ["-d", servedRoot.path]))
            let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in client }))

            let report = await operations.perform(.move([.remote(profileID: "r", path: source.path)], to: .local(dst)))
            await client.disconnect()

            XCTAssertEqual(report.items.map(\.outcome), [.completed], "\(length): \(report.items)")
            XCTAssertEqual(read(dst.appendingPathComponent("x")), "KEEP", "\(length)")
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: served.path), [], "\(length): the source or a staged file stayed on the server")
        }
    }
}

/// Removes the folder `name` in `parent` and everything below it through descriptors and
/// single names, which works at any depth. `parent` is a fixture folder the test created.
func removeDeepFolder(named name: String, in parent: URL) {
    func remove(_ name: String, in parent: Int32) {
        let folder = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard folder >= 0, let listing = fdopendir(folder) else {
            if folder >= 0 { close(folder) }
            return
        }
        var children: [(name: String, isFolder: Bool)] = []
        while let entry = readdir(listing) {
            let child = withUnsafePointer(to: &entry.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: 256) { String(cString: $0) } }
            if child != ".", child != ".." { children.append((child, entry.pointee.d_type == DT_DIR)) }
        }
        for child in children {
            if child.isFolder { remove(child.name, in: folder) } else { unlinkat(folder, child.name, 0) }
        }
        closedir(listing)
        unlinkat(parent, name, AT_REMOVEDIR)
    }
    let descriptor = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    guard descriptor >= 0 else { return }
    remove(name, in: descriptor)
    close(descriptor)
}

/// A chain of folders below `root` whose last one has a path of exactly `pathLength` bytes.
func deepFolder(in root: URL, pathLength: Int) throws -> URL {
    var folder = root
    while folder.path.utf8.count < pathLength {
        let room = pathLength - folder.path.utf8.count - 1
        // Never leave a remainder of one byte, which has no room for a name after the slash.
        let count = room > 180 && room < 182 ? 179 : min(180, room)
        folder = folder.appendingPathComponent(String(repeating: "d", count: count), isDirectory: true)
        guard mkdir(folder.path, 0o700) == 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: folder.path, NSUnderlyingErrorKey: POSIXError(.init(rawValue: errno) ?? .EIO)]) }
    }
    return folder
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

/// A remote folder in memory. It records every change it is asked for after `allowed` was
/// turned off, and can turn it off itself inside a call that changes nothing (`turningOffIn`:
/// `list`, or `compare` for the digest and the comparing read), which is where an operation waits.
private actor ProbeRemote: RemoteFileSystem {
    private(set) var files: [String: Data]
    private(set) var changesAfterTheSwitchWasOff: [String] = []
    private let digest: ChecksumAlgorithm?
    private let replacingStagedFileDuringDownload: Data?
    private let holdingDownloadOf: String?
    private let allowed: Switch?
    private let turningOffIn: String?
    private let cannotProveNames: Bool
    private var held = false
    private var gate: CheckedContinuation<Void, Never>?
    var isHolding: Bool { held }

    init(files: [String: Data], digest: ChecksumAlgorithm? = nil, replacingStagedFileDuringDownload: Data? = nil,
         holdingDownloadOf: String? = nil, allowed: Switch? = nil, turningOffIn: String? = nil, cannotProveNames: Bool = false) {
        self.files = files
        self.digest = digest
        self.replacingStagedFileDuringDownload = replacingStagedFileDuringDownload
        self.holdingDownloadOf = holdingDownloadOf
        self.allowed = allowed
        self.turningOffIn = turningOffIn
        self.cannotProveNames = cannotProveNames
    }

    func release() {
        gate?.resume()
        gate = nil
    }

    private func waiting(in call: String) {
        if turningOffIn == call { allowed?.turnOff() }
    }

    private func changing(_ what: String) {
        if allowed?.isOn == false { changesAfterTheSwitchWasOff.append(what) }
    }

    func list(path: String) async throws -> [RemoteEntry] {
        waiting(in: "list")
        return files.keys.filter { ($0 as NSString).deletingLastPathComponent == path }.map {
            RemoteEntry(name: ($0 as NSString).lastPathComponent, isDirectory: false, isSymlink: false,
                        size: UInt64(files[$0]?.count ?? 0), modified: nil, permissions: nil)
        }
    }

    func download(from remotePath: String, to localURL: URL, conflict: RemoteConflictPolicy,
                  progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
        guard let data = files[remotePath] else { throw RemoteFileSystemError.notFound(remotePath) }
        try data.write(to: localURL)
        // Another client takes the staged file away and puts its own under that name.
        if let replacement = replacingStagedFileDuringDownload, files["/saved-original"] == nil {
            files["/saved-original"] = data
            files[remotePath] = replacement
        }
        if remotePath == holdingDownloadOf {
            held = true
            await withCheckedContinuation { gate = $0 }
        }
        return .completed
    }

    func upload(from localURL: URL, to remotePath: String, conflict: RemoteConflictPolicy,
                progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
        changing("upload \(remotePath)")
        files[remotePath] = try Data(contentsOf: localURL)
        return .completed
    }

    func makeDirectory(path: String) async throws { changing("mkdir \(path)") }

    func delete(path: String, isDirectory: Bool) async throws {
        changing("delete \(path)")
        guard files.removeValue(forKey: path) != nil else { throw RemoteFileSystemError.notFound(path) }
    }

    private func move(_ sourcePath: String, to destinationPath: String) throws {
        guard files[destinationPath] == nil else { throw RemoteFileSystemError.conflict(destinationPath) }
        guard let data = files.removeValue(forKey: sourcePath) else { throw RemoteFileSystemError.notFound(sourcePath) }
        files[destinationPath] = data
    }

    func rename(from sourcePath: String, to destinationPath: String) async throws {
        if cannotProveNames { throw RemoteFileSystemError.absenceUnconfirmed(destinationPath) }
        // Giving a source that was set aside its name back is the one change a stopped move still makes.
        if !(sourcePath as NSString).lastPathComponent.hasPrefix(".w") { changing("rename \(sourcePath)") }
        try move(sourcePath, to: destinationPath)
    }

    func renameAcceptingUnconfirmedName(from sourcePath: String, to destinationPath: String) async throws {
        changing("rename \(sourcePath)")
        try move(sourcePath, to: destinationPath)
    }

    func contentDigest(of path: String) async throws -> RemoteContentDigest? {
        guard let digest else { return nil }
        waiting(in: "compare")
        guard let data = files[path] else { throw RemoteFileSystemError.notFound(path) }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("wsc-r8-digest-\(UUID().uuidString)")
        try data.write(to: scratch)
        defer { try? FileManager.default.removeItem(at: scratch) }
        return RemoteContentDigest(algorithm: digest, hexadecimal: try FileChecksums.digest(scratch, algorithm: digest))
    }

    func content(of path: String, equals localURL: URL) async throws -> Bool {
        waiting(in: "compare")
        guard let data = files[path] else { throw RemoteFileSystemError.notFound(path) }
        return try data == Data(contentsOf: localURL)
    }

    func disconnect() async {}
}

/// What the fixes of the eighth review add beyond the reviewed cases; these use what only the
/// fixed commit has.
final class EighthReviewFollowUpTests: XCTestCase {
    private var root: URL!
    private let server = URL(fileURLWithPath: "/usr/libexec/sftp-server")

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: "/tmp/wsc-r8-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDown() {
        guard root.path.hasPrefix("/tmp/wsc-r8-") else { return }
        for name in ["served", "out"] { chmod(root.appendingPathComponent(name).path, 0o700) }
        // The folders of the longest path are beyond what Foundation's removal can name.
        removeDeepFolder(named: "served", in: root)
        try? FileManager.default.removeItem(at: root)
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

    /// A real SFTP server on `served`, whose transport calls `onRequest` with the type of every
    /// request the client sends: that is a wait inside the provider, after its caller's checks.
    private func sftp(_ served: URL, onRequest: @escaping @Sendable (UInt8) -> Void = { _ in }) throws -> (SFTPClient, PaneFileOperations) {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: server.path))
        let profile = RemoteConnectionProfile(id: "r", host: "127.0.0.1", username: "fixture", protocolKind: .sftp, initialPath: served.path)
        let transport = ObservedTransport(base: SFTPProcessTransport(executableURL: server, arguments: ["-d", served.path]), onRequest: onRequest)
        let client = SFTPClient(profile: profile, transport: transport)
        return (client, PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in client })))
    }

    // MARK: The provider asks again after its own waits

    /// The permission is turned off while the client makes its connection, which is after every
    /// check of the operation that called it. No request that changes the server is sent.
    func testTheSFTPClientAsksThePermissionDirectlyBeforeEachRequestThatChangesTheServer() async throws {
        let served = try folder("served")
        let cases: [(String, (SFTPClient, URL) async throws -> Void)] = [
            ("delete", { client, file in try await client.delete(path: file.path, isDirectory: false) }),
            ("rename", { client, file in try await client.rename(from: file.path, to: file.path + ".renamed") }),
            ("replacing rename", { client, file in try await client.renameReplacingFile(from: file.path, to: file.deletingLastPathComponent().appendingPathComponent("other").path) }),
            ("mkdir", { client, file in try await client.makeDirectory(path: file.path + ".dir") }),
            ("upload", { client, file in _ = try await client.upload(from: file, to: file.path + ".uploaded", conflict: .fail) }),
            ("replacing upload", { client, file in _ = try await client.upload(from: file, to: file.deletingLastPathComponent().appendingPathComponent("other").path, conflict: .replace) })
        ]
        for (label, request) in cases {
            let file = served.appendingPathComponent("file"), other = served.appendingPathComponent("other")
            try Data("KEEP".utf8).write(to: file)
            try Data("OTHER".utf8).write(to: other)
            let allowed = Switch()
            // SSH_FXP_INIT is the first thing a new client sends.
            let (client, _) = try sftp(served) { if $0 == 1 { allowed.turnOff() } }
            let authority = OperationAuthority(permissions: { AutomationPermissions(mutations: allowed.isOn, unattendedDestructive: allowed.isOn) },
                                               removesUnattended: true)
            do {
                try await OperationAuthority.$current.withValue(authority) { try await request(client, file) }
                XCTFail("\(label): the request was carried out after the permission was turned off")
            } catch {
                XCTAssertTrue(error is OperationAuthority.Revoked, "\(label): \(error)")
            }
            await client.disconnect()
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: served.path).sorted(), ["file", "other"], label)
            XCTAssertEqual(try String(contentsOf: other, encoding: .utf8), "OTHER", label)
        }
    }

    /// The data of an upload has arrived under its staged name when the permission is turned
    /// off. The file is not published, and the staged upload is deleted.
    func testAnUploadThatWasInFlightIsNotPublishedOnceFileChangesAreOff() async throws {
        let served = try folder("served"), source = root.appendingPathComponent("big.bin")
        try Data(repeating: 65, count: 2 * 1_048_576).write(to: source)
        let allowed = Switch()
        let (client, operations) = try sftp(served)
        let authority = OperationAuthority(permissions: { AutomationPermissions(mutations: allowed.isOn, unattendedDestructive: allowed.isOn) })

        let report = await OperationAuthority.$current.withValue(authority) {
            await operations.perform(.copy([.local(source)], to: .remote(profileID: "r", path: served.path)),
                                     progress: { if $0.bytesCopied > 0 { allowed.turnOff() } })
        }
        await client.disconnect()

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: served.path), [], "the upload was published, or its staged file stayed")
        XCTAssertTrue(reason(report.items.first?.outcome).contains("Stopped: permission revoked"), "\(report.items)")
    }

    // MARK: An overwrite answer nobody gave for the file

    /// A rename onto an existing file on a server, answered by the request's `overwrite` policy.
    /// The destructive switch is turned off while the client looks the two names up.
    func testAPolicysOverwriteOfARemoteRenameIsAskedForAgainDirectlyBeforeTheRequest() async throws {
        let served = try folder("served")
        try Data("NEW".utf8).write(to: served.appendingPathComponent("file"))
        try Data("OLD IRREPLACEABLE".utf8).write(to: served.appendingPathComponent("taken"))
        let allowed = Switch(), lookups = Count()
        // SSH_FXP_LSTAT: the listing uses none, the refused rename one, the replacing rename two.
        let (client, operations) = try sftp(served) { if $0 == 7, lookups.next() == 3 { allowed.turnOff() } }
        let authority = OperationAuthority(permissions: { AutomationPermissions(mutations: true, unattendedDestructive: allowed.isOn) })

        let report = await OperationAuthority.$current.withValue(authority) {
            await operations.perform(PaneOperation.rename(.remote(profileID: "r", path: served.appendingPathComponent("file").path), to: "taken")
                .withConflictPolicy(.overwrite))
        }
        await client.disconnect()

        XCTAssertFalse(allowed.isOn, "the switch was not turned off inside the replacing rename")
        XCTAssertEqual(try String(contentsOf: served.appendingPathComponent("taken"), encoding: .utf8), "OLD IRREPLACEABLE", "\(report.items)")
        XCTAssertEqual(try String(contentsOf: served.appendingPathComponent("file"), encoding: .utf8), "NEW")
        XCTAssertTrue(reason(report.items.first?.outcome).contains("Stopped: permission revoked"), "\(report.items)")
    }

    /// "Apply to all" given while the destructive switch was off never rested on it: it stays
    /// the user's answer for the files that follow.
    func testAnOverwriteAllGivenWhileTheSwitchWasOffStaysInForce() async throws {
        let from = try folder("in"), to = try folder("out")
        for name in ["a", "b", "c"] {
            try Data("NEW \(name)".utf8).write(to: from.appendingPathComponent(name))
            try Data("OLD \(name)".utf8).write(to: to.appendingPathComponent(name))
        }
        let asked = Count()
        let authority = OperationAuthority(permissions: { AutomationPermissions(mutations: true, unattendedDestructive: false) })

        let report = await OperationAuthority.$current.withValue(authority) {
            await PaneFileOperations(remote: RemotePaneLocationProvider(profiles: []))
                .perform(.copy(["a", "b", "c"].map { .local(from.appendingPathComponent($0)) }, to: .local(to)),
                         resolveConflict: { _ in _ = asked.next(); return .replaceAll })
        }

        XCTAssertEqual(report.items.map(\.outcome), [.completed, .completed, .completed], "\(report.items)")
        XCTAssertEqual(asked.next(), 2, "the user was asked more than once")
        XCTAssertEqual(try ["a", "b", "c"].map { try String(contentsOf: to.appendingPathComponent($0), encoding: .utf8) }, ["NEW a", "NEW b", "NEW c"])
    }

    // MARK: Staged files that stay are named

    /// An upload whose folder on the server becomes read-only while the data arrives: the
    /// staged upload can be neither published nor deleted, and the failure says where it is.
    func testAnUploadThatCanBeNeitherPublishedNorRemovedNamesItsStagedFile() async throws {
        let served = try folder("served"), source = root.appendingPathComponent("big.bin")
        try Data(repeating: 65, count: 2 * 1_048_576).write(to: source)
        let (client, operations) = try sftp(served)

        let report = await operations.perform(.copy([.local(source)], to: .remote(profileID: "r", path: served.path)),
                                              progress: { if $0.bytesCopied > 0 { chmod(served.path, 0o500) } })
        await client.disconnect()

        XCTAssertEqual(chmod(served.path, 0o700), 0)
        let left = try FileManager.default.contentsOfDirectory(atPath: served.path)
        XCTAssertEqual(left.count, 1, "the fixture no longer leaves a staged upload: \(left)")
        let why = reason(report.items.first?.outcome)
        XCTAssertTrue(left.allSatisfy { why.contains(served.appendingPathComponent($0).path) }, "left \(left), reported: \(why)")
    }

    /// An extraction whose destination becomes read-only while the archive is unpacked into its
    /// staging folder there: the folder cannot be removed, and the failure says where it is.
    /// An operation that was stopped removes its staging folder all the same.
    func testAnExtractionNamesAStagingFolderItCannotRemoveAndRemovesItWhenItWasStopped() async throws {
        let payload = root.appendingPathComponent("payload.bin"), archive = root.appendingPathComponent("a.zip")
        try Data(repeating: 65, count: 1_048_576).write(to: payload)
        _ = try ZipArchiveWriter.create(from: [payload], at: archive)
        let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: []))
        let extract = PaneOperation.copy([.archive(archiveURL: archive, path: "payload.bin")], to: .local(root.appendingPathComponent("out")))

        var out = try folder("out")
        var report = await operations.perform(extract, progress: { _ in chmod(out.path, 0o500) })
        XCTAssertEqual(chmod(out.path, 0o700), 0)
        let left = try FileManager.default.contentsOfDirectory(atPath: out.path)
        XCTAssertEqual(left.count, 1, "the fixture no longer leaves a staging folder: \(left)")
        let why = reason(report.items.first?.outcome)
        XCTAssertTrue(left.allSatisfy { why.contains(out.appendingPathComponent($0).path) }, "left \(left), reported: \(why)")

        try FileManager.default.removeItem(at: out)
        out = try folder("out")
        let allowed = Switch()
        let authority = OperationAuthority(permissions: { AutomationPermissions(mutations: allowed.isOn, unattendedDestructive: allowed.isOn) })
        report = await OperationAuthority.$current.withValue(authority) {
            await operations.perform(extract.protecting(ProtectedLocations(homeDirectory: root.appendingPathComponent("home").path)),
                                     progress: { _ in allowed.turnOff() })
        }
        XCTAssertFalse(allowed.isOn)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path), [], "a stopped extraction left its staging folder: \(report.items)")
        XCTAssertTrue(reason(report.items.first?.outcome).contains("Stopped: permission revoked"), "\(report.items)")
    }

    // MARK: A path the staged name cannot fit

    /// A one-byte name at the longest path this system takes: no staged name fits next to it.
    /// The move copies, keeps the source, and says so.
    func testAMoveWhoseStagedNameCannotFitCopiesKeepsTheSourceAndSaysSo() async throws {
        let dst = try folder("dst"), servedRoot = try folder("served")
        // `/tmp` is a link to `/private/tmp`, which the system counts: 1,016 bytes is the most.
        let served = try deepFolder(in: servedRoot, pathLength: 1014)
        let source = served.appendingPathComponent("x")
        try Data("KEEP".utf8).write(to: source)
        let longer = open(served.appendingPathComponent(".a").path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        if longer >= 0 { close(longer) }
        try XCTSkipUnless(longer < 0 && errno == ENAMETOOLONG, "this system takes a path one byte longer than \(source.path.utf8.count) bytes")
        let (client, operations) = try sftp(servedRoot)

        let report = await operations.perform(.move([.remote(profileID: "r", path: source.path)], to: .local(dst)))
        await client.disconnect()

        XCTAssertEqual(try String(contentsOf: dst.appendingPathComponent("x"), encoding: .utf8), "KEEP")
        // Foundation's listing needs room after the path that this folder does not have.
        var names: [String] = []
        let listing = try XCTUnwrap(opendir(served.path))
        while let entry = readdir(listing) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: 256) { String(cString: $0) } }
            if name != ".", name != ".." { names.append(name) }
        }
        closedir(listing)
        XCTAssertEqual(names, ["x"], "the source was removed, or a staged file stayed")
        XCTAssertTrue(reason(report.items.first?.outcome).contains("“x” was copied, but its source was kept: this server could not set it aside for the move."),
                      "\(report.items)")
    }
}

private final class Count: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.lock(); defer { lock.unlock() }; value += 1; return value }
}

/// Reports the type of every SFTP request before it is sent.
private final class ObservedTransport: SFTPByteTransport, @unchecked Sendable {
    private let base: any SFTPByteTransport
    private let onRequest: @Sendable (UInt8) -> Void
    var stderrText: String { base.stderrText }

    init(base: any SFTPByteTransport, onRequest: @escaping @Sendable (UInt8) -> Void) {
        self.base = base
        self.onRequest = onRequest
    }

    func start() async throws { try await base.start() }
    func close() async { await base.close() }
    func readPacket() async throws -> SFTPPacket { try await base.readPacket() }
    func writePacket(_ packet: Data) async throws {
        // length (4), type (1).
        if packet.count > 4 { onRequest(packet[packet.startIndex + 4]) }
        try await base.writePacket(packet)
    }
}
