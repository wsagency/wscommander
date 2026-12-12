import Foundation
import XCTest
@testable import WscommanderCore

final class ArchiveAnalyticsTests: XCTestCase {
    private enum Route: CaseIterable { case intoZIP, fromZIP }
    private enum Scenario: CaseIterable { case ordinary, replace, skipChild, skipItem, cancel, fail }

    func testLocalArchiveMovesMeasurePublishedPayloadInBothOrders() async throws {
        for route in Route.allCases {
            for folderFirst in [false, true] {
                for scenario in Scenario.allCases {
                    try await checkMove(route, folderFirst: folderFirst, scenario: scenario)
                }
            }
        }
    }

    private func checkMove(_ route: Route, folderFirst: Bool, scenario: Scenario) async throws {
        let label = "\(route) \(scenario) folderFirst=\(folderFirst)"
        let fixture = try AutomationFixture(self)
        let fm = FileManager.default
        let single = fixture.left.appendingPathComponent("first.txt")
        let folder = fixture.left.appendingPathComponent("retained")
        let archive = fixture.root.appendingPathComponent("case.zip")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("one".utf8).write(to: single)
        try Data("abcd".utf8).write(to: folder.appendingPathComponent("a"))
        try Data("efghij".utf8).write(to: folder.appendingPathComponent("b"))
        let conflict = scenario == .skipItem ? "first.txt" : "retained/a"
        let old = Data("OLD".utf8)
        let existing = fixture.right.appendingPathComponent(conflict)
        if scenario != .ordinary {
            try fm.createDirectory(at: existing.deletingLastPathComponent(), withIntermediateDirectories: true)
            try old.write(to: existing)
        }
        let destination: PaneLocation
        if route == .fromZIP {
            _ = try ZipArchiveWriter.create(from: [single, folder], at: archive)
            destination = .local(fixture.right)
        } else {
            // An implicit ZIP parent, as produced by zip -D, allows a child conflict.
            let prior = scenario == .ordinary ? fixture.file : existing
            let addition = ArchiveAddition(source: prior, path: scenario == .ordinary ? "unrelated" : conflict,
                                           includeSubdirectories: true, excludedPaths: [])
            _ = try ZipArchiveWriter.rewrite(archiveURL: fixture.archive, at: archive,
                                             plan: .init(additions: [addition]), progress: nil)
            destination = .archive(archiveURL: archive, innerPath: "")
        }
        let store = AnalyticsStore(url: fixture.root.appendingPathComponent("analytics.json"))
        let reached = scenario == .cancel ? expectation(description: "Conflict in \(label)") : nil
        let queue = PaneOperationQueue(executor: .init(remote: .init(profiles: [])), analytics: store,
                                       resolveConflict: { _ in
            switch scenario {
            case .replace: return .replace
            case .cancel:
                reached?.fulfill()
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                return .cancelRemaining
            case .fail:
                // The selected archive must still match when the operation tries to publish.
                try? Data("changed".utf8).write(to: archive, options: .atomic)
                return .replace
            default: return .skip
            }
        })
        let sources: [PaneEntryReference] = (folderFirst ? [folder, single] : [single, folder]).map {
            route == .fromZIP ? .archive(archiveURL: archive, path: $0.lastPathComponent) : .local($0)
        }
        let id = await queue.enqueue(.move(sources, to: destination), id: UUID(), mayStart: { true })
        if let reached {
            await fulfillment(of: [reached], timeout: 5)
            let accepted = await queue.cancel(id)
            XCTAssertTrue(accepted, label)
        }
        await queue.waitUntilFinished(id)
        let snapshot = await queue.snapshot()
        let job = try XCTUnwrap(snapshot.operations.first)
        let report = store.report(.all)
        let interrupted = scenario == .cancel || scenario == .fail
        let copied = scenario == .skipChild ? 6 : 0
        let moved = interrupted ? (folderFirst ? 0 : 3) : (scenario == .skipChild ? 3 : scenario == .skipItem ? 10 : 13)
        let movedItems = interrupted ? (folderFirst ? 0 : 1) : (scenario == .skipChild || scenario == .skipItem ? 1 : 2)
        XCTAssertEqual(report[.jobs], 1, label)
        XCTAssertEqual(report[.cancellations], scenario == .cancel ? 1 : 0, label)
        XCTAssertEqual(report[.errors], scenario == .fail ? 1 : 0, label)
        XCTAssertEqual(job.progress.completedBytes, Int64(copied + moved), label)
        XCTAssertEqual(report.operations["copy"]?.bytes ?? 0, Int64(copied), label)
        XCTAssertEqual(report.operations["move"]?.bytes ?? 0, Int64(moved), label)
        XCTAssertEqual(report.operations["copy"]?.items ?? 0, copied == 0 ? 0 : 1, label)
        XCTAssertEqual(report.operations["move"]?.items ?? 0, movedItems, label)
        XCTAssertEqual(report[.agentCopyBytes], copied, label)
        XCTAssertEqual(report[.agentMoveBytes], moved, label)
        XCTAssertEqual(report.routes.values.reduce(0) { $0 + $1.bytes }, Int64(copied + moved), label)
        if scenario == .skipChild {
            let entries = try ZipArchive(url: archive).entries
            let local = (route == .fromZIP ? fixture.right : fixture.left).appendingPathComponent("retained")
            XCTAssertEqual(try Data(contentsOf: local.appendingPathComponent("b")), Data("efghij".utf8), label)
            XCTAssertEqual(entries.first { $0.path == "retained/b" }?.uncompressedSize, 6, label)
            XCTAssertEqual(entries.first { $0.path == "retained/a" }?.uncompressedSize, route == .fromZIP ? 4 : 3, label)
        }
    }

    func testSkippedLinkKeepsArchiveSourceAndCountsOnlyPublishedFiles() async throws {
        for tar in [false, true] {
            for move in [false, true] {
                for withPayload in [false, true] {
                    let fixture = try AutomationFixture(self)
                    let folder = fixture.left.appendingPathComponent("folder")
                    let link = folder.appendingPathComponent("alias")
                    let file = folder.appendingPathComponent("regular")
                    let fm = FileManager.default
                    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
                    try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "../a.txt")
                    if withPayload { try Data("six123".utf8).write(to: file) }
                    let archive = fixture.root.appendingPathComponent(tar ? "case.tar" : "case.zip")
                    if tar {
                        _ = try TarArchiveWriter.create(from: [fixture.file], at: archive, options: .init(format: .tar))
                    } else {
                        _ = try ZipArchiveWriter.create(from: [fixture.file], at: archive)
                    }
                    let destination = PaneLocation.archive(archiveURL: archive, innerPath: "")
                    let operation = move ? PaneOperation.move([.local(folder)], to: destination)
                                         : PaneOperation.copy([.local(folder)], to: destination)
                    let store = AnalyticsStore(url: fixture.root.appendingPathComponent("analytics.json"))
                    let queue = PaneOperationQueue(executor: .init(remote: .init(profiles: [])), analytics: store)
                    let id = await queue.enqueue(operation, id: UUID(), mayStart: { true })
                    await queue.waitUntilFinished(id)
                    let snapshot = await queue.snapshot()
                    let job = try XCTUnwrap(snapshot.operations.first)
                    let report = store.report(.all)
                    let expected = withPayload ? 6 : 0
                    let paths = try tar ? TarArchive(url: archive).entries.map(\.path) : ZipArchive(url: archive).entries.map(\.path)
                    XCTAssertEqual(paths.contains("folder/regular"), withPayload)
                    XCTAssertFalse(paths.contains("folder/alias"))
                    XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link.path), "../a.txt")
                    if withPayload { XCTAssertEqual(try Data(contentsOf: file), Data("six123".utf8)) }
                    XCTAssertEqual(job.report?.items.first?.outcome, .skipped)
                    XCTAssertEqual(job.progress.completedBytes, Int64(expected))
                    XCTAssertEqual(report.operations["copy"]?.bytes ?? 0, Int64(expected))
                    XCTAssertEqual(report.operations["copy"]?.items ?? 0, withPayload ? 1 : 0)
                    XCTAssertNil(report.operations["move"])
                    XCTAssertEqual(report[.agentCopyBytes], expected)
                    XCTAssertEqual(report[.agentMoveBytes], 0)
                }
            }
        }
    }

    func testWholeZIPDeliveryCountsEachRootOnceWithAndWithoutClones() async throws {
        for clone in [false, true] {
            let fixture = try AutomationFixture(self)
            let nested = fixture.left.appendingPathComponent("nested/child")
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
            try Data("abcdef".utf8).write(to: nested.appendingPathComponent("payload"))
            let archive = fixture.root.appendingPathComponent("case.zip")
            _ = try ZipArchiveWriter.create(from: [fixture.file, nested.deletingLastPathComponent()], at: archive)
            let store = AnalyticsStore(url: fixture.root.appendingPathComponent("analytics.json"))
            let queue = PaneOperationQueue(executor: .init(remote: .init(profiles: [])), analytics: store)
            let extract = PaneOperation.extract([.archive(archiveURL: archive, path: "")], to: .local(fixture.right))
                .withSettings(.init(cloneEnabled: clone))
            let id = await queue.enqueue(extract, id: UUID(), mayStart: { true })
            await queue.waitUntilFinished(id)
            let report = store.report(.all)
            XCTAssertEqual(report.operations["extract"]?.bytes, 17)
            XCTAssertEqual(report[.agentArchiveBytes], 17)
            XCTAssertEqual(report[.errors], 0)
        }
    }
}
