import Foundation
import XCTest
@testable import WscommanderCore

final class PaneLocationTests: XCTestCase {
    func testLocalZipEntryRoutesToVirtualRootAndArchiveParentExits() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("payload".utf8).write(to: source.appendingPathComponent("file.txt"))
        let zip = root.appendingPathComponent("bundle.zip")
        _ = try ZipArchiveWriter.create(from: [source], at: zip)

        let local = LocalPaneLocationProvider()
        let rows = try await local.list(.local(root))
        let entry = try XCTUnwrap(rows.entries.first { $0.name == "bundle.zip" })
        let archiveLocation = try XCTUnwrap(local.childLocation(for: entry, in: .local(root)))
        XCTAssertEqual(archiveLocation, .archive(archiveURL: zip, innerPath: ""))
        var navigation = PaneNavigation(location: archiveLocation, home: .local(root))
        let parent = try XCTUnwrap(navigation.prepare(.up))
        XCTAssertEqual(parent.destination, .local(root))
        try navigation.commit(parent)
        XCTAssertEqual(navigation.location, .local(root))
    }

    func testArchiveListingCapabilitiesAndCacheInvalidation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("one".utf8).write(to: folder.appendingPathComponent("one.txt"))
        let zip = root.appendingPathComponent("files.zip")
        _ = try ZipArchiveWriter.create(from: [folder], at: zip)
        let provider = ArchivePaneLocationProvider()
        let listing = try await provider.list(.archive(archiveURL: zip, innerPath: "src"))
        XCTAssertEqual(listing.capabilities, [])
        XCTAssertEqual(listing.entries.map(\.name), ["one.txt"])
        XCTAssertEqual(listing.entries.first?.size, 3)

        let old = try await provider.list(.archive(archiveURL: zip, innerPath: "src"))
        try Data("two-longer".utf8).write(to: folder.appendingPathComponent("one.txt"))
        try FileManager.default.removeItem(at: zip)
        _ = try ZipArchiveWriter.create(from: [folder], at: zip)
        let changed = try await provider.list(.archive(archiveURL: zip, innerPath: "src"))
        XCTAssertNotEqual(old.entries.first?.size, changed.entries.first?.size)
    }

    func testRemoteParentNormalizationAndTypedWorkspaceV6HasNoSecrets() throws {
        let profile = RemoteConnectionProfile(id: "profile-1", host: "example.test", username: "user", protocolKind: .sftp)
        let remote = RemotePaneLocationProvider(profiles: [profile]) { _ in StubRemoteFileSystem() }
        XCTAssertEqual(remote.parent(of: .remote(profileID: profile.id, path: "/a/b/../c/")), .remote(profileID: profile.id, path: "/a"))
        XCTAssertNil(remote.parent(of: .remote(profileID: profile.id, path: "/../../")))

        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let archiveURL = URL(fileURLWithPath: "/tmp/secret-archive.zip")
        let state = WorkspaceState(leftLocation: .archive(archiveURL: archiveURL, innerPath: "docs"),
                                   rightLocation: .remote(profileID: profile.id, path: "/home/user"),
                                   leftTabLocations: [.local(URL(fileURLWithPath: "/tmp")), .archive(archiveURL: archiveURL, innerPath: "docs")],
                                   rightTabLocations: [.remote(profileID: profile.id, path: "/home/user")],
                                   recentLocations: [.remote(profileID: profile.id, path: "/home/user")],
                                   leftActiveTabIndex: 1)
        let store = WorkspaceStore(fileURL: file)
        try store.save(state)
        let restored = try store.load()
        XCTAssertEqual(restored.leftTabLocations, state.leftTabLocations)
        XCTAssertEqual(restored.rightTabLocations, state.rightTabLocations)
        XCTAssertEqual(restored.recentLocations, state.recentLocations)
        let json = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        XCTAssertTrue(json.contains("profile-1"))
        XCTAssertFalse(json.contains("password"))
        XCTAssertFalse(json.contains("secret-value"))
    }

    func testWorkspaceV5MigratesPathsToLocalLocations() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let json: [String: Any] = [
            "version": 5, "leftPath": "/tmp/left", "rightPath": "/tmp/right",
            "leftTabPaths": ["/tmp/left", "/tmp/left2"], "rightTabPaths": ["/tmp/right"],
            "leftActiveTabIndex": 0, "rightActiveTabIndex": 0,
            "leftSort": "nameAscending", "rightSort": "dateDescending", "recentPaths": ["/tmp/recent"]
        ]
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        let result = try WorkspaceStore(fileURL: file).load()
        XCTAssertEqual(result.leftTabLocations, [.local(URL(fileURLWithPath: "/tmp/left", isDirectory: true)), .local(URL(fileURLWithPath: "/tmp/left2", isDirectory: true))])
        XCTAssertEqual(result.rightTabLocations, [.local(URL(fileURLWithPath: "/tmp/right", isDirectory: true))])
        XCTAssertEqual(result.recentLocations, [.local(URL(fileURLWithPath: "/tmp/recent", isDirectory: true))])
    }
    func testPaneOperationQueueCopiesLocalBytesAndCompletesWaiter() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let sourceDirectory = root.appendingPathComponent("source", isDirectory: true)
        let destination = root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = sourceDirectory.appendingPathComponent("data.bin")
        let payload = Data((0..<400_000).map { UInt8($0 % 251) })
        try payload.write(to: source)
        let profile = RemoteConnectionProfile(id: "unused", host: "unused", username: "unused")
        let remote = RemotePaneLocationProvider(profiles: [profile]) { _ in StubRemoteFileSystem() }
        let queue = FileOperationQueue(paneOperations: PaneFileOperations(remote: remote))
        let id = await queue.enqueue(.copy([.local(source)], to: .local(destination)))
        await queue.waitUntilFinished(id)
        let rows = await queue.paneSnapshot()?.operations
        XCTAssertEqual(rows?.first?.state, .completed)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("data.bin")), payload)
    }

    func testNavigationPrepareDoesNotMutateAndRejectsStalePlan() throws {
        let root = URL(fileURLWithPath: "/tmp/navigation", isDirectory: true)
        var navigation = PaneNavigation(location: .local(root), home: .local(root))
        let plan = try XCTUnwrap(navigation.prepare(.openLocation(.remote(profileID: "p", path: "/home"))))
        XCTAssertEqual(navigation.location, .local(root))
        let another = try XCTUnwrap(navigation.prepare(.openLocation(.local(URL(fileURLWithPath: "/tmp/other", isDirectory: true)))))
        try navigation.commit(another)
        XCTAssertThrowsError(try navigation.commit(plan)) { error in
            XCTAssertEqual(error as? NavigationError, .stalePlan)
        }
    }
    func testArchiveExtractsToLocalAndReadOnlyOperationsAreUnsupported() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let input = root.appendingPathComponent("input", isDirectory: true)
        try FileManager.default.createDirectory(at: input, withIntermediateDirectories: true)
        let archiveSource = input.appendingPathComponent("tree", isDirectory: true)
        try FileManager.default.createDirectory(at: archiveSource, withIntermediateDirectories: true)
        let payloadURL = archiveSource.appendingPathComponent("payload.txt")
        try Data("archive extraction".utf8).write(to: payloadURL)
        let archiveURL = root.appendingPathComponent("tree.zip")
        _ = try ZipArchiveWriter.create(from: [archiveSource], at: archiveURL)
        let destination = root.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let profile = RemoteConnectionProfile(id: "profile", host: "example.test", username: "user")
        let remote = RemotePaneLocationProvider(profiles: [profile]) { _ in StubRemoteFileSystem() }
        let queue = FileOperationQueue(paneOperations: PaneFileOperations(remote: remote))
        let archivedRef = PaneEntryReference.archive(archiveURL: archiveURL, path: "tree")
        let extractID = await queue.enqueue(.extract([archivedRef], to: .local(destination)))
        await queue.waitUntilFinished(extractID)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("tree/payload.txt")), Data("archive extraction".utf8))

        let delete = await queue.enqueue(.delete([archivedRef]))
        await queue.waitUntilFinished(delete)
        let deleteOutcome = await queue.paneSnapshot()?.operations.first { $0.id == delete }?.report?.items.first?.outcome
        if case .unsupported = deleteOutcome {} else { XCTFail("Archive delete must be rejected as read-only") }

        let copyIntoArchive = await queue.enqueue(.copy([.local(payloadURL)], to: .archive(archiveURL: archiveURL, innerPath: "")))
        await queue.waitUntilFinished(copyIntoArchive)
        let unsupported = await queue.paneSnapshot()?.operations.first { $0.id == copyIntoArchive }?.report?.items.first?.outcome
        if case .unsupported = unsupported {} else { XCTFail("Copying into an archive must be explicitly unsupported") }
    }
    func testLateRemoteConflictNeedsExplicitReplaceBeforeRetry() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.bin")
        try Data("source".utf8).write(to: source)
        let profile = RemoteConnectionProfile(id: "race-profile", host: "example.test", username: "user")
        let racingFileSystem = RaceRemoteFileSystem()
        let provider = RemotePaneLocationProvider(profiles: [profile]) { _ in racingFileSystem }
        let queue = FileOperationQueue(paneOperations: PaneFileOperations(remote: provider), resolveConflict: { _ in .replace })
        let id = await queue.enqueue(.copy([.local(source)], to: .remote(profileID: profile.id, path: "/destination")))
        await queue.waitUntilFinished(id)
        let row = await queue.paneSnapshot()?.operations.first { $0.id == id }
        XCTAssertEqual(row?.state, .completed)
        let policies = await racingFileSystem.uploadPolicies()
        XCTAssertEqual(policies, [.fail, .replace])
    }
}

private struct StubRemoteFileSystem: RemoteFileSystem {
    func list(path: String) async throws -> [RemoteEntry] { [] }
    func download(from remotePath: String, to localURL: URL, conflict: RemoteConflictPolicy, progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome { .completed }
    func upload(from localURL: URL, to remotePath: String, conflict: RemoteConflictPolicy, progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome { .completed }
    func makeDirectory(path: String) async throws {}
    func delete(path: String, isDirectory: Bool) async throws {}
    func rename(from sourcePath: String, to destinationPath: String) async throws {}
    func disconnect() async {}
}
private actor RaceRemoteFileSystem: RemoteFileSystem {
    private var policies: [RemoteConflictPolicy] = []
    func list(path: String) async throws -> [RemoteEntry] { [] }
    func download(from remotePath: String, to localURL: URL, conflict: RemoteConflictPolicy,
                  progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome { .completed }
    func upload(from localURL: URL, to remotePath: String, conflict: RemoteConflictPolicy,
                progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
        policies.append(conflict)
        if conflict == .fail && policies.count == 1 { throw RemoteFileSystemError.conflict(remotePath) }
        return .completed
    }
    func makeDirectory(path: String) async throws {}
    func delete(path: String, isDirectory: Bool) async throws {}
    func rename(from sourcePath: String, to destinationPath: String) async throws {}
    func disconnect() async {}
    func uploadPolicies() -> [RemoteConflictPolicy] { policies }
}
