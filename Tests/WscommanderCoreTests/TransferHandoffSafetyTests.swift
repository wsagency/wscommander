import Foundation
import XCTest
import WscommanderCore

final class TransferHandoffSafetyTests: XCTestCase {
    func testParkedMoveDoesNotApplyOverwriteAllToRetargetedDestination() async throws {
        let fixture = try makeFixture()
        let first = try write("first", to: fixture.input, as: "first")
        let second = try write("second", to: fixture.input, as: "second")
        let original = try write("old first", to: fixture.output, as: "first")
        let alternate = try directory(fixture.root, "alternate")
        let unrelated = try write("unrelated", to: alternate, as: "second")
        let alias = fixture.root.appendingPathComponent("chosen-destination")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: fixture.output)
        let steps = HandoffTestSteps()
        let queue = localQueue(steps, answer: .replaceAll)
        let operation = PaneOperation.move([.local(first), .local(second)], to: .local(alias))

        try await park(queue, operation, on: steps)
        XCTAssertEqual(try contents(original), "first")
        try retarget(alias, to: alternate)
        await queue.resume()
        let row = try await finished(operation.id, in: queue)

        XCTAssertEqual(try contents(unrelated), "unrelated", "An Overwrite All answer for the chosen folder replaced a file in a different folder")
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path), "The parked move removed its source after publishing in a different folder")
        XCTAssertNotEqual(row.report?.items.last?.outcome, .completed)
    }

    func testParkedMoveDoesNotUnlinkHardLinkInRetargetedSourceParent() async throws {
        let fixture = try makeFixture()
        let first = try write("first", to: fixture.input, as: "first")
        let second = try write("second", to: fixture.input, as: "second")
        _ = try write("old first", to: fixture.output, as: "first")
        let alternate = try directory(fixture.root, "alternate")
        let otherLink = alternate.appendingPathComponent("second")
        try FileManager.default.linkItem(at: second, to: otherLink)
        let alias = fixture.root.appendingPathComponent("chosen-source")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: fixture.input)
        let steps = HandoffTestSteps()
        let queue = localQueue(steps, answer: .replaceAll)
        let operation = PaneOperation.move([.local(first), .local(alias.appendingPathComponent("second"))],
                                           to: .local(fixture.output))

        try await park(queue, operation, on: steps)
        try retarget(alias, to: alternate)
        await queue.resume()
        let row = try await finished(operation.id, in: queue)

        XCTAssertTrue(FileManager.default.fileExists(atPath: otherLink.path), "The move unlinked a different directory entry for the same inode")
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
        XCTAssertNotEqual(row.report?.items.last?.outcome, .completed)
    }

    func testHandedOffMoveRejectsSourceParentRetargetedDuringItsConflict() async throws {
        let fixture = try makeFixture()
        let selected = try write("selected", to: fixture.input, as: "item")
        let oldTarget = try write("old", to: fixture.output, as: "item")
        let alternate = try directory(fixture.root, "alternate")
        let otherLink = alternate.appendingPathComponent("item")
        try FileManager.default.linkItem(at: selected, to: otherLink)
        let alias = fixture.root.appendingPathComponent("source-parent")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: fixture.input)
        let steps = HandoffTestSteps()
        let queue = localQueue(steps, answer: .replace)
        let operation = PaneOperation.move([.local(alias.appendingPathComponent("item"))], to: .local(fixture.output))

        check(await queue.startForeground(operation), .started)
        try await waitFor { await steps.isWaiting }
        check(await queue.handoffForeground(operation.id), .backgroundRunning)
        try retarget(alias, to: alternate)
        await steps.release()
        let row = try await finished(operation.id, in: queue)

        XCTAssertEqual(try contents(otherLink), "selected")
        XCTAssertEqual(try contents(selected), "selected")
        XCTAssertEqual(try contents(oldTarget), "old")
        guard case .failed = row.report?.items.first?.outcome else { return XCTFail("The redirected source was moved") }
        XCTAssertNil(row.report?.items.first?.destination)
    }

    func testHandedOffKeepBothRejectsDestinationParentRetargetedDuringItsConflict() async throws {
        let fixture = try makeFixture()
        let concurrent = try makeFixture()
        let selected = try write("selected", to: fixture.input, as: "item")
        let nextSource = try write("next", to: concurrent.input, as: "item")
        let oldTarget = try write("old", to: fixture.output, as: "item")
        let occupied = try write("occupied", to: concurrent.output, as: "item")
        let alias = fixture.root.appendingPathComponent("dest-parent")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: fixture.output)
        let currentSteps = HandoffTestSteps()
        let otherSteps = HandoffTestSteps()
        let queue = PaneOperationQueue(executor: localExecutor, resolveConflict: { conflict in
            await (conflict.source == .local(selected) ? currentSteps : otherSteps).hold()
            return .keepBoth
        })
        addTeardownBlock { await queue.shutdown() }
        let move = PaneOperation.move([.local(selected)], to: .local(alias))
        let other = PaneOperation.copy([.local(nextSource)], to: .local(concurrent.output))

        check(await queue.startForeground(move), .started)
        try await waitFor { await currentSteps.isWaiting }
        check(await queue.handoffForeground(move.id), .backgroundRunning)
        check(await queue.startForeground(other), .started)
        try await waitFor { await otherSteps.isWaiting }
        try retarget(alias, to: concurrent.output)
        await currentSteps.release()
        let row = try await finished(move.id, in: queue)

        let sibling = concurrent.output.appendingPathComponent("item (2)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sibling.path))
        XCTAssertEqual(try contents(selected), "selected")
        XCTAssertEqual(try contents(oldTarget), "old")
        XCTAssertEqual(try contents(occupied), "occupied")
        if case .failed = row.report?.items.first?.outcome {} else { XCTFail("The redirected destination was used") }
        await otherSteps.release()
        let otherRow = try await finished(other.id, in: queue)
        XCTAssertEqual(otherRow.report?.items.first?.destination, .local(sibling))
        XCTAssertEqual(try contents(sibling), "next")
    }

    func testParkedMoveRejectsRetargetedArchiveDestination() async throws {
        try await checkParkedMoveIntoArchive(retargetDestination: true)
    }

    func testParkedMoveRejectsArchiveParentRetargetedToAnotherHardLink() async throws {
        let fixture = try makeFixture()
        let first = try write("skip me", to: fixture.input, as: "first")
        let second = try write("new second", to: fixture.input, as: "second")
        let seed = try directory(fixture.root, "seed")
        let oldFirst = try write("old first", to: seed, as: "first")
        let oldSecond = try write("old second", to: seed, as: "second")
        let alternate = try directory(fixture.root, "alternate")
        let chosen = fixture.output.appendingPathComponent("items.zip")
        let otherLink = alternate.appendingPathComponent("items.zip")
        _ = try ZipArchiveWriter.create(from: [oldFirst, oldSecond], at: chosen)
        try FileManager.default.linkItem(at: chosen, to: otherLink)
        let original = try Data(contentsOf: chosen)
        let alias = fixture.root.appendingPathComponent("archive-parent")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: fixture.output)
        let steps = HandoffTestSteps()
        let queue = PaneOperationQueue(executor: localExecutor, resolveConflict: { conflict in
            if conflict.source == .local(first) {
                await steps.hold()
                return .skip
            }
            return .replace
        })
        addTeardownBlock { await queue.shutdown() }
        let operation = PaneOperation.move([.local(first), .local(second)],
            to: .archive(archiveURL: alias.appendingPathComponent("items.zip"), innerPath: ""))

        try await park(queue, operation, on: steps)
        try retarget(alias, to: alternate)
        await queue.resume()
        let row = try await finished(operation.id, in: queue)

        XCTAssertEqual(row.report?.items.first?.outcome, .skipped)
        XCTAssertEqual(try Data(contentsOf: chosen), original)
        XCTAssertEqual(try Data(contentsOf: otherLink), original)
        XCTAssertEqual(try contents(second), "new second")
        guard case .failed = row.report?.items.last?.outcome else { return XCTFail("The other archive link was rewritten") }
    }

    func testParkedMoveResumesIntoItsOwnRewrittenArchive() async throws {
        try await checkParkedMoveIntoArchive(retargetDestination: false)
    }

    private func checkParkedMoveIntoArchive(retargetDestination: Bool) async throws {
        let fixture = try makeFixture()
        let first = try write("new first", to: fixture.input, as: "first")
        let second = try write("new second", to: fixture.input, as: "second")
        let seed = try directory(fixture.root, "seed")
        let oldFirst = try write("old first", to: seed, as: "first")
        let unrelated = try write("unrelated", to: seed, as: "second")
        let alternate = try directory(fixture.root, "alternate")
        let chosen = fixture.output.appendingPathComponent("items.zip")
        let replacement = alternate.appendingPathComponent("items.zip")
        _ = try ZipArchiveWriter.create(from: [oldFirst], at: chosen)
        if retargetDestination {
            _ = try ZipArchiveWriter.create(from: [unrelated], at: replacement)
        } else {
            // A rewrite replaces the selected directory entry and leaves its other link intact.
            try FileManager.default.linkItem(at: chosen, to: replacement)
        }
        let original = try Data(contentsOf: chosen)
        let before = try Data(contentsOf: replacement)
        let alias = fixture.root.appendingPathComponent("archive-parent")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: fixture.output)
        let destination = alias.appendingPathComponent("items.zip")
        let steps = HandoffTestSteps()
        let queue = localQueue(steps, answer: .replaceAll)
        let operation = PaneOperation.move([.local(first), .local(second)],
                                           to: .archive(archiveURL: destination, innerPath: ""))

        try await park(queue, operation, on: steps)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        let committed = try Data(contentsOf: chosen)
        XCTAssertNotEqual(committed, original)
        if retargetDestination { try retarget(alias, to: alternate) }
        await queue.resume()
        let row = try await finished(operation.id, in: queue)

        XCTAssertEqual(row.report?.items.first?.outcome, .completed)
        XCTAssertEqual(row.report?.items.first?.destination, .archive(archiveURL: destination, path: "first"))
        XCTAssertEqual(try Data(contentsOf: replacement), before)
        if retargetDestination {
            XCTAssertEqual(try Data(contentsOf: chosen), committed)
            XCTAssertEqual(try contents(second), "new second")
            guard case .failed = row.report?.items.last?.outcome else { return XCTFail("The redirected archive was rewritten") }
            XCTAssertNil(row.report?.items.last?.destination)
        } else {
            XCTAssertEqual(row.report?.items.last?.outcome, .completed)
            XCTAssertEqual(Set(try ZipArchive(url: chosen).entries.map(\.path)), Set(["first", "second"]))
            XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))
        }
    }

    func testVerifiedUploadExcludesDeletionOfItsActualWorkshop() async throws {
        let fixture = try makeFixture()
        let source = try write("payload", to: fixture.input, as: "item")
        let remote = HandoffTestRemote(holdingDownloadOf: "/target/item")
        let provider = provider(for: remote)
        let queue = PaneOperationQueue(executor: PaneFileOperations(remote: provider))
        addTeardownBlock { await queue.shutdown() }
        let operation = PaneOperation.copy([.local(source)], to: .remote(profileID: "fixture", path: "/target"))
            .withSettings(OperationSettings(verifyCopiesWithChecksum: true))
        check(await queue.startForeground(operation), .started)
        try await waitFor { await remote.isHoldingDownload }
        let heldOutput = await remote.heldOutput
        let work = try XCTUnwrap(heldOutput).deletingLastPathComponent()
        XCTAssertTrue(work.lastPathComponent.hasPrefix(".wscommander-work-"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: work.path))

        let deletion = await queue.enqueue(.delete([.local(work)]))
        let duringDownload = await queue.snapshot().operations.first { $0.id == deletion }?.state
        XCTAssertEqual(duringDownload, .queued, "The actual workshop was outside the remote operation's admission scope")
        if duringDownload != .queued {
            let deleted = try await finished(deletion, in: queue)
            XCTAssertEqual(deleted.state, .completed)
            XCTAssertFalse(FileManager.default.fileExists(atPath: work.path))
        }
        await remote.releaseDownload()
        let result = try await finished(operation.id, in: queue)
        XCTAssertEqual(result.state, .completed, "The overlapping deletion broke verification: \(String(describing: result.report))")
    }

    func testArchiveKeepBothReservesOtherSelectedNamesAndReportsActualOutput() async throws {
        try await checkArchiveKeepBoth(handoff: true)
    }

    func testOrdinaryQueuedArchiveKeepBothReservesAndReportsTheSameNames() async throws {
        try await checkArchiveKeepBoth(handoff: false)
    }

    func testArchiveUploadKeepBothReservesSelectedNamesAndReportsAndVerifiesPublishedPaths() async throws {
        let fixture = try makeFixture()
        let first = try write("first", to: fixture.input, as: "item.txt")
        let second = try write("second", to: fixture.input, as: "item (2).txt")
        let archive = fixture.root.appendingPathComponent("items.zip")
        _ = try ZipArchiveWriter.create(from: [first, second], at: archive)
        let sources = [first, second].map { PaneEntryReference.archive(archiveURL: archive, path: $0.lastPathComponent) }
        let remote = HandoffTestRemote(files: ["/out/item.txt": "old"], holdingDownloadOf: "/unused", replacingUploads: false)
        let steps = HandoffTestSteps()
        let queue = PaneOperationQueue(executor: PaneFileOperations(remote: provider(for: remote)), resolveConflict: { _ in
            await steps.hold()
            return .keepBothAll
        })
        addTeardownBlock { await queue.shutdown() }
        let operation = PaneOperation.copy(sources, to: .remote(profileID: "fixture", path: "/out"))
            .withSettings(OperationSettings(verifyCopiesWithChecksum: true))

        try await park(queue, operation, on: steps)
        await queue.resume()
        let row = try await finished(operation.id, in: queue)

        let paths = ["/out/item (3).txt", "/out/item (2).txt"]
        XCTAssertEqual(row.report?.items.map(\.outcome), [.completed, .completed])
        XCTAssertEqual(row.report?.items.compactMap(\.destination), paths.map { .remote(profileID: "fixture", path: $0) })
        check(await remote.downloads, paths)
        check(await remote.textContents, ["/out/item.txt": "old", paths[0]: "first", paths[1]: "second"])
    }

    func testParkedRemoteMovePreservesNameAbsentFromSuccessfulSourceListing() async throws {
        try await checkRemoteMovePreservesAbsentSelectedName(handoff: true)
    }

    func testForegroundRemoteMovePreservesNameAbsentFromSuccessfulSourceListing() async throws {
        try await checkRemoteMovePreservesAbsentSelectedName(handoff: false)
    }

    private func checkRemoteMovePreservesAbsentSelectedName(handoff: Bool) async throws {
        let fixture = try makeFixture()
        let first = "/source/first", second = "/source/second"
        let remote = HandoffTestRemote(files: [first: "first"], holdingDownloadOf: first)
        let queue = PaneOperationQueue(executor: PaneFileOperations(remote: provider(for: remote)))
        addTeardownBlock { await queue.shutdown() }
        let operation = PaneOperation.move([first, second].map { .remote(profileID: "fixture", path: $0) }, to: .local(fixture.output))
        if handoff { await queue.pause() }
        check(await queue.startForeground(operation), .started)
        try await waitFor { await remote.isHoldingDownload }
        if handoff {
            check(await queue.handoffForeground(operation.id), .finishingCurrentItem)
            await remote.releaseDownload()
            try await waitFor { await queue.snapshot().operations.first?.phase == .backgroundWaiting }
            check(await remote.exists(first), false)
            check(await remote.deletions, 1)
            await remote.set("a different file", at: second)
            await queue.resume()
        } else {
            await remote.set("a different file", at: second)
            await remote.releaseDownload()
        }
        let row = try await finished(operation.id, in: queue)

        XCTAssertEqual(row.report?.items.first?.outcome, .completed)
        XCTAssertEqual(try contents(fixture.output.appendingPathComponent("first")), "first")
        check(await remote.exists(second), true)
        check(await remote.deletions, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.output.appendingPathComponent("second").path))
        guard case .failed = row.report?.items.last?.outcome else { return XCTFail("The newly appeared remote file was moved") }
    }

    private func checkArchiveKeepBoth(handoff: Bool) async throws {
        let fixture = try makeFixture()
        let first = try write("first", to: fixture.input, as: "item.txt")
        let second = try write("second", to: fixture.input, as: "item (2).txt")
        _ = try write("old", to: fixture.output, as: "item.txt")
        let archive = fixture.root.appendingPathComponent("items.zip")
        _ = try ZipArchiveWriter.create(from: [first, second], at: archive)
        let sources = [first, second].map { PaneEntryReference.archive(archiveURL: archive, path: $0.lastPathComponent) }
        let steps = HandoffTestSteps()
        let queue = localQueue(steps, answer: .keepBothAll)
        let operation = PaneOperation.copy(sources, to: .local(fixture.output))
        if handoff {
            try await park(queue, operation, on: steps)
            await queue.resume()
        } else {
            await queue.enqueue(operation)
            try await waitFor { await steps.isWaiting }
            await steps.release()
        }
        let row = try await finished(operation.id, in: queue)

        XCTAssertEqual(row.report?.items.map(\.outcome), [.completed, .completed])
        let names = row.report?.items.compactMap { item -> String? in
            guard case .local(let output) = item.destination else { return nil }
            return output.lastPathComponent
        }
        XCTAssertEqual(names, ["item (3).txt", "item (2).txt"])
        let published = try FileManager.default.contentsOfDirectory(at: fixture.output, includingPropertiesForKeys: nil)
        let outputs = try Dictionary(uniqueKeysWithValues: published.map { ($0.lastPathComponent, try contents($0)) })
        XCTAssertEqual(outputs, ["item.txt": "old", "item (3).txt": "first", "item (2).txt": "second"])
    }

    private var localExecutor: PaneFileOperations { PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [])) }

    private func provider(for remote: HandoffTestRemote) -> RemotePaneLocationProvider {
        let profile = RemoteConnectionProfile(id: "fixture", host: "fixture.invalid", username: "fixture", protocolKind: .sftp)
        return RemotePaneLocationProvider(profiles: [profile]) { _ in remote }
    }

    private func localQueue(_ steps: HandoffTestSteps, answer: ConflictResolution) -> PaneOperationQueue {
        let queue = PaneOperationQueue(executor: localExecutor, resolveConflict: { _ in
            await steps.hold()
            return answer
        })
        addTeardownBlock { await queue.shutdown() }
        return queue
    }

    private func park(_ queue: PaneOperationQueue, _ operation: PaneOperation, on steps: HandoffTestSteps) async throws {
        await queue.pause()
        check(await queue.startForeground(operation), .started)
        try await waitFor { await steps.isWaiting }
        check(await queue.handoffForeground(operation.id), .finishingCurrentItem)
        await steps.release()
        try await waitFor { await queue.snapshot().operations.first?.phase == .backgroundWaiting }
        check(await queue.snapshot().operations.first?.progress.completedItems, 1)
    }

    private func finished(_ id: UUID, in queue: PaneOperationQueue) async throws -> QueuedPaneOperationSnapshot {
        try await waitFor { await queue.snapshot().operations.first { $0.id == id }?.report != nil }
        let row = await queue.snapshot().operations.first { $0.id == id }
        return try XCTUnwrap(row)
    }

    private func makeFixture() throws -> (root: URL, input: URL, output: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return (root, try directory(root, "input"), try directory(root, "output"))
    }

    private func directory(_ parent: URL, _ name: String) throws -> URL {
        let url = parent.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private func write(_ value: String, to parent: URL, as name: String) throws -> URL {
        let url = parent.appendingPathComponent(name)
        try Data(value.utf8).write(to: url)
        return url
    }

    private func contents(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    private func retarget(_ alias: URL, to newDirectory: URL) throws {
        try FileManager.default.removeItem(at: alias)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: newDirectory)
    }

    private func waitFor(file: StaticString = #filePath, line: UInt = #line, _ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !(await condition()) {
            guard ContinuousClock.now < deadline else {
                XCTFail("Expected fixture state was not reached", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    private func check<T: Equatable>(_ actual: T, _ expected: T, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual, expected, file: file, line: line)
    }
}

private actor HandoffTestSteps {
    private var continuation: CheckedContinuation<Void, Never>?
    private var held = false
    var isWaiting: Bool { continuation != nil }

    func hold() async {
        guard !held else { return }
        held = true
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume() }
                else { self.continuation = continuation }
            }
        } onCancel: {
            Task { await self.release() }
        }
    }

    func release() {
        let waiting = continuation
        continuation = nil
        waiting?.resume()
    }
}

private actor HandoffTestRemote: RemoteFileSystem {
    private var files: [String: Data]
    private var holdingDownloadOf: String
    private let replacingUploads: Bool
    private let step = HandoffTestSteps()
    private(set) var heldOutput: URL?
    private(set) var downloads: [String] = []
    private(set) var deletions = 0
    var isHoldingDownload: Bool { get async { await step.isWaiting } }

    init(files: [String: String] = [:], holdingDownloadOf: String, replacingUploads: Bool = true) {
        self.files = files.mapValues { Data($0.utf8) }
        self.holdingDownloadOf = holdingDownloadOf
        self.replacingUploads = replacingUploads
    }

    func set(_ value: String, at path: String) { files[path] = Data(value.utf8) }
    func exists(_ path: String) -> Bool { files[path] != nil }
    var textContents: [String: String] { files.mapValues { String(decoding: $0, as: UTF8.self) } }
    func canReplaceUploadedFile() async -> Bool { replacingUploads }

    func list(path: String) async throws -> [RemoteEntry] {
        return files.compactMap { key, contents -> RemoteEntry? in
            let file = key as NSString
            guard file.deletingLastPathComponent == path else { return nil }
            return RemoteEntry(name: file.lastPathComponent, isDirectory: false, isSymlink: false,
                               size: UInt64(contents.count), modified: nil, permissions: nil)
        }
    }

    func download(from remotePath: String, to localURL: URL, conflict: RemoteConflictPolicy,
                  progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
        downloads.append(remotePath)
        guard let data = files[remotePath] else { throw RemoteFileSystemError.notFound(remotePath) }
        try data.write(to: localURL)
        if remotePath == holdingDownloadOf {
            heldOutput = localURL
            await step.hold()
        }
        try Task.checkCancellation()
        return .completed
    }

    func releaseDownload() async { await step.release() }

    func upload(from localURL: URL, to remotePath: String, conflict: RemoteConflictPolicy,
                progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
        if files[remotePath] != nil {
            switch conflict {
            case .fail: throw RemoteFileSystemError.conflict(remotePath)
            case .skip: return .skipped
            case .replace: break
            }
        }
        files[remotePath] = try Data(contentsOf: localURL)
        return .completed
    }

    func makeDirectory(path: String) async throws {}
    func delete(path: String, isDirectory: Bool) async throws {
        guard files.removeValue(forKey: path) != nil else { throw RemoteFileSystemError.notFound(path) }
        deletions += 1
    }
    func rename(from sourcePath: String, to destinationPath: String) async throws {
        guard files[destinationPath] == nil else { throw RemoteFileSystemError.conflict(destinationPath) }
        guard let data = files.removeValue(forKey: sourcePath) else { throw RemoteFileSystemError.notFound(sourcePath) }
        files[destinationPath] = data
        if sourcePath == holdingDownloadOf { holdingDownloadOf = destinationPath }
    }
    func content(of path: String, equals localURL: URL) async throws -> Bool {
        try files[path] == Data(contentsOf: localURL)
    }
    func disconnect() async {}
}
