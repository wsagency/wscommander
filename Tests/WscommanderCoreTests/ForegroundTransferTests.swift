import Foundation
import XCTest
import WscommanderCore

final class ForegroundTransferTests: XCTestCase {
    func testDisjointForegroundAndTrashHandoffUseTheSameFIFOAndKeepConflictAnswers() async throws {
        let fixture = try makeFixture()
        let destinations = try fixture.collisions()
        let held = TransferSteps()
        let admission = OperationAdmissionOrder()
        let trash = FileOperationQueue(operations: HeldTrash(steps: held), admission: admission)
        let started = TransferStarts()
        let pane = FileOperationQueue(paneOperations: fixture.executor, resolveConflict: { conflict in
            if case .local(let url) = conflict.destination { await held.hold("conflict:\(url.lastPathComponent)") }
            return .replaceAll
        }, onOperationStarted: { started.record($0) }, admission: admission)
        addTeardownBlock { await pane.shutdown(); await trash.shutdown() }

        let first = await trash.enqueue(.trash(sources: [fixture.root.appendingPathComponent("earlier")]))
        try await waitFor { await held.entered("earlier") }
        let settings = OperationSettings(verifyCopiesWithChecksum: true, cloneEnabled: false)
        let transfer = PaneOperation.move(fixture.references, to: .local(fixture.target)).withSettings(settings)
        check(await pane.startForeground(transfer), .started)
        let conflictKey = "conflict:\(destinations[0].lastPathComponent)"
        try await waitFor { await held.entered(conflictKey) }
        check(admission.activeBackgroundID, first)
        check(await row(transfer.id, in: pane)?.phase, .foreground)
        let before = await trash.enqueue(.trash(sources: [fixture.target.appendingPathComponent("before")]))

        check(await pane.handoffForeground(transfer.id), .finishingCurrentItem)
        check(await row(transfer.id, in: pane)?.phase, .finishingCurrentItem)
        let after = await trash.enqueue(.trash(sources: [fixture.root.appendingPathComponent("after")]))
        await held.release(conflictKey)
        try await waitFor { await self.row(transfer.id, in: pane)?.phase == .backgroundWaiting }
        let parked = await row(transfer.id, in: pane)
        XCTAssertEqual(parked?.operation.settings, settings)
        XCTAssertTrue(parked?.hasStarted == true)
        XCTAssertEqual(parked?.progress.completedItems, 1)
        XCTAssertNil(parked?.report)
        XCTAssertEqual(try String(contentsOf: destinations[0], encoding: .utf8), "first")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.sources[0].path))
        XCTAssertEqual(try String(contentsOf: destinations[1], encoding: .utf8), "old")
        check(await pane.removeQueued(transfer.id), false)
        check(await pane.withdrawQueued(transfer.id), false)

        check(await trash.cancelActiveBackground(), true)
        try await waitFor { await held.entered("before") }
        check(await trash.snapshot().operations.first?.state, .cancelled)
        check(admission.activeBackgroundID, before)
        check(await row(transfer.id, in: pane)?.phase, .backgroundWaiting)
        await held.release("before")
        try await waitFor { await held.entered("after") }
        check(admission.activeBackgroundID, after)
        let terminal = await row(transfer.id, in: pane)
        XCTAssertEqual(terminal?.state, .completed)
        XCTAssertEqual(terminal?.report?.items.map(\.outcome), [.completed, .completed])
        XCTAssertEqual(terminal?.progress.completedItems, 2)
        XCTAssertEqual(started.ids, [transfer.id])
        XCTAssertEqual(try String(contentsOf: destinations[1], encoding: .utf8), "second")
        check(await pane.handoffForeground(transfer.id), .completed)
        check(await pane.cancel(transfer.id), false)
        check(await row(transfer.id, in: pane)?.report, terminal?.report)
        await held.release("after")
    }

    func testActiveScopesExcludeAliasDescendantsKnownOutputsAndStagingNames() async throws {
        let fixture = try makeFixture()
        let held = TransferSteps()
        let admission = OperationAdmissionOrder()
        let trash = FileOperationQueue(operations: HeldTrash(steps: held), admission: admission)
        let pane = PaneOperationQueue(executor: fixture.executor, admission: admission)
        addTeardownBlock { await pane.shutdown(); await trash.shutdown() }

        let destinations = try fixture.collisions()
        let hardLink = fixture.root.appendingPathComponent("linked-output")
        try FileManager.default.linkItem(at: destinations[0], to: hardLink)
        _ = await trash.enqueue(.trash(sources: [hardLink]))
        try await waitFor { await held.entered(hardLink.lastPathComponent) }
        check(await pane.startForeground(.copy([fixture.references[0]], to: .local(fixture.target))), .overlap)
        await held.release(hardLink.lastPathComponent)
        try await waitFor { admission.activeBackgroundID == nil }

        let alias = fixture.root.appendingPathComponent("alias", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: fixture.target)
        let stage = fixture.target.appendingPathComponent(".wscommander-replace-previous").appendingPathComponent("child")
        _ = await trash.enqueue(.trash(sources: [stage]))
        try await waitFor { await held.entered("child") }
        check(await pane.startForeground(.copy([fixture.references[1]], to: .local(alias))), .overlap)
        await held.release("child")
        try await waitFor { admission.activeBackgroundID == nil }

        let sourceAlias = fixture.root.appendingPathComponent("source-alias")
        try FileManager.default.createSymbolicLink(at: sourceAlias, withDestinationURL: fixture.sources[1])
        _ = await trash.enqueue(.trash(sources: [sourceAlias]))
        try await waitFor { await held.entered(sourceAlias.lastPathComponent) }
        check(await pane.startForeground(.copy([fixture.references[1]], to: .local(fixture.target))), .overlap)
        await held.release(sourceAlias.lastPathComponent)
    }

    func testOverlappingFIFOWorkStartsOnlyWhenTheForegroundClaimParks() async throws {
        let fixture = try makeFixture()
        let held = TransferSteps()
        let admission = OperationAdmissionOrder()
        let trash = FileOperationQueue(operations: HeldTrash(steps: held), admission: admission)
        let pane = PaneOperationQueue(executor: fixture.executor, resolveConflict: { _ in
            await held.hold("conflict")
            return .replaceAll
        }, admission: admission)
        addTeardownBlock { await pane.shutdown(); await trash.shutdown() }
        let destinations = try fixture.collisions()

        let transfer = PaneOperation.copy(fixture.references, to: .local(fixture.target))
        check(await pane.startForeground(transfer), .started)
        try await waitFor { await held.entered("conflict") }
        let earlier = await trash.enqueue(.trash(sources: [destinations[1]]))
        check(await trash.snapshot().operations.first?.state, .queued)
        check(admission.activeBackgroundID, nil)
        check(await pane.handoffForeground(transfer.id), .finishingCurrentItem)
        check(admission.activeBackgroundID, nil)
        await held.release("conflict")
        try await waitFor { await held.entered(destinations[1].lastPathComponent) }
        check(admission.activeBackgroundID, earlier)
        check(await pane.snapshot().operations.first?.phase, .backgroundWaiting)

        let disjoint = try makeFixture()
        let another = PaneOperation.copy(disjoint.references, to: .local(disjoint.target))
        check(await pane.startForeground(another), .started)
        try await waitFor { await pane.snapshot().operations.contains { $0.id == another.id && $0.state == .completed } }
        await held.release(destinations[1].lastPathComponent)
        try await waitFor { await pane.snapshot().operations.first?.state == .completed }
    }

    func testDisjointOutputsCanTransferIntoTheSameFolder() async throws {
        let fixture = try makeFixture()
        let destinations = try fixture.collisions()
        let held = TransferSteps()
        let pane = PaneOperationQueue(executor: fixture.executor, resolveConflict: { conflict in
            if case .local(let url) = conflict.destination, url == destinations[0] {
                await held.hold("first conflict")
                return .keepBoth
            }
            return .replace
        })
        addTeardownBlock { await pane.shutdown() }
        let background = await pane.enqueue(.copy([fixture.references[0]], to: .local(fixture.target)))
        try await waitFor { await held.entered("first conflict") }

        let sameOutput = PaneOperation.copy([fixture.references[1]], to: .local(fixture.target), named: "first")
        let alternateName = PaneOperation.copy([fixture.references[1]], to: .local(fixture.target), named: "first (2)")
        check(await pane.startForeground(sameOutput), .overlap)
        check(await pane.startForeground(alternateName), .overlap)
        let independent = PaneOperation.copy([fixture.references[1]], to: .local(fixture.target))
        check(await pane.startForeground(independent), .started)
        await pane.waitUntilFinished(independent.id)
        XCTAssertEqual(try String(contentsOf: destinations[1], encoding: .utf8), "second")
        XCTAssertEqual(try String(contentsOf: destinations[0], encoding: .utf8), "old")

        await held.release("first conflict")
        await pane.waitUntilFinished(background)
        let kept = fixture.target.appendingPathComponent("first (2)")
        XCTAssertEqual(try String(contentsOf: kept, encoding: .utf8), "first")
    }

    func testAdoptsImmediatelyAndCompletionWinsTheLastItemRace() async throws {
        let fixture = try makeFixture()
        let held = TransferSteps()
        _ = try fixture.collisions()
        let admission = OperationAdmissionOrder()
        let pane = PaneOperationQueue(executor: fixture.executor, resolveConflict: { _ in
            await held.hold("conflict")
            return .replace
        }, admission: admission)
        addTeardownBlock { await pane.shutdown() }
        let transfer = PaneOperation.copy([fixture.references[0]], to: .local(fixture.target))
        check(await pane.startForeground(transfer), .started)
        try await waitFor { await held.entered("conflict") }
        check(await pane.startForeground(.copy([fixture.references[1]], to: .local(fixture.target))), .busy)
        check(await pane.handoffForeground(transfer.id), .backgroundRunning)
        check(admission.activeBackgroundID, transfer.id)
        check(await pane.snapshot().operations.first?.phase, .backgroundRunning)
        await pane.pause()
        check(await pane.snapshot().operations.first?.state, .paused)
        await held.release("conflict")
        try await waitFor { await pane.snapshot().operations.first?.report != nil }
        check(await pane.handoffForeground(transfer.id), .completed)
        await pane.discardCompletedEntry(transfer.id)
        check(await pane.handoffForeground(transfer.id), .completed)
    }

    func testPausedHandoffCanBeCancelledBeforeOrAfterParking() async throws {
        let fixture = try makeFixture()
        let held = TransferSteps()
        let targets = try fixture.collisions()
        let pane = PaneOperationQueue(executor: fixture.executor, resolveConflict: { _ in
            let key = Task.isCancelled ? "cancelled" : "park"
            await held.hold(key)
            return Task.isCancelled ? .cancelRemaining : .replace
        })
        addTeardownBlock { await pane.shutdown() }

        await pane.pause()
        let parked = PaneOperation.move(fixture.references, to: .local(fixture.target))
        check(await pane.startForeground(parked), .started)
        try await waitFor { await held.entered("park") }
        check(await pane.handoffForeground(parked.id), .finishingCurrentItem)
        check(await pane.cancelActiveBackground(), false)
        await held.release("park")
        try await waitFor { await pane.snapshot().operations.first?.phase == .backgroundWaiting }
        check(await pane.cancel(parked.id), true)
        try await waitFor { await pane.snapshot().operations.first?.report != nil }
        let report = await pane.snapshot().operations.first?.report
        XCTAssertEqual(report?.items.map(\.outcome), [.completed, .cancelled])
        XCTAssertEqual(try String(contentsOf: targets[1], encoding: .utf8), "old")

        await pane.discardCompletedEntries()
        let retiring = PaneOperation.copy([fixture.references[1]], to: .local(fixture.target))
        check(await pane.startForeground(retiring), .started)
        try await waitFor { await held.count("park") == 2 }
        check(await pane.handoffForeground(retiring.id), .finishingCurrentItem)
        check(await pane.cancel(retiring.id), true)
        try await waitFor { await pane.snapshot().operations.first?.report != nil }
        check(await pane.snapshot().operations.first?.report?.items.map(\.outcome), [.cancelled])
    }

    func testResumeChecksIdentityOfRemainingLocalSources() async throws {
        let fixture = try makeFixture()
        let held = TransferSteps()
        let targets = try fixture.collisions()
        let pane = PaneOperationQueue(executor: fixture.executor, resolveConflict: { _ in
            await held.hold("conflict")
            return .replaceAll
        })
        addTeardownBlock { await pane.shutdown() }

        await pane.pause()
        let transfer = PaneOperation.move(fixture.references, to: .local(fixture.target))
        check(await pane.startForeground(transfer), .started)
        try await waitFor { await held.entered("conflict") }
        check(await pane.handoffForeground(transfer.id), .finishingCurrentItem)
        await held.release("conflict")
        try await waitFor { await pane.snapshot().operations.first?.phase == .backgroundWaiting }
        check(await pane.pause(transfer.id), true)
        await pane.resume()
        check(await pane.snapshot().operations.first?.phase, .backgroundWaiting)
        try Data("replacement".utf8).write(to: fixture.sources[1], options: .atomic)
        check(await pane.resume(transfer.id), true)
        try await waitFor { await pane.snapshot().operations.first?.report != nil }
        let terminal = await pane.snapshot().operations.first
        XCTAssertEqual(terminal?.report?.items.first?.outcome, .completed)
        guard case .failed(let reason) = terminal?.report?.items.last?.outcome else { return XCTFail("Expected changed source to fail") }
        XCTAssertTrue(reason.contains("source changed"), reason)
        XCTAssertEqual(try String(contentsOf: fixture.sources[1], encoding: .utf8), "replacement")
        XCTAssertEqual(try String(contentsOf: targets[1], encoding: .utf8), "old")
    }

    func testArchiveMoveParksAfterSourceRemovalAndResumesItsOwnRewrittenArchive() async throws {
        let fixture = try makeFixture()
        let held = TransferSteps()
        let archive = fixture.root.appendingPathComponent("source.zip")
        _ = try ZipArchiveWriter.create(from: fixture.sources, at: archive)
        _ = try fixture.collisions()
        let pane = PaneOperationQueue(executor: fixture.executor, resolveConflict: { _ in
            await held.hold("conflict")
            return .replaceAll
        })
        addTeardownBlock { await pane.shutdown() }
        await pane.pause()
        let sources = fixture.sources.map { PaneEntryReference.archive(archiveURL: archive, path: $0.lastPathComponent) }
        let transfer = PaneOperation.move(sources, to: .local(fixture.target))
        check(await pane.startForeground(transfer), .started)
        try await waitFor { await held.entered("conflict") }
        check(await pane.handoffForeground(transfer.id), .finishingCurrentItem)
        await held.release("conflict")
        try await waitFor { await pane.snapshot().operations.first?.phase == .backgroundWaiting }
        XCTAssertEqual(try ZipArchive(url: archive).entries.count, 1)
        let targetNames = try FileManager.default.contentsOfDirectory(atPath: fixture.target.path)
        XCTAssertFalse(targetNames.contains { $0.hasPrefix(".wscommander-") })
        await pane.resume()
        try await waitFor { await pane.snapshot().operations.first?.report != nil }
        check(await pane.snapshot().operations.first?.report?.items.map(\.outcome), [.completed, .completed])
        XCTAssertTrue(try ZipArchive(url: archive).entries.isEmpty)
    }

    func testRemoteHandoffDoesNotSuspendChunkProgressOrUseANewSessionAfterDisconnect() async throws {
        let fixture = try makeFixture()
        let steps = TransferSteps()
        let remote = TransferServer(steps: steps)
        let replacement = TransferServer()
        let profile = RemoteConnectionProfile(id: "fixture", host: "fixture.invalid", username: "fixture", protocolKind: .sftp)
        let added = RemoteConnectionProfile(id: "added", host: "added.invalid", username: "fixture", protocolKind: .sftp)
        let sessions = RemotePaneSessionRegistry()
        let initial = RemotePaneLocationProvider(profiles: [profile], sessions: sessions) { _ in remote }
        let updated = RemotePaneLocationProvider(profiles: [profile, added], sessions: sessions) { _ in replacement }
        try await initial.connect(profileID: profile.id)
        let admission = OperationAdmissionOrder()
        let pane = FileOperationQueue(paneOperations: PaneFileOperations(remote: initial), admission: admission)
        addTeardownBlock { await pane.shutdown() }

        await pane.pause()
        let transfer = PaneOperation.copy(fixture.references, to: .remote(profileID: profile.id, path: "/upload"))
        check(await pane.startForeground(transfer), .started)
        try await waitFor { await steps.entered("upload") }
        let foreground = await row(transfer.id, in: pane)?.progress
        XCTAssertEqual(foreground?.totalBytes, 11)
        XCTAssertEqual(foreground?.completedBytes, 1)
        XCTAssertEqual(foreground?.completedItems, 0)
        check(await pane.handoffForeground(transfer.id), .finishingCurrentItem)
        check(await row(transfer.id, in: pane)?.progress, foreground)
        check(await pane.paneSnapshot()?.activeProgress, foreground)
        await steps.release("upload")
        try await waitFor { await self.row(transfer.id, in: pane)?.phase == .backgroundWaiting }
        check(await row(transfer.id, in: pane)?.progress.bytesCopied, 5)
        check(await pane.paneSnapshot()?.activeProgress.completedBytes, 5)
        check(await pane.paneSnapshot()?.activeProgress.totalBytes, 11)
        check(await remote.uploads, ["/upload/first"])

        await initial.disconnect(profileID: profile.id)
        try await updated.connect(profileID: profile.id)
        let queued = PaneOperation.copy([fixture.references[0]], to: .remote(profileID: added.id, path: "/new"))
        await pane.enqueue(queued)
        await pane.updatePaneExecutor(PaneFileOperations(remote: updated))
        await pane.resume()
        try await waitFor { await self.row(queued.id, in: pane)?.report != nil }
        let outcomes = await row(transfer.id, in: pane)?.report?.items.map(\.outcome)
        XCTAssertEqual(outcomes?.first, .completed)
        guard case .failed(let reason) = outcomes?.last else { return XCTFail("Expected disconnected transfer to stop") }
        XCTAssertTrue(reason.contains("disconnected"), reason)
        check(await replacement.uploads, ["/new/first"])
        check(await row(queued.id, in: pane)?.state, .completed)
    }

    func testCancelledPausedTransferDropsUnpublishedCoverageAndKeepsRateCounter() async throws {
        let fixture = try makeFixture()
        let steps = TransferSteps()
        let server = TransferServer(steps: steps)
        let profile = RemoteConnectionProfile(id: "progress", host: "fixture.invalid", username: "fixture", protocolKind: .sftp)
        let provider = RemotePaneLocationProvider(profiles: [profile]) { _ in server }
        let queue = FileOperationQueue(paneOperations: PaneFileOperations(remote: provider))
        addTeardownBlock { await queue.shutdown() }
        let transfer = PaneOperation.copy([fixture.references[0]], to: .remote(profileID: profile.id, path: "/out"))
        let id = await queue.enqueue(transfer)
        try await waitFor { await steps.entered("upload") }
        let running = await row(id, in: queue)?.progress
        XCTAssertEqual(running?.completedBytes, 1)
        XCTAssertEqual(running?.totalBytes, 5)

        await queue.pause()
        check(await row(id, in: queue)?.state, .paused)
        check(await row(id, in: queue)?.progress, running)
        check(await queue.cancel(id), true)
        try await waitFor { await self.row(id, in: queue)?.report != nil }
        let cancelled = await row(id, in: queue)
        XCTAssertEqual(cancelled?.state, .cancelled)
        XCTAssertEqual(cancelled?.progress.totalBytes, 5)
        XCTAssertEqual(cancelled?.progress.completedBytes, 0)
        XCTAssertEqual(cancelled?.progress.bytesCopied, 1)
    }

    func testHandoffBeforeFirstSelectedItemParksWithZeroProgress() async throws {
        let fixture = try makeFixture()
        let steps = TransferSteps()
        let remote = TransferServer(listing: steps)
        let profile = RemoteConnectionProfile(id: "fixture", host: "fixture.invalid", username: "fixture", protocolKind: .sftp)
        let provider = RemotePaneLocationProvider(profiles: [profile]) { _ in remote }
        let pane = PaneOperationQueue(executor: PaneFileOperations(remote: provider))
        addTeardownBlock { await pane.shutdown() }
        await pane.pause()

        let transfer = PaneOperation.copy([.remote(profileID: profile.id, path: "/remote/file")], to: .local(fixture.target))
        check(await pane.startForeground(transfer), .started)
        try await waitFor { await steps.entered("list") }
        check(await pane.handoffForeground(transfer.id), .finishingCurrentItem)
        await steps.release("list")
        try await waitFor { await pane.snapshot().operations.first?.phase == .backgroundWaiting }
        check(await pane.snapshot().operations.first?.progress.completedItems, 0)
        check(await remote.downloads, [])
        check(await pane.cancel(transfer.id), true)
        try await waitFor { await pane.snapshot().operations.first?.state == .cancelled }
    }

    func testActiveRemoteProfileCannotBeUsedInBothSlots() async throws {
        let fixture = try makeFixture()
        let steps = TransferSteps()
        let remote = TransferServer(steps: steps)
        let profile = RemoteConnectionProfile(id: "fixture", host: "fixture.invalid", username: "fixture", protocolKind: .sftp)
        let provider = RemotePaneLocationProvider(profiles: [profile]) { _ in remote }
        let pane = PaneOperationQueue(executor: PaneFileOperations(remote: provider))
        addTeardownBlock { await pane.shutdown() }

        let first = PaneOperation.copy([fixture.references[0]], to: .remote(profileID: profile.id, path: "/one"))
        await pane.enqueue(first)
        try await waitFor { await steps.entered("upload") }
        let second = PaneOperation.copy([fixture.references[1]], to: .remote(profileID: profile.id, path: "/two"))
        check(await pane.startForeground(second), .overlap)
        let disjoint = PaneOperation.copy([fixture.references[1]], to: .local(fixture.target))
        check(await pane.startForeground(disjoint), .started)
        try await waitFor { await pane.snapshot().operations.contains { $0.id == disjoint.id && $0.state == .completed } }
        await steps.release("upload")
    }

    func testInteractiveRenameSharesForegroundClaimsAndShutdownFreezesBothQueues() async throws {
        let fixture = try makeFixture()
        let held = TransferSteps()
        let admission = OperationAdmissionOrder()
        let pane = PaneOperationQueue(executor: fixture.executor, resolveConflict: { _ in
            await held.hold("conflict")
            return Task.isCancelled ? .cancelRemaining : .replaceAll
        }, admission: admission)
        let trash = FileOperationQueue(operations: HeldTrash(steps: held), admission: admission)
        addTeardownBlock { await pane.shutdown(); await trash.shutdown() }

        let extra = fixture.sources[0].deletingLastPathComponent().appendingPathComponent("extra")
        let selectable = fixture.sources[0].deletingLastPathComponent().appendingPathComponent("keep (2)")
        try Data().write(to: extra)
        try Data().write(to: selectable)
        let extraEntry = PaneEntry(id: .local(extra.path), reference: .local(extra), name: extra.lastPathComponent,
                                   kind: .file, size: nil, modifiedAt: nil)
        let rename = try await InteractiveRenameSource(capturing: extraEntry)
        _ = try fixture.collisions()
        await pane.pause()
        let transfer = PaneOperation.copy(fixture.references + [.local(selectable)], to: .local(fixture.target))
        check(await pane.startForeground(transfer), .started)
        try await waitFor { await held.entered("conflict") }
        let denied = await fixture.executor.renameInteractively(rename, to: "keep", settings: .init(), admission: admission,
                                                                  resolveConflict: { _ in .skip }, confirmUnconfirmedName: { _ in false })
        guard case .failed = denied.items.first?.outcome else { return XCTFail("Expected Keep Both namespace to overlap") }
        let disjoint = await fixture.executor.renameInteractively(rename, to: "new", settings: .init(), admission: admission,
                                                                    resolveConflict: { _ in .skip }, confirmUnconfirmedName: { _ in false })
        XCTAssertTrue(disjoint.succeeded)

        check(await pane.handoffForeground(transfer.id), .finishingCurrentItem)
        await held.release("conflict")
        try await waitFor { await pane.snapshot().operations.first?.phase == .backgroundWaiting }
        let active = await trash.enqueue(.trash(sources: [fixture.root.appendingPathComponent("trash")]))
        // Trash is a separate queue and already sees the parked transfer at the FIFO head.
        check(admission.activeBackgroundID, nil)
        let queued = await pane.enqueue(.createDirectory(named: "never", in: .local(fixture.target)))
        admission.freeze()
        check(await pane.startForeground(.copy(fixture.references, to: .local(fixture.target))), .stopped)
        check(await pane.handoffForeground(transfer.id), .stopped)
        let refused = await fixture.executor.renameInteractively(rename, to: "stopped", settings: .init(), admission: admission,
                                                                   resolveConflict: { _ in .skip }, confirmUnconfirmedName: { _ in false })
        XCTAssertTrue(refused.wasCancelled)
        async let paneStopped: Void = pane.shutdown()
        async let trashStopped: Void = trash.shutdown()
        _ = await (paneStopped, trashStopped)
        let rows = await pane.snapshot().operations
        XCTAssertEqual(rows.first { $0.id == transfer.id }?.report?.items.map(\.outcome), [.completed, .cancelled, .cancelled])
        XCTAssertEqual(rows.first { $0.id == queued }?.hasStarted, false)
        XCTAssertEqual(rows.first { $0.id == queued }?.state, .cancelled)
        check(await trash.snapshot().operations.first { $0.id == active }?.state, .cancelled)
        check(await held.entered("trash"), false)
        let afterFreeze = await pane.enqueue(.createDirectory(named: "also-never", in: .local(fixture.target)))
        check(await pane.snapshot().operations.first { $0.id == afterFreeze }?.state, .cancelled)
        check(admission.activeBackgroundID, nil)
    }

    private func makeFixture() throws -> TransferFixture {
        let fixture = try TransferFixture()
        addTeardownBlock { try FileManager.default.removeItem(at: fixture.root) }
        return fixture
    }

    private func row(_ id: UUID, in queue: FileOperationQueue) async -> QueuedPaneOperationSnapshot? {
        await queue.paneSnapshot()?.operations.first { $0.id == id }
    }

    private func waitFor(file: StaticString = #filePath, line: UInt = #line,
                         _ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await condition()) {
            guard ContinuousClock.now < deadline else {
                XCTFail("Expected transfer state was not reached", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    private func check<T: Equatable>(_ actual: T, _ expected: T, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual, expected, file: file, line: line)
    }
}

private struct TransferFixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let executor = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: []))
    let sources: [URL]
    let target: URL
    var references: [PaneEntryReference] { sources.map(PaneEntryReference.local) }

    init() throws {
        let source = root.appendingPathComponent("source", isDirectory: true)
        target = root.appendingPathComponent("target", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        sources = try ["first", "second"].map { name in
            let url = source.appendingPathComponent(name)
            try Data(name.utf8).write(to: url)
            return url
        }
    }

    func collisions() throws -> [URL] {
        try sources.map { source in
            let url = target.appendingPathComponent(source.lastPathComponent)
            try Data("old".utf8).write(to: url)
            return url
        }
    }
}

private actor TransferSteps {
    private var counts: [String: Int] = [:]
    private var waits: [String: CheckedContinuation<Void, Never>] = [:]

    func hold(_ step: String) async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                counts[step, default: 0] += 1
                if Task.isCancelled { continuation.resume() }
                else { waits[step] = continuation }
            }
        } onCancel: {
            Task { await self.release(step) }
        }
    }

    func count(_ step: String) -> Int { counts[step, default: 0] }
    func entered(_ step: String) -> Bool { count(step) > 0 }
    func release(_ step: String) { waits.removeValue(forKey: step)?.resume() }
}

private final class TransferStarts: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [UUID] = []
    var ids: [UUID] { lock.withLock { values } }
    func record(_ id: UUID) { lock.withLock { values.append(id) } }
}

private struct HeldTrash: FileOperations {
    let steps: TransferSteps
    func perform(_ operation: FileOperation, resolveConflict: @escaping @Sendable (FileConflict) async -> ConflictResolution,
                 progress: @escaping @Sendable (FileOperationProgress) -> Void) async -> FileOperationReport {
        guard case .trash(let sources, _, _) = operation, let source = sources.first else {
            return FileOperationReport(items: [], wasCancelled: true)
        }
        await steps.hold(source.lastPathComponent)
        return FileOperationReport(items: [.init(source: source, destination: nil,
                                                 outcome: Task.isCancelled ? .cancelled : .completed)],
                                   wasCancelled: Task.isCancelled)
    }
}

private actor TransferServer: RemoteFileSystem {
    private let steps: TransferSteps?
    private let listing: TransferSteps?
    private(set) var uploads: [String] = []
    private(set) var downloads: [String] = []
    init(steps: TransferSteps? = nil, listing: TransferSteps? = nil) {
        self.steps = steps
        self.listing = listing
    }
    func list(path: String) async throws -> [RemoteEntry] {
        await listing?.hold("list")
        return []
    }
    func upload(from localURL: URL, to remotePath: String, conflict: RemoteConflictPolicy,
                progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
        uploads.append(remotePath)
        progress(.init(path: remotePath, bytesTransferred: 1, totalBytes: 5))
        if uploads.count == 1 { await steps?.hold("upload") }
        try Task.checkCancellation()
        progress(.init(path: remotePath, bytesTransferred: 5, totalBytes: 5))
        return .completed
    }
    func download(from remotePath: String, to localURL: URL, conflict: RemoteConflictPolicy,
                  progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
        downloads.append(remotePath)
        throw RemoteFileSystemError.notFound(remotePath)
    }
    func makeDirectory(path: String) async throws {}
    func delete(path: String, isDirectory: Bool) async throws {}
    func rename(from sourcePath: String, to destinationPath: String) async throws {}
    func disconnect() async {}
}
