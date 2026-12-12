import Foundation
import XCTest
@testable import WscommanderCore

final class SearchPaneResultsTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var a: URL { root.appendingPathComponent("A/same.txt") }
    private var b: URL { root.appendingPathComponent("B/same.txt") }
    private var target: URL { root.appendingPathComponent("target", isDirectory: true) }
    private let executor = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: []))

    override func setUpWithError() throws {
        for folder in [a.deletingLastPathComponent(), b.deletingLastPathComponent(), target] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("a".utf8).write(to: a)
        try Data("b".utf8).write(to: b)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    func testSnapshotDeduplicatesByPathAndRefreshesOnlyCapturedItems() async throws {
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let feed = SearchPaneResults(query: "*", roots: [root], urls: [a, b, a, target, link])
        let first = try await feed.listing()
        XCTAssertEqual(first.entries.map(\.reference), [a, b, target, link].map(PaneEntryReference.local))
        XCTAssertEqual(first.entries.map(\.kind), [.file, .file, .directory, .symbolicLink])
        XCTAssertEqual(Set(first.entries.map(\.id)).count, 4)
        try FileManager.default.removeItem(at: a)
        try Data("longer".utf8).write(to: b)
        try Data().write(to: target.appendingPathComponent("new"))
        let second = try await feed.listing()
        XCTAssertEqual(second.entries.map(\.reference), [b, target, link].map(PaneEntryReference.local))
        XCTAssertEqual(second.entries.first?.size, 6)
    }

    func testDelayedFeedUsesTheMatchPublishedBeforeSearchCompletion() async throws {
        let file = a
        let saved = target.appendingPathComponent("saved")
        let folder = file.deletingLastPathComponent()
        let criteria = SearchCriteria(namePatterns: "same.txt", attributes: SearchAttributeFilter(kind: .filesOnly))
        let report = try SearchCriteria.walk(roots: [folder], criteria: criteria, capturePaneHits: true) { update in
            guard let match = update.match else { return }
            XCTAssertNotNil(match.paneHit)
            do {
                try FileManager.default.moveItem(at: file, to: saved)
                try Data("replacement".utf8).write(to: file)
            } catch { XCTFail("Could not replace the streamed hit: \(error)") }
        }
        let completed = SearchPaneResults(query: "same.txt", roots: [folder], hits: report.matches.compactMap(\.paneHit))
        XCTAssertEqual(completed.urls, [file])
        let first = try await completed.listing()
        XCTAssertTrue(first.entries.isEmpty)
        XCTAssertEqual(try Data(contentsOf: saved), Data("a".utf8))
        XCTAssertEqual(try Data(contentsOf: file), Data("replacement".utf8))
    }

    func testRepeatedFeedFromFilesOnlySearchCannotAdoptPopulatedDirectory() async throws {
        let criteria = SearchCriteria(namePatterns: "same.txt", attributes: SearchAttributeFilter(kind: .filesOnly))
        let report = try SearchCriteria.walk(roots: [root], criteria: criteria, capturePaneHits: true)
        let completed = SearchPaneResults(query: "same.txt", roots: [root], hits: report.matches.compactMap(\.paneHit))
        var tab = completed
        let first = try await tab.listing()
        XCTAssertEqual(first.entries.map(\.id), [.local(a.path), .local(b.path)])
        tab.recordListing(first)
        try FileManager.default.moveItem(at: b, to: target.appendingPathComponent("saved"))
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: false)
        let child = b.appendingPathComponent("unrelated")
        try Data("keep".utf8).write(to: child)
        let refresh = try await tab.listing()
        tab.recordListing(refresh)
        XCTAssertEqual(tab.urls, [a])
        let repeated = try await completed.listing()
        XCTAssertEqual(repeated.entries.map(\.id), [.local(a.path)])
        XCTAssertEqual(try Data(contentsOf: child), Data("keep".utf8))
    }

    func testIndexedPathCaptureRejectsMissingAndRedirectedParents() async throws {
        let missing = target.appendingPathComponent("missing")
        let types = ["public.plain-text", "public.data", "public.item"]
        let creation = try XCTUnwrap(a.resourceValues(forKeys: [.creationDateKey]).creationDate)
        XCTAssertNil(SearchPaneHit(indexedURL: a, creationDate: nil, contentTypeTree: types))
        XCTAssertNil(SearchPaneHit(indexedURL: a, creationDate: creation.addingTimeInterval(-5), contentTypeTree: types))
        XCTAssertNil(SearchPaneHit(indexedURL: missing, creationDate: creation, contentTypeTree: types))
        let hits = try [a, b].compactMap { url in
            SearchPaneHit(indexedURL: url, creationDate: try url.resourceValues(forKeys: [.creationDateKey]).creationDate,
                          contentTypeTree: types)
        }
        XCTAssertEqual(hits.map(\.url), [a, b])
        let folder = b.deletingLastPathComponent()
        let saved = root.appendingPathComponent("original")
        try FileManager.default.moveItem(at: folder, to: saved)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try FileManager.default.linkItem(at: saved.appendingPathComponent("same.txt"), to: b)
        try Data().write(to: missing)
        let completed = SearchPaneResults(query: "*", roots: [root], hits: hits)
        let listing = try await completed.listing()
        XCTAssertEqual(listing.entries.map(\.id), [.local(a.path)])
    }

    func testIndexedHitRequiresOriginalTypeAndPreciseBirthBeforeAnyFeed() async throws {
        let files = FileManager.default
        let second = Date(timeIntervalSince1970: 1_700_000_000)
        let original = second.addingTimeInterval(0.25)
        let replacement = second.addingTimeInterval(0.75)
        let fileTypes = ["public.plain-text", "public.data", "public.item"]
        let folderTypes = ["public.folder", "public.directory", "public.item"]
        try files.setAttributes([.creationDate: original], ofItemAtPath: a.path)
        XCTAssertNil(SearchPaneHit(indexedURL: a, creationDate: original))
        XCTAssertNil(SearchPaneHit(indexedURL: a, creationDate: original, contentTypeTree: ["public.item"]))
        XCTAssertNil(SearchPaneHit(indexedURL: a, creationDate: original, contentTypeTree: folderTypes))
        XCTAssertNil(SearchPaneHit(indexedURL: a, creationDate: second, contentTypeTree: fileTypes))
        XCTAssertNil(SearchPaneHit(indexedURL: a, creationDate: original.addingTimeInterval(0.0000005), contentTypeTree: fileTypes))
        let hit = try XCTUnwrap(SearchPaneHit(indexedURL: a, creationDate: original, contentTypeTree: fileTypes))
        let completed = SearchPaneResults(query: "*", roots: [root], hits: [hit])
        let first = try await completed.listing()
        XCTAssertEqual(first.entries.map(\.id), [.local(a.path)])

        try files.moveItem(at: a, to: target.appendingPathComponent("saved"))
        try files.createDirectory(at: a, withIntermediateDirectories: false)
        let child = a.appendingPathComponent("unrelated")
        try Data("keep".utf8).write(to: child)
        try files.setAttributes([.creationDate: replacement], ofItemAtPath: a.path)
        XCTAssertNil(SearchPaneHit(indexedURL: a, creationDate: second, contentTypeTree: fileTypes))
        XCTAssertNil(SearchPaneHit(indexedURL: a, creationDate: second, contentTypeTree: folderTypes))
        XCTAssertNil(SearchPaneHit(indexedURL: a, creationDate: original, contentTypeTree: folderTypes))
        XCTAssertNil(SearchPaneHit(indexedURL: a, creationDate: replacement, contentTypeTree: fileTypes))
        XCTAssertNotNil(SearchPaneHit(indexedURL: a, creationDate: replacement, contentTypeTree: folderTypes))
        for snapshot in [SearchPaneResults(query: "*", roots: [root], hits: [hit]), completed] {
            let listing = try await snapshot.listing()
            XCTAssertTrue(listing.entries.isEmpty)
        }
        try files.setAttributes([.creationDate: second], ofItemAtPath: a.path)
        XCTAssertNil(SearchPaneHit(indexedURL: a, creationDate: second, contentTypeTree: folderTypes))
        XCTAssertEqual(try Data(contentsOf: child), Data("keep".utf8))
    }

    func testExplicitRootsPinTheLinkItselfEvenWhenMatchingThroughIt() async throws {
        let link = root.appendingPathComponent("alias.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: a)
        let criteria = SearchCriteria(namePatterns: "*.txt", content: .init(text: "a"), followSymlinks: true)
        let walk = try SearchCriteria.walk(roots: [link, a], criteria: criteria, capturePaneHits: true)
        let feed = SearchPaneResults(query: "*.txt", roots: [link, a], hits: walk.matches.compactMap(\.paneHit))
        let first = try await feed.listing()
        XCTAssertEqual(first.entries.map(\.kind), [.symbolicLink, .file])
        try FileManager.default.moveItem(at: link, to: target.appendingPathComponent("old-link"))
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: a)
        let repeated = try await feed.listing()
        XCTAssertEqual(repeated.entries.map(\.id), [.local(a.path)])
    }

    func testOverwriteKeepsWinningIdentityInBothOrders() async throws {
        let destination = a.deletingLastPathComponent().appendingPathComponent("other.txt")
        try Data("discard".utf8).write(to: destination)
        var forward = SearchPaneResults(query: "*", roots: [root], urls: [a, destination])
        var reverse = SearchPaneResults(query: "*", roots: [root], urls: [destination, a])
        let first = try await forward.listing()
        let second = try await reverse.listing()
        forward.recordListing(first)
        reverse.recordListing(second)
        let winner = try XCTUnwrap(first.entries.first)
        let source = try await InteractiveRenameSource(capturing: winner)
        let report = await executor.renameInteractively(source, to: destination.lastPathComponent, settings: .init(),
            admission: OperationAdmissionOrder(), resolveConflict: { _ in .replace }, confirmUnconfirmedName: { _ in false })
        XCTAssertTrue(report.succeeded)
        for var feed in [forward, reverse] {
            feed.recordRenames([a.path: destination])
            XCTAssertEqual(feed.urls, [destination])
            let after = try await feed.listing()
            XCTAssertEqual(after.entries.map(\.id), [.local(destination.path)])
            XCTAssertEqual(after.entries.first?.searchIdentity, winner.searchIdentity)
        }
        XCTAssertEqual(try Data(contentsOf: destination), Data("a".utf8))
    }

    func testOverwriteMarksAndCopyFollowOriginalSourcesInBothOrders() async throws {
        let overwritten = a.deletingLastPathComponent().appendingPathComponent("overwritten.txt")
        try Data("discard".utf8).write(to: overwritten)
        let snapshots = [[a, overwritten, b], [overwritten, a, b]].map {
            SearchPaneResults(query: "*", roots: [root], urls: $0)
        }
        let before = try await snapshots[0].listing()
        let source = try await InteractiveRenameSource(capturing: XCTUnwrap(before.entries.first))
        let report = await executor.renameInteractively(source, to: overwritten.lastPathComponent, settings: .init(),
            admission: OperationAdmissionOrder(), resolveConflict: { _ in .replace }, confirmUnconfirmedName: { _ in false })
        XCTAssertTrue(report.succeeded)
        for snapshot in snapshots {
            for markWinner in [false, true] {
                var feed = snapshot
                let marks = SearchSourcePins(before.entries.filter {
                    $0.id == .local(b.path) || $0.id == .local(markWinner ? a.path : overwritten.path)
                })
                feed.recordRenames([a.path: overwritten])
                let after = try await feed.listing()
                let retained = feed.recordListing(after, preserving: marks)
                let expected: Set<PaneEntryID> = markWinner ? [.local(overwritten.path), .local(b.path)] : [.local(b.path)]
                XCTAssertEqual(retained, expected)
                let selected = PaneSelectionModel(selectedIDs: retained).effectiveSelectedEntries(in: after.entries)
                let output = target.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
                let copy = await executor.perform(.copy(selected.map(\.reference), to: .local(output)).pinning(SearchSourcePins(selected)))
                XCTAssertTrue(copy.succeeded)
                XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent(b.lastPathComponent)), Data("b".utf8))
                XCTAssertEqual(FileManager.default.fileExists(atPath: output.appendingPathComponent(overwritten.lastPathComponent).path), markWinner)
            }
        }
    }

    func testSimultaneousSwapRetainsBothOriginalIdentities() async throws {
        let other = a.deletingLastPathComponent().appendingPathComponent("other.txt")
        try Data("other".utf8).write(to: other)
        var feed = SearchPaneResults(query: "*", roots: [root], urls: [a, other])
        let first = try await feed.listing()
        let plan = BatchRenamePlan(pairs: [.init(source: a, destination: other), .init(source: other, destination: a)])
        let report = BatchRenameExecutor(searchSources: SearchSourcePins(first.entries)).execute(plan)
        XCTAssertEqual(report.items.map(\.outcome), [.completed, .completed])
        feed.recordRenames([a.path: other, other.path: a])
        let after = try await feed.listing()
        XCTAssertEqual(after.entries.map(\.id), [.local(other.path), .local(a.path)])
        XCTAssertEqual(after.entries.map(\.searchIdentity), first.entries.map(\.searchIdentity))
        let marked = SearchSourcePins([try XCTUnwrap(first.entries.first)])
        XCTAssertEqual(feed.recordListing(after, preserving: marked), [.local(other.path)])
    }

    func testRealPathWithArchiveDelimiterRemainsAFeedableHit() throws {
        let archive = root.appendingPathComponent("fixture.zip")
        _ = try ZipArchiveWriter.create(from: [a], at: archive)
        let directory = root.appendingPathComponent("fixture.zip!", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let realHit = directory.appendingPathComponent("same.txt")
        try Data("local".utf8).write(to: realHit)
        let report = try SearchCriteria.walk(roots: [root], criteria: SearchCriteria(namePatterns: "same.txt", searchArchives: true), capturePaneHits: true)
        let hits = report.matches.filter { $0.url.path == realHit.path }
        XCTAssertEqual(hits.filter(\.isArchiveMember).count, 1)
        XCTAssertEqual(hits.filter { !$0.isArchiveMember }.count, 1)
        XCTAssertNil(hits.first(where: \.isArchiveMember)?.paneHit)
        XCTAssertEqual(hits.compactMap(\.paneHit).map(\.url), [realHit])
    }

    func testRenamingOneHitKeepsItsNamesakeAndOtherTabsIndependent() async throws {
        let original = SearchPaneResults(query: "*", roots: [root], urls: [a, b])
        var feed = original
        let before = try await feed.listing()
        feed.recordListing(before)
        let renamed = a.deletingLastPathComponent().appendingPathComponent("renamed.txt")
        try FileManager.default.moveItem(at: a, to: renamed)
        feed.recordRenames([a.standardizedFileURL.path: renamed])
        let updated = try await feed.listing()
        XCTAssertEqual(updated.entries.map(\.id), [.local(renamed.path), .local(b.path)])
        XCTAssertEqual(original.urls, [a, b])
    }

    func testStaleFileReplacedWithPopulatedDirectoryRejectsWholeDeleteAndRefreshDropsHit() async throws {
        var feed = SearchPaneResults(query: "*", roots: [root], urls: [a, b])
        let first = try await feed.listing()
        feed.recordListing(first)
        let operation = PaneOperation.delete(first.entries.map(\.reference))
            .pinning(SearchSourcePins(first.entries)).withSettings(.init())
        try FileManager.default.moveItem(at: b, to: root.appendingPathComponent("old"))
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: false)
        let child = b.appendingPathComponent("unrelated")
        try Data("keep".utf8).write(to: child)

        let report = await executor.perform(operation)
        XCTAssertFalse(report.succeeded)
        XCTAssertEqual(try Data(contentsOf: a), Data("a".utf8))
        XCTAssertEqual(try Data(contentsOf: child), Data("keep".utf8))
        let refreshed = try await feed.listing()
        XCTAssertEqual(refreshed.entries.map(\.id), [.local(a.path)])
    }

    func testParentRedirectCannotDeleteEvenAnotherHardLinkOfTheListedItem() async throws {
        try FileManager.default.removeItem(at: b)
        try FileManager.default.linkItem(at: a, to: b)
        let feed = SearchPaneResults(query: "*", roots: [root], urls: [b])
        let first = try await feed.listing()
        let operation = PaneOperation.delete([.local(b)]).pinning(SearchSourcePins(first.entries))
        let folder = b.deletingLastPathComponent()
        try FileManager.default.moveItem(at: folder, to: root.appendingPathComponent("original"))
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: a.deletingLastPathComponent())
        let report = await executor.perform(operation)
        XCTAssertFalse(report.succeeded)
        XCTAssertEqual(try Data(contentsOf: a), Data("a".utf8))
    }

    func testReplacementCannotBeCopiedMovedPackedOrRenamedFromStaleSelection() async throws {
        let listing = try await SearchPaneResults(query: "*", roots: [root], urls: [b]).listing()
        let row = try XCTUnwrap(listing.entries.first)
        let pins = try JSONDecoder().decode(SearchSourcePins.self, from: JSONEncoder().encode(SearchSourcePins([row])))
        try FileManager.default.moveItem(at: b, to: root.appendingPathComponent("original"))
        try Data("replacement".utf8).write(to: b)
        for op in [PaneOperation.copy([row.reference], to: .local(target)), .move([row.reference], to: .local(target)),
                   .pack([row.reference], named: "test.zip", into: .local(target))] {
            let report = await executor.perform(op.pinning(pins).withConflictPolicy(.overwrite).withSettings(.init()))
            XCTAssertFalse(report.succeeded)
        }
        do {
            _ = try await InteractiveRenameSource(capturing: row)
            XCTFail("Captured an unrelated replacement for interactive rename")
        } catch { }
        let plan = BatchRenamePlan(pairs: [.init(source: b, newName: "new.txt")])
        let batch = BatchRenameExecutor(searchSources: pins).execute(plan)
        XCTAssertEqual(batch.validationIssues.first?.kind, .missingSource)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), [])
        XCTAssertEqual(try Data(contentsOf: b), Data("replacement".utf8))
    }

    func testConflictWaitDoesNotRecaptureReplacement() async throws {
        let listing = try await SearchPaneResults(query: "*", roots: [root], urls: [a]).listing()
        let output = target.appendingPathComponent("same.txt")
        try Data("destination".utf8).write(to: output)
        let input = a
        let operation = PaneOperation.move([.local(input)], to: .local(target)).pinning(SearchSourcePins(listing.entries))
        let report = await executor.perform(operation, resolveConflict: { _ in
            do { try Data("replacement".utf8).write(to: input, options: .atomic) }
            catch { return .cancelRemaining }
            return .replace
        })
        XCTAssertFalse(report.succeeded)
        XCTAssertEqual(try Data(contentsOf: input), Data("replacement".utf8))
        XCTAssertEqual(try Data(contentsOf: output), Data("destination".utf8))
    }

    func testPinnedBatchRenameChecksAgainBetweenValidationAndStaging() async throws {
        let listing = try await SearchPaneResults(query: "*", roots: [root], urls: [a, b]).listing()
        let batch = BatchRenameExecutor(searchSources: SearchSourcePins(listing.entries))
        let plan = BatchRenamePlan(pairs: [a, b].map { .init(source: $0, newName: "renamed") })
        let second = b
        let result = batch.execute(plan) { progress in
            if progress.phase == .staging, progress.currentURL == second {
                try? Data("replacement".utf8).write(to: second, options: .atomic)
            }
        }
        XCTAssertFalse(result.items.contains { $0.outcome == .completed })
        XCTAssertEqual(try Data(contentsOf: a), Data("a".utf8))
        XCTAssertEqual(try Data(contentsOf: b), Data("replacement".utf8))
        XCTAssertEqual(batch.execute(plan).validationIssues.first?.kind, .missingSource)
    }

    func testCollisionRejectsWholeCopyMoveAndPackEvenWithOverwrite() async throws {
        let sources = [a, b].map(PaneEntryReference.local)
        let destination = PaneLocation.local(target)
        for operation in [PaneOperation.copy(sources, to: destination), .move(sources, to: destination),
                          .pack(sources, named: "test.zip", into: destination)] {
            XCTAssertEqual(LocalSelectionConflict.check(operation), .duplicateName("same.txt"))
            let report = await executor.perform(operation.withConflictPolicy(.overwrite))
            guard case .unsupported = report.items.first?.outcome else { return XCTFail("Accepted conflicting sources") }
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), [])
            XCTAssertEqual(try Data(contentsOf: a), Data("a".utf8))
            XCTAssertEqual(try Data(contentsOf: b), Data("b".utf8))
        }
    }

    func testDistinctSourcesCopyMoveAndDeleteByExactPath() async throws {
        let c = b.deletingLastPathComponent().appendingPathComponent("other.txt")
        try Data("c".utf8).write(to: c)
        let sources = [a, c].map(PaneEntryReference.local)
        let copy = await executor.perform(.copy(sources, to: .local(target)))
        XCTAssertEqual(copy.items.map(\.outcome), [.completed, .completed])
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("same.txt")), Data("a".utf8))
        let moved = root.appendingPathComponent("moved", isDirectory: true)
        try FileManager.default.createDirectory(at: moved, withIntermediateDirectories: false)
        let move = await executor.perform(.move(sources, to: .local(moved)))
        XCTAssertEqual(move.items.map(\.outcome), [.completed, .completed])
        let delete = await executor.perform(.delete([.local(moved.appendingPathComponent("same.txt")), .local(target.appendingPathComponent("same.txt"))]))
        XCTAssertEqual(delete.items.map(\.outcome), [.completed, .completed])
        XCTAssertEqual(try Data(contentsOf: b), Data("b".utf8))
        XCTAssertEqual(try Data(contentsOf: moved.appendingPathComponent("other.txt")), Data("c".utf8))
    }

    func testBatchRenameScopesNamesPerFolderAndValidatesBeforeStaging() throws {
        let plan = BatchRenamePlan(pairs: [a, b].map { BatchRenamePair(source: $0, newName: "new.txt") })
        let executor = BatchRenameExecutor()
        let conflict = plan.pairs[1].destination
        try Data().write(to: conflict)
        let rejected = executor.execute(plan)
        XCTAssertEqual(rejected.validationIssues.first?.pairIndices, [1])
        XCTAssertEqual(try Data(contentsOf: a), Data("a".utf8))
        try FileManager.default.removeItem(at: conflict)
        XCTAssertEqual(executor.execute(plan).items.map(\.outcome), [.completed, .completed])
        XCTAssertEqual(try plan.pairs.map { try Data(contentsOf: $0.destination) }, ["a", "b"].map { Data($0.utf8) })
        let reverse = BatchRenamePlan(pairs: plan.pairs.map { BatchRenamePair(source: $0.destination, destination: $0.source) })
        XCTAssertEqual(executor.execute(reverse).items.map(\.outcome), [.completed, .completed])
    }

    func testNestedSelectionsAndCrossFolderRenameFailClosed() throws {
        let folder = a.deletingLastPathComponent()
        XCTAssertEqual(LocalSelectionConflict.check(.delete([.local(a), .local(folder)])), .nestedItems)
        let executor = BatchRenameExecutor()
        for pairs in [[BatchRenamePair(source: folder, newName: "other"), BatchRenamePair(source: a, newName: "child")],
                      [BatchRenamePair(source: a, destination: target.appendingPathComponent("new"))]] {
            XCTAssertEqual(executor.execute(BatchRenamePlan(pairs: pairs)).validationIssues.first?.kind, .differentDirectory)
            XCTAssertEqual(try Data(contentsOf: a), Data("a".utf8))
        }
    }
}
