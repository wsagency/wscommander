import Compression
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
        XCTAssertEqual(listing.capabilities, .localWritable)
        XCTAssertEqual(listing.entries.map(\.name), ["one.txt"])
        XCTAssertEqual(listing.entries.first?.size, 3)

        let old = try await provider.list(.archive(archiveURL: zip, innerPath: "src"))
        try Data("two-longer".utf8).write(to: folder.appendingPathComponent("one.txt"))
        try FileManager.default.removeItem(at: zip)
        _ = try ZipArchiveWriter.create(from: [folder], at: zip)
        let changed = try await provider.list(.archive(archiveURL: zip, innerPath: "src"))
        XCTAssertNotEqual(old.entries.first?.size, changed.entries.first?.size)
    }
    func testTarArchiveProviderListsAndNavigatesUstarEntries() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        let nested = source.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("tar pane bytes".utf8).write(to: nested.appendingPathComponent("item.txt"))
        let tarURL = root.appendingPathComponent("fixture.tar")
        _ = try TarArchiveWriter.create(from: [source], at: tarURL, options: ArchivePackOptions(format: .tar))

        let provider = ArchivePaneLocationProvider()
        let rows = try await provider.list(.archive(archiveURL: tarURL, innerPath: "source"))
        XCTAssertEqual(rows.entries.map(\.name), ["nested"])
        let child = try XCTUnwrap(provider.childLocation(for: rows.entries[0],
                                                         in: .archive(archiveURL: tarURL, innerPath: "source")))
        XCTAssertEqual(child, .archive(archiveURL: tarURL, innerPath: "source/nested"))
        let nestedRows = try await provider.list(child)
        XCTAssertEqual(nestedRows.entries.map(\.name), ["item.txt"])
        XCTAssertEqual(nestedRows.entries.first?.size, UInt64("tar pane bytes".utf8.count))
    }
    func testTarGzipArchiveProviderAndQueuedExtraction() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        let payload = Data("compressed archive bytes".utf8)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try payload.write(to: source.appendingPathComponent("item.txt"))
        let archiveURL = root.appendingPathComponent("bundle.tar.gz")
        do {
            _ = try ProcessGroupRunner.run(executable: "/usr/bin/tar",
                                       arguments: ["-czf", archiveURL.path, "--disable-copyfile",
                                                   "-C", root.path, "source"])
        } catch {
            throw XCTSkip("The host /usr/bin/tar cannot generate a gzip TAR fixture: \(error.localizedDescription)")
        }
        XCTAssertEqual(try ArchiveFormat.detect(at: archiveURL), .tarGzip)
        let provider = ArchivePaneLocationProvider()
        let rootListing = try await provider.list(.archive(archiveURL: archiveURL, innerPath: ""))
        XCTAssertEqual(rootListing.entries.map(\.name), ["source"])

        let destination = root.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let remote = RemotePaneLocationProvider(profiles: []) { _ in StubRemoteFileSystem() }
        let queue = FileOperationQueue(paneOperations: PaneFileOperations(remote: remote))
        let operationID = await queue.enqueue(.extract(
            [.archive(archiveURL: archiveURL, path: "source")],
            to: .local(destination)
        ))
        await queue.waitUntilFinished(operationID)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("source/item.txt")), payload)
    }
    func testQueuedCopyOfSelectedTarGzipFileExtractsBytesToDestination() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        let payload = Data("selected compressed archive bytes".utf8)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try payload.write(to: source.appendingPathComponent("item.txt"))
        let archiveURL = root.appendingPathComponent("bundle.tar.gz")
        _ = try ProcessGroupRunner.run(
            executable: "/usr/bin/tar",
            arguments: ["-czf", archiveURL.path, "--disable-copyfile", "-C", root.path, "source"]
        )
        let destination = root.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let remote = RemotePaneLocationProvider(profiles: []) { _ in StubRemoteFileSystem() }
        let queue = FileOperationQueue(paneOperations: PaneFileOperations(remote: remote))
        let operationID = await queue.enqueue(.copy(
            [.archive(archiveURL: archiveURL, path: "source/item.txt")],
            to: .local(destination)
        ))
        await queue.waitUntilFinished(operationID)
        let snapshot = await queue.paneSnapshot()
        XCTAssertEqual(snapshot?.operations.first(where: { $0.id == operationID })?.state, .completed)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("item.txt")), payload)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), ["item.txt"])
    }

    func testSingleFileGzipStreamIsPresentedAndExtractedAsVirtualFile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let payload = Data(String(repeating: "stream payload ", count: 800).utf8)
        let source = root.appendingPathComponent("notes.txt")
        try payload.write(to: source)
        let gzipURL = root.appendingPathComponent("notes.txt.gz")
        try ProcessGroupRunner.runToFile(executable: "/usr/bin/gzip", arguments: ["-c", source.path], outputURL: gzipURL)

        let provider = ArchivePaneLocationProvider()
        let location = PaneLocation.archive(archiveURL: gzipURL, innerPath: "")
        let listing = try await provider.list(location)
        XCTAssertEqual(listing.entries.map(\.name), ["notes.txt"])
        let destination = root.appendingPathComponent("unpacked", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let remote = RemotePaneLocationProvider(profiles: []) { _ in StubRemoteFileSystem() }
        let queue = FileOperationQueue(paneOperations: PaneFileOperations(remote: remote))
        let id = await queue.enqueue(.extract(
            [.archive(archiveURL: gzipURL, path: "notes.txt")],
            to: .local(destination)
        ))
        await queue.waitUntilFinished(id)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("notes.txt")), payload)
    }
    func testStandaloneXZAndBzip2StreamsListAndExtractVirtualFiles() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let payload = Data(String(repeating: "compressed stream fixture ", count: 128).utf8)
        let source = root.appendingPathComponent("notes.txt")
        try payload.write(to: source)
        let xzURL = root.appendingPathComponent("notes.txt.xz")
        var encoded = [UInt8](repeating: 0, count: payload.count + 4096)
        let encodedCount = payload.withUnsafeBytes { sourceBytes in
            encoded.withUnsafeMutableBufferPointer { destinationBytes in
                compression_encode_buffer(
                    destinationBytes.baseAddress!, destinationBytes.count,
                    sourceBytes.baseAddress!.assumingMemoryBound(to: UInt8.self), sourceBytes.count,
                    nil, COMPRESSION_LZMA
                )
            }
        }
        guard encodedCount > 0 else { throw XCTSkip("Compression could not create an LZMA fixture.") }
        try Data(encoded.prefix(encodedCount)).write(to: xzURL)

        let bzip2 = "/usr/bin/bzip2"
        guard FileManager.default.isExecutableFile(atPath: bzip2) else {
            throw XCTSkip("The host does not provide /usr/bin/bzip2.")
        }
        let bzip2URL = root.appendingPathComponent("notes.txt.bz2")
        try ProcessGroupRunner.runToFile(executable: bzip2, arguments: ["-c", source.path], outputURL: bzip2URL)

        let provider = ArchivePaneLocationProvider()
        for (format, archiveURL) in [(ArchiveFormat.xz, xzURL), (.bzip2, bzip2URL)] {
            XCTAssertEqual(try ArchiveFormat.detect(at: archiveURL), format)
            let listing = try await provider.list(.archive(archiveURL: archiveURL, innerPath: ""))
            XCTAssertEqual(listing.entries.map(\.name), ["notes.txt"])
            let destination = root.appendingPathComponent("unpacked-\(format.rawValue)", isDirectory: true)
            let reader = try CompressedStreamArchiveReader(url: archiveURL, format: format)
            _ = try reader.extract(nil, to: destination, conflict: .fail, progress: nil)
            XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("notes.txt")), payload)
        }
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
    func testNestedArchiveMaterializationReturnsToContainingArchiveAndPersistsOuterLocation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let innerSource = root.appendingPathComponent("inner-source", isDirectory: true)
        try FileManager.default.createDirectory(at: innerSource, withIntermediateDirectories: true)
        try Data("nested archive bytes".utf8).write(to: innerSource.appendingPathComponent("inside.txt"))
        let outerContents = root.appendingPathComponent("outer-contents", isDirectory: true)
        try FileManager.default.createDirectory(at: outerContents, withIntermediateDirectories: true)
        let nestedURL = outerContents.appendingPathComponent("inner.zip")
        _ = try ZipArchiveWriter.create(from: [innerSource], at: nestedURL)
        let outerURL = root.appendingPathComponent("outer.zip")
        _ = try ZipArchiveWriter.create(from: [outerContents], at: outerURL)

        let extractedNestedURL = try await NestedArchiveCache.shared.openNestedArchive(
            outerURL: outerURL, entryPath: "outer-contents/inner.zip"
        )
        defer { Task { await NestedArchiveCache.shared.cleanup() } }
        let provider = ArchivePaneLocationProvider()
        let listing = try await provider.list(.archive(archiveURL: extractedNestedURL, innerPath: ""))
        XCTAssertEqual(listing.entries.map(\.name), ["inner-source"])
        XCTAssertEqual(provider.parent(of: .archive(archiveURL: extractedNestedURL, innerPath: "")),
                       .archive(archiveURL: outerURL, innerPath: "outer-contents"))
        XCTAssertEqual(NestedArchiveCache.containingEntryName(for: extractedNestedURL), "inner.zip")
        var navigation = PaneNavigation(
            location: .archive(archiveURL: extractedNestedURL, innerPath: ""),
            home: .local(root)
        )
        let up = try XCTUnwrap(navigation.prepare(.up))
        XCTAssertEqual(up.destination, .archive(archiveURL: outerURL, innerPath: "outer-contents"))
        try navigation.commit(up)
        XCTAssertEqual(navigation.location, .archive(archiveURL: outerURL, innerPath: "outer-contents"))

        let nestedLocation = PaneLocation.archive(archiveURL: extractedNestedURL, innerPath: "inner-source")
        let workspaceURL = root.appendingPathComponent("workspace.json")
        let store = WorkspaceStore(fileURL: workspaceURL)
        try store.save(WorkspaceState(leftLocation: nestedLocation, rightLocation: .local(root),
                                      leftTabLocations: [nestedLocation], rightTabLocations: [.local(root)]))
        XCTAssertEqual(try store.load().leftLocation, .archive(archiveURL: outerURL, innerPath: "outer-contents"))
    }
    func testPaneTabReorderPreservesActiveTabAndPersistsOrder() throws {
        let a = PaneLocation.local(URL(fileURLWithPath: "/tmp/a"))
        let b = PaneLocation.local(URL(fileURLWithPath: "/tmp/b"))
        let c = PaneLocation.local(URL(fileURLWithPath: "/tmp/c"))
        var tabs = PaneTabs(locations: [a, b, c], activeIndex: 1, home: a)
        XCTAssertTrue(tabs.moveTab(from: 0, to: 2))
        XCTAssertEqual(tabs.navigations.map(\.location), [b, c, a])
        XCTAssertEqual(tabs.activeIndex, 0)
        let state = WorkspaceState(leftLocation: b, rightLocation: a,
                                   leftTabLocations: tabs.navigations.map(\.location),
                                   leftActiveTabIndex: tabs.activeIndex)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try WorkspaceStore(fileURL: file).save(state)
        XCTAssertEqual(try WorkspaceStore(fileURL: file).load().leftTabLocations, [b, c, a])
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

    func testQueuedPackCreatesArchiveAndReportsByteProgress() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("queued-pack.txt")
        let content = Data("queued pack payload".utf8)
        try content.write(to: source)
        let archiveURL = root.appendingPathComponent("queued-pack.zip")
        let queue = makePackQueue()

        let id = await queue.enqueue(.pack([.local(source)], named: archiveURL.lastPathComponent, into: .local(root),
                                           options: ArchivePackOptions(format: .zip, compressionMethod: .deflate)))
        await queue.waitUntilFinished(id)

        let snapshot = await queue.paneSnapshot()
        let operation = try XCTUnwrap(snapshot?.operations.first { $0.id == id })
        XCTAssertEqual(operation.state, .completed)
        XCTAssertEqual(operation.progress.bytesCopied, Int64(content.count))
        XCTAssertEqual(try ZipArchive(url: archiveURL).entries.map(\.path), ["queued-pack.txt"])
    }
    func testQueuedTarPackMovesFilesOnlyAfterSuccessfulArchiveCommit() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("move-me.txt")
        let payload = Data("tar move payload".utf8)
        try payload.write(to: source)
        let archiveURL = root.appendingPathComponent("moved.tar")
        let queue = makePackQueue()
        let id = await queue.enqueue(.pack(
            [.local(source)], named: archiveURL.lastPathComponent, into: .local(root),
            options: ArchivePackOptions(format: .tar, moveSources: true)
        ))
        await queue.waitUntilFinished(id)

        let operation = await queue.paneSnapshot()?.operations.first { $0.id == id }
        XCTAssertEqual(operation?.state, .completed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try ArchiveFormat.detect(at: archiveURL), .tar)
        let archive = try TarArchive(url: archiveURL)
        let destination = root.appendingPathComponent("verified", isDirectory: true)
        _ = try archive.extract(nil, to: destination, conflict: .fail, progress: nil)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("move-me.txt")), payload)
    }
    func testMovePackPreservesDirectoriesWhenSubdirectoriesAreExcluded() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        let nested = source.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("must remain".utf8).write(to: nested.appendingPathComponent("payload.txt"))
        let archiveURL = root.appendingPathComponent("source.tar")
        let queue = makePackQueue()
        let id = await queue.enqueue(.pack(
            [.local(source)], named: archiveURL.lastPathComponent, into: .local(root),
            options: ArchivePackOptions(
                format: .tar, moveSources: true, includeSubdirectories: false
            )
        ))
        await queue.waitUntilFinished(id)

        let operation = await queue.paneSnapshot()?.operations.first { $0.id == id }
        XCTAssertEqual(operation?.state, .completed)
        XCTAssertEqual(try TarArchive(url: archiveURL).entries.map(\.path), ["source/"])
        XCTAssertEqual(try Data(contentsOf: nested.appendingPathComponent("payload.txt")), Data("must remain".utf8))
    }


    func testQueuedPackCanCreateOneArchivePerSelectedItem() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("first.txt")
        let second = root.appendingPathComponent("second.txt")
        try Data("first".utf8).write(to: first)
        try Data("second".utf8).write(to: second)
        let queue = makePackQueue()
        let id = await queue.enqueue(.pack(
            [.local(first), .local(second)], named: "ignored.zip", into: .local(root),
            options: ArchivePackOptions(format: .zip, separateArchives: true)
        ))
        await queue.waitUntilFinished(id)

        let operation = await queue.paneSnapshot()?.operations.first { $0.id == id }
        XCTAssertEqual(operation?.state, .completed)
        XCTAssertEqual(try ZipArchive(url: root.appendingPathComponent("first.txt.zip")).entries.map(\.path), ["first.txt"])
        XCTAssertEqual(try ZipArchive(url: root.appendingPathComponent("second.txt.zip")).entries.map(\.path), ["second.txt"])
    }

    func testQueuedUnpackAppliesFileMaskAndSeparateArchiveDirectories() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let zipSource = root.appendingPathComponent("zip-source", isDirectory: true)
        let tarSource = root.appendingPathComponent("tar-source", isDirectory: true)
        for folder in [zipSource, tarSource] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data("selected".utf8).write(to: folder.appendingPathComponent("keep.txt"))
            try Data("excluded".utf8).write(to: folder.appendingPathComponent("skip.bin"))
        }
        let zipURL = root.appendingPathComponent("first.zip")
        let tarURL = root.appendingPathComponent("second.tar")
        _ = try ZipArchiveWriter.create(from: [zipSource], at: zipURL)
        _ = try TarArchiveWriter.create(
            from: [tarSource], at: tarURL, options: ArchivePackOptions(format: .tar)
        )
        let destination = root.appendingPathComponent("unpacked", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let queue = makePackQueue()
        let id = await queue.enqueue(.extract(
            [.archive(archiveURL: zipURL, path: ""), .archive(archiveURL: tarURL, path: "")],
            to: .local(destination),
            options: ArchiveUnpackOptions(separateSubdirectories: true, fileMask: "*.txt")
        ))
        await queue.waitUntilFinished(id)

        let operation = await queue.paneSnapshot()?.operations.first { $0.id == id }
        XCTAssertEqual(operation?.state, .completed)
        for (archiveName, sourceName) in [("first", "zip-source"), ("second", "tar-source")] {
            let output = destination.appendingPathComponent(archiveName)
                .appendingPathComponent(sourceName, isDirectory: true)
            XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent("keep.txt")), Data("selected".utf8))
            XCTAssertFalse(FileManager.default.fileExists(atPath: output.appendingPathComponent("skip.bin").path))
        }
    }

    func testQueuedPackPauseStopsAtProgressBoundaryAndResumeCompletes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("pause-pack.bin")
        try writePackFixture(at: source, size: 32 * 1_024 * 1_024)
        let archiveURL = root.appendingPathComponent("pause-pack.zip")
        let queue = makePackQueue()
        let id = await queue.enqueue(.pack([.local(source)], named: archiveURL.lastPathComponent, into: .local(root),
                                           options: ArchivePackOptions(format: .zip, compressionMethod: .store)))

        let activeSnapshot = await waitForPackProgress(id, in: queue, minimumBytes: 65_536)
        let active = try XCTUnwrap(activeSnapshot)
        XCTAssertEqual(active.state, .running)
        await queue.pause()
        let pausedSnapshot = await queue.paneSnapshot()
        let paused = try XCTUnwrap(pausedSnapshot?.operations.first { $0.id == id })
        XCTAssertEqual(paused.state, .paused)
        let pausedBytes = paused.progress.bytesCopied
        try await Task.sleep(nanoseconds: 100_000_000)
        let stillPausedSnapshot = await queue.paneSnapshot()
        let stillPaused = try XCTUnwrap(stillPausedSnapshot?.operations.first { $0.id == id })
        XCTAssertEqual(stillPaused.progress.bytesCopied, pausedBytes)

        await queue.resume()
        await queue.waitUntilFinished(id)
        let finishedSnapshot = await queue.paneSnapshot()
        let finished = try XCTUnwrap(finishedSnapshot?.operations.first { $0.id == id })
        XCTAssertEqual(finished.state, .completed)
        XCTAssertGreaterThan(finished.progress.bytesCopied, pausedBytes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: archiveURL.path))
    }

    func testQueuedPackCancellationPreservesExistingArchiveAndRemovesPartialStage() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("cancel-pack.bin")
        try writePackFixture(at: source, size: 128 * 1_024 * 1_024)
        let archiveURL = root.appendingPathComponent("cancel-pack.zip")
        let original = Data("previous complete archive".utf8)
        try original.write(to: archiveURL)
        let queue = makePackQueue { _ in .replace }
        let id = await queue.enqueue(.pack([.local(source)], named: archiveURL.lastPathComponent, into: .local(root),
                                           options: ArchivePackOptions(format: .zip, compressionMethod: .deflate)))

        let activeSnapshot = await waitForPackProgress(id, in: queue, minimumBytes: 65_536)
        let active = try XCTUnwrap(activeSnapshot)
        XCTAssertEqual(active.state, .running)
        XCTAssertGreaterThan(active.progress.bytesCopied, 0)
        let cancellationAccepted = await queue.cancel(id)
        XCTAssertTrue(cancellationAccepted)
        await queue.waitUntilFinished(id)

        let cancelledSnapshot = await queue.paneSnapshot()
        let cancelled = try XCTUnwrap(cancelledSnapshot?.operations.first { $0.id == id })
        XCTAssertEqual(cancelled.state, .cancelled)
        XCTAssertTrue(cancelled.report?.wasCancelled == true)
        XCTAssertEqual(try Data(contentsOf: archiveURL), original)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".wscommander-pack-") })
    }

    func testQueuedPackConflictRequiresSkipOrReplaceChoice() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("conflict-pack.txt")
        try Data("new archive content".utf8).write(to: source)
        let archiveURL = root.appendingPathComponent("conflict-pack.zip")
        let original = Data("preserve until Replace is chosen".utf8)
        try original.write(to: archiveURL)

        let skipQueue = makePackQueue { _ in .skip }
        let skipID = await skipQueue.enqueue(.pack([.local(source)], named: archiveURL.lastPathComponent, into: .local(root),
                                                   options: ArchivePackOptions(format: .zip, compressionMethod: .store)))
        await skipQueue.waitUntilFinished(skipID)
        let skippedSnapshot = await skipQueue.paneSnapshot()
        let skipped = try XCTUnwrap(skippedSnapshot?.operations.first { $0.id == skipID })
        XCTAssertEqual(skipped.report?.items.first?.outcome, .skipped)
        XCTAssertEqual(try Data(contentsOf: archiveURL), original)

        let replaceQueue = makePackQueue { _ in .replace }
        let replaceID = await replaceQueue.enqueue(.pack([.local(source)], named: archiveURL.lastPathComponent, into: .local(root),
                                                          options: ArchivePackOptions(format: .zip, compressionMethod: .store)))
        await replaceQueue.waitUntilFinished(replaceID)
        let replacedSnapshot = await replaceQueue.paneSnapshot()
        let replaced = try XCTUnwrap(replacedSnapshot?.operations.first { $0.id == replaceID })
        XCTAssertEqual(replaced.state, .completed)
        XCTAssertEqual(try ZipArchive(url: archiveURL).entries.map(\.path), ["conflict-pack.txt"])
    }

    func testQueuedPackToRemoteDestinationIsExplicitlyUnsupported() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("remote-pack.txt")
        try Data("remote destination unsupported".utf8).write(to: source)
        let queue = makePackQueue()
        let id = await queue.enqueue(.pack([.local(source)], named: "remote-pack.zip",
                                            into: .remote(profileID: "pack-test", path: "/"),
                                            options: ArchivePackOptions(format: .zip, compressionMethod: .store)))
        await queue.waitUntilFinished(id)
        let snapshot = await queue.paneSnapshot()
        let outcome = snapshot?.operations.first { $0.id == id }?.report?.items.first?.outcome
        guard let outcome else {
            XCTFail("Pack to a remote pane must produce a report.")
            return
        }
        guard case .unsupported(let message) = outcome else {
            XCTFail("Packing to a remote pane must report an explicit unsupported outcome.")
            return
        }
        XCTAssertEqual(message, "Packing directly to a remote pane is unsupported")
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
    func testArchiveExtractionAndQueuedZIPMutations() async throws {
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
        try FileManager.default.removeItem(at: destination.appendingPathComponent("tree"))

        let addedURL = input.appendingPathComponent("added.txt")
        try Data("added to ZIP".utf8).write(to: addedURL)
        let addID = await queue.enqueue(.copy(
            [.local(addedURL)], to: .archive(archiveURL: archiveURL, innerPath: "tree")
        ))
        await queue.waitUntilFinished(addID)
        let addSnapshot = await queue.paneSnapshot()
        XCTAssertEqual(addSnapshot?.operations.first { $0.id == addID }?.state, .completed)

        let renameID = await queue.enqueue(.rename(
            .archive(archiveURL: archiveURL, path: "tree/added.txt"), to: "renamed.txt"
        ))
        await queue.waitUntilFinished(renameID)
        let renameSnapshot = await queue.paneSnapshot()
        XCTAssertEqual(renameSnapshot?.operations.first { $0.id == renameID }?.state, .completed)

        let createID = await queue.enqueue(.createDirectory(named: "empty", in: .archive(
            archiveURL: archiveURL, innerPath: "tree"
        )))
        await queue.waitUntilFinished(createID)
        let createSnapshot = await queue.paneSnapshot()
        XCTAssertEqual(createSnapshot?.operations.first { $0.id == createID }?.state, .completed)

        let deleteID = await queue.enqueue(.delete([.archive(archiveURL: archiveURL, path: "tree/payload.txt")]))
        await queue.waitUntilFinished(deleteID)
        let deleteSnapshot = await queue.paneSnapshot()
        XCTAssertEqual(deleteSnapshot?.operations.first { $0.id == deleteID }?.state, .completed)
        let zipPaths = Set(try ZipArchive(url: archiveURL).entries.map(\.path))
        XCTAssertTrue(zipPaths.contains("tree/renamed.txt"))
        XCTAssertTrue(zipPaths.contains("tree/empty/"))
        XCTAssertFalse(zipPaths.contains("tree/payload.txt"))
        XCTAssertEqual(Data("added to ZIP".utf8), try Data(contentsOf: addedURL))

        let tarURL = root.appendingPathComponent("tree.tar")
        _ = try TarArchiveWriter.create(from: [archiveSource], at: tarURL, options: ArchivePackOptions(format: .tar))
        let tarRenameID = await queue.enqueue(.rename(
            .archive(archiveURL: tarURL, path: "tree/payload.txt"), to: "renamed.txt"
        ))
        await queue.waitUntilFinished(tarRenameID)
        let tarRenameSnapshot = await queue.paneSnapshot()
        XCTAssertEqual(tarRenameSnapshot?.operations.first { $0.id == tarRenameID }?.state, .completed)
        XCTAssertTrue(try TarArchive(url: tarURL).entries.contains { $0.path == "tree/renamed.txt" })

        let cpioURL = root.appendingPathComponent("tree.cpio")
        _ = try ProcessGroupRunner.run(
            executable: "/usr/bin/tar",
            arguments: ["-cf", cpioURL.path, "--format=cpio", "--disable-copyfile", "-C", root.path, "input"]
        )
        let cpioDeleteID = await queue.enqueue(.delete([.archive(archiveURL: cpioURL, path: "input/tree")]))
        await queue.waitUntilFinished(cpioDeleteID)
        let cpioOutcome = await queue.paneSnapshot()?.operations.first { $0.id == cpioDeleteID }?.report?.items.first?.outcome
        if case .unsupported = cpioOutcome {} else { XCTFail("CPIO mutation must be explicitly unsupported") }
    }
    func testCompressedTarMutationRecompressesAndPreservesOtherEntryBytes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("tree", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
        let keptPayload = Data("retained compressed TAR bytes".utf8)
        try keptPayload.write(to: source.appendingPathComponent("keep.txt"))
        try Data("remove".utf8).write(to: source.appendingPathComponent("remove.txt"))
        let archiveURL = root.appendingPathComponent("tree.tar.gz")
        _ = try ProcessGroupRunner.run(
            executable: "/usr/bin/tar",
            arguments: ["-czf", archiveURL.path, "--disable-copyfile", "-C", root.path, "tree"]
        )
        let remote = RemotePaneLocationProvider(profiles: []) { _ in StubRemoteFileSystem() }
        let queue = FileOperationQueue(paneOperations: PaneFileOperations(remote: remote))
        let id = await queue.enqueue(.delete([.archive(archiveURL: archiveURL, path: "tree/remove.txt")]))
        await queue.waitUntilFinished(id)

        let operation = await queue.paneSnapshot()?.operations.first { $0.id == id }
        XCTAssertEqual(operation?.state, .completed)
        XCTAssertEqual(try ArchiveFormat.detect(at: archiveURL), .tarGzip)
        let reader = try BsdtarArchiveReader(url: archiveURL, format: .tarGzip)
        XCTAssertTrue(reader.entries.contains { $0.path == "tree/keep.txt" })
        XCTAssertFalse(reader.entries.contains { $0.path == "tree/remove.txt" })
        let destination = root.appendingPathComponent("unpacked", isDirectory: true)
        _ = try reader.extract(nil, to: destination, conflict: .fail, progress: nil)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("tree/keep.txt")), keptPayload)
    }
    func testTarXZAndTarBzip2SupportQueuedAddDeleteAndSystemExtraction() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("tree", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
        let keptBytes = Data("preserved compressed member".utf8)
        let removedBytes = Data("remove this member".utf8)
        let addedBytes = Data("added through F5".utf8)
        try keptBytes.write(to: source.appendingPathComponent("keep.txt"))
        try removedBytes.write(to: source.appendingPathComponent("remove.txt"))
        let addedURL = root.appendingPathComponent("added.txt")
        try addedBytes.write(to: addedURL)
        let remote = RemotePaneLocationProvider(profiles: []) { _ in StubRemoteFileSystem() }
        let queue = FileOperationQueue(paneOperations: PaneFileOperations(remote: remote))

        for (format, ext) in [(ArchiveFormat.tarXZ, "tar.xz"), (.tarBzip2, "tar.bz2")] {
            let archiveURL = root.appendingPathComponent("fixture.\(ext)")
            _ = try BsdtarArchiveWriter.create(
                from: [source], at: archiveURL, options: ArchivePackOptions(format: format)
            )

            let addID = await queue.enqueue(.copy(
                [.local(addedURL)], to: .archive(archiveURL: archiveURL, innerPath: "tree")
            ))
            await queue.waitUntilFinished(addID)
            let addedOperation = await queue.paneSnapshot()?.operations.first { $0.id == addID }
            XCTAssertEqual(addedOperation?.state, .completed)

            let deleteID = await queue.enqueue(.delete([
                .archive(archiveURL: archiveURL, path: "tree/remove.txt")
            ]))
            await queue.waitUntilFinished(deleteID)
            let deletedOperation = await queue.paneSnapshot()?.operations.first { $0.id == deleteID }
            XCTAssertEqual(deletedOperation?.state, .completed)

            let listing = try ProcessGroupRunner.run(
                executable: "/usr/bin/tar", arguments: ["-tf", archiveURL.path]
            )
            let paths = Set(String(decoding: listing, as: UTF8.self).split(whereSeparator: \.isNewline).map { path in
                path.hasPrefix("./") ? String(path.dropFirst(2)) : String(path)
            })
            XCTAssertTrue(paths.contains("tree/keep.txt"))
            XCTAssertTrue(paths.contains("tree/added.txt"))
            XCTAssertFalse(paths.contains("tree/remove.txt"))

            let destination = root.appendingPathComponent("extracted-\(format.rawValue)", isDirectory: true)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
            _ = try ProcessGroupRunner.run(
                executable: "/usr/bin/tar",
                arguments: ["-xf", archiveURL.path, "-C", destination.path]
            )
            XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("tree/keep.txt")), keptBytes)
            XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("tree/added.txt")), addedBytes)
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("tree/remove.txt").path
            ))
        }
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

    func testListingAfterRemoteDisconnectDoesNotReopenSessionUntilExplicitConnect() async throws {
        let profile = RemoteConnectionProfile(id: "disconnect-profile", host: "example.test", username: "user", protocolKind: .sftp)
        let sessions = RecordingSessionFactory()
        let provider = RemotePaneLocationProvider(profiles: [profile]) { _ in await sessions.make() }
        let location = PaneLocation.remote(profileID: profile.id, path: "/")
        _ = try await provider.list(location)
        await provider.disconnect(profileID: profile.id)

        do {
            _ = try await provider.list(location)
            XCTFail("A listing reopened an explicitly disconnected remote profile.")
        } catch RemoteFileSystemError.connectionLost {}
        let stateAfterListing = await provider.connectionState(profileID: profile.id)
        XCTAssertEqual(stateAfterListing, .disconnected)
        let createdBeforeConnect = await sessions.created.count
        XCTAssertEqual(createdBeforeConnect, 1)

        try await provider.connect(profileID: profile.id)
        let stateAfterConnect = await provider.connectionState(profileID: profile.id)
        XCTAssertEqual(stateAfterConnect, .connected)
        let createdAfterConnect = await sessions.created.count
        XCTAssertEqual(createdAfterConnect, 2)
    }

    func testListingWhileRemoteDisconnectIsInFlightSeesDisconnectedAndCreatesNoSession() async throws {
        let profile = RemoteConnectionProfile(id: "disconnect-race", host: "example.test", username: "user", protocolKind: .sftp)
        let disconnectGate = AsyncTestGate()
        let sessions = RecordingSessionFactory(disconnectGate: disconnectGate)
        let provider = RemotePaneLocationProvider(profiles: [profile]) { _ in await sessions.make() }
        let location = PaneLocation.remote(profileID: profile.id, path: "/")
        _ = try await provider.list(location)

        let disconnecting = Task { await provider.disconnect(profileID: profile.id) }
        await disconnectGate.waitUntilEntered()
        // The old session is still closing: a pane listing must already see the disconnect.
        let stateDuringDisconnect = await provider.connectionState(profileID: profile.id)
        XCTAssertEqual(stateDuringDisconnect, .disconnected)
        do {
            _ = try await provider.list(location)
            XCTFail("A listing racing Disconnect created a replacement session.")
        } catch RemoteFileSystemError.connectionLost {}
        await disconnectGate.release()
        await disconnecting.value

        let finalState = await provider.connectionState(profileID: profile.id)
        XCTAssertEqual(finalState, .disconnected)
        let created = await sessions.created
        XCTAssertEqual(created.count, 1)
        let disconnects = await created[0].disconnectCount
        XCTAssertEqual(disconnects, 1)
    }

    func testRemoteDisconnectDuringSessionCreationClosesTheNewSession() async throws {
        let profile = RemoteConnectionProfile(id: "create-race", host: "example.test", username: "user", protocolKind: .sftp)
        let factoryGate = AsyncTestGate()
        let sessions = RecordingSessionFactory()
        let provider = RemotePaneLocationProvider(profiles: [profile]) { _ in
            await factoryGate.enterAndWait()
            return await sessions.make()
        }
        let listing = Task { try await provider.list(.remote(profileID: profile.id, path: "/")) }
        await factoryGate.waitUntilEntered()
        await provider.disconnect(profileID: profile.id)
        await factoryGate.release()

        do {
            _ = try await listing.value
            XCTFail("A session created across Disconnect was kept.")
        } catch RemoteFileSystemError.connectionLost {}
        let state = await provider.connectionState(profileID: profile.id)
        XCTAssertEqual(state, .disconnected)
        let created = await sessions.created
        XCTAssertEqual(created.count, 1)
        let disconnects = await created[0].disconnectCount
        XCTAssertEqual(disconnects, 1)
    }
}

private func makePackQueue(resolveConflict: @escaping PaneFileOperations.ConflictResolver = { _ in .cancelRemaining }) -> FileOperationQueue {
    let profile = RemoteConnectionProfile(id: "pack-test", host: "pack.test", username: "user")
    let remote = RemotePaneLocationProvider(profiles: [profile]) { _ in StubRemoteFileSystem() }
    return FileOperationQueue(paneOperations: PaneFileOperations(remote: remote), resolveConflict: resolveConflict)
}

private func waitForPackProgress(_ id: UUID, in queue: FileOperationQueue, minimumBytes: Int64) async -> QueuedPaneOperationSnapshot? {
    for _ in 0..<5_000 {
        if let row = await queue.paneSnapshot()?.operations.first(where: { $0.id == id }),
           row.progress.bytesCopied >= minimumBytes { return row }
        try? await Task.sleep(nanoseconds: 1_000_000)
    }
    return nil
}

private func writePackFixture(at url: URL, size: Int) throws {
    guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
        throw NSError(domain: "PackTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not create Pack fixture."])
    }
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    let chunkSize = 64 * 1_024
    var bytes = [UInt8](repeating: 0, count: chunkSize)
    var remaining = size
    var state: UInt64 = 0x8f4d_1c2b_7a69_5031
    while remaining > 0 {
        let count = min(remaining, chunkSize)
        for index in 0..<count {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            bytes[index] = UInt8(truncatingIfNeeded: state >> 24)
        }
        try handle.write(contentsOf: Data(bytes[0..<count]))
        remaining -= count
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

/// Suspends the first caller of `enterAndWait()` until `release()`; tests use it to hold an interleaving open.
private actor AsyncTestGate {
    private var entered = false
    private var released = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func enterAndWait() async {
        entered = true
        enteredWaiters.forEach { $0.resume() }
        enteredWaiters.removeAll()
        guard !released else { return }
        await withCheckedContinuation { releaseWaiters.append($0) }
    }

    func waitUntilEntered() async {
        guard !entered else { return }
        await withCheckedContinuation { enteredWaiters.append($0) }
    }

    func release() {
        released = true
        releaseWaiters.forEach { $0.resume() }
        releaseWaiters.removeAll()
    }
}

private actor RecordingSessionFactory {
    private let disconnectGate: AsyncTestGate?
    private(set) var created: [DisconnectRecordingRemoteFileSystem] = []

    init(disconnectGate: AsyncTestGate? = nil) { self.disconnectGate = disconnectGate }

    func make() -> DisconnectRecordingRemoteFileSystem {
        let session = DisconnectRecordingRemoteFileSystem(disconnectGate: disconnectGate)
        created.append(session)
        return session
    }
}

private actor DisconnectRecordingRemoteFileSystem: RemoteFileSystem {
    private let disconnectGate: AsyncTestGate?
    private(set) var disconnectCount = 0

    init(disconnectGate: AsyncTestGate?) { self.disconnectGate = disconnectGate }

    func list(path: String) async throws -> [RemoteEntry] { [] }
    func download(from remotePath: String, to localURL: URL, conflict: RemoteConflictPolicy,
                  progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome { .completed }
    func upload(from localURL: URL, to remotePath: String, conflict: RemoteConflictPolicy,
                progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome { .completed }
    func makeDirectory(path: String) async throws {}
    func delete(path: String, isDirectory: Bool) async throws {}
    func rename(from sourcePath: String, to destinationPath: String) async throws {}
    func disconnect() async {
        disconnectCount += 1
        await disconnectGate?.enterAndWait()
    }
}
