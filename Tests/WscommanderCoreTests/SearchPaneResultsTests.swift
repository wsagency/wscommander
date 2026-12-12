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

    func testRealPathWithArchiveDelimiterRemainsAFeedableHit() throws {
        let archive = root.appendingPathComponent("fixture.zip")
        _ = try ZipArchiveWriter.create(from: [a], at: archive)
        let directory = root.appendingPathComponent("fixture.zip!", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let realHit = directory.appendingPathComponent("same.txt")
        try Data("local".utf8).write(to: realHit)
        let report = try SearchCriteria.walk(roots: [root], criteria: SearchCriteria(namePatterns: "same.txt", searchArchives: true))
        let hits = report.matches.filter { $0.url.path == realHit.path }
        XCTAssertEqual(hits.filter(\.isArchiveMember).count, 1)
        XCTAssertEqual(hits.filter { !$0.isArchiveMember }.count, 1)
    }

    func testRenamingOneHitKeepsItsNamesakeAndOtherTabsIndependent() async throws {
        let original = SearchPaneResults(query: "*", roots: [root], urls: [a, b])
        var feed = original
        let renamed = a.deletingLastPathComponent().appendingPathComponent("renamed.txt")
        try FileManager.default.moveItem(at: a, to: renamed)
        feed.recordRenames([a.standardizedFileURL.path: renamed])
        let updated = try await feed.listing()
        XCTAssertEqual(updated.entries.map(\.id), [.local(renamed.path), .local(b.path)])
        XCTAssertEqual(original.urls, [a, b])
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
