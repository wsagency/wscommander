import Foundation
import XCTest
@testable import WscommanderCore

final class DirectCopyTests: XCTestCase {
    func testMountPathsSelectRouteWithoutMountedVolumesAndExcludeSiblingPaths() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let paths = [fixture.routeFile.path]
        XCTAssertNotNil(DirectCopyRoute.matching(paths: paths, source: fixture.sourceFolder,
            destination: fixture.destination.appendingPathComponent("missing-subfolder")))
        XCTAssertNil(DirectCopyRoute.matching(paths: paths, source: fixture.sourceFolder,
            destination: fixture.root.appendingPathComponent("destination-1")))
        let alias = fixture.root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: fixture.destination)
        XCTAssertNotNil(DirectCopyRoute.matching(paths: paths, source: fixture.sourceFolder, destination: alias))
    }

    func testProgressAcceptsOnlyCompleteConsistentRecords() {
        let counters = DirectCopyCounters { _, _ in }
        func receive(_ text: String) { counters.receive(Data(text.utf8)) }
        receive("copying a name with WSC-DIRECT-PROGRESS 1 4\nWSC-DIRECT-PRO")
        XCTAssertNil(counters.latest.total)
        receive("GRESS 1 4\nWSC-DIRECT-PROGRESS 2 5\nWSC-DIRECT-PROGRESS 0 4\n")
        receive("WSC-DIRECT-PROGRESS +2 4\nWSC-DIRECT-PROGRESS 5 4\nWSC-DIRECT-PROGRESS 2 4")
        XCTAssertEqual(counters.latest.written, 1)
        receive("\n")
        XCTAssertEqual(counters.latest.written, 2)
        XCTAssertEqual(counters.latest.total, 4)
        receive(String(repeating: "X", count: 1000))
        receive("WSC-DIRECT-PROGRESS 4 4\n")
        XCTAssertEqual(counters.latest.written, 2)
    }

    func testWorkerFailureAfterFinalBytesDoesNotCompleteOrRelay() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let copy = try fixture.copy(helperScript: #"""
            print 'x' x 17000, "\n";
            print "WSC-DIRECT-PROGRESS 4 4\n";
            print STDERR "Expected SMB share fixture\n";
            exit 7;
            """#)
        let queue = PaneOperationQueue(executor: fixture.executor)
        _ = await queue.enqueue(copy)
        await queue.waitUntilFinished(copy.id)
        let row = await queue.snapshot().operations.first
        XCTAssertEqual(row?.progress.bytesCopied, 4, "Streaming must continue past the bounded diagnostics buffer.")
        XCTAssertEqual(row?.progress.completedItems, 0)
        guard case .failed(let reason) = row?.report?.items.first?.outcome else { return XCTFail("Expected a worker failure") }
        XCTAssertTrue(reason.contains("Expected SMB share fixture"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.output.path))
    }

    func testForegroundHandoffRetainsAdmissionAndReportsStopWithAttemptedDestination() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let copy = try fixture.copy(helperScript: #"""
            $| = 1;
            print "WSC-DIRECT-PROGRESS 1 4\n";
            sleep(15);
            """#)
        let admission = OperationAdmissionOrder()
        let queue = PaneOperationQueue(executor: fixture.executor, admission: admission)
        let started = await queue.startForeground(copy)
        XCTAssertEqual(started, .started)
        let deadline = Date().addingTimeInterval(5)
        while await queue.snapshot().operations.first?.progress.bytesCopied != 1, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let progress = await queue.snapshot().operations.first?.progress
        XCTAssertEqual(progress?.bytesCopied, 1)
        XCTAssertThrowsError(try admission.beginInteractiveRename(UUID(), source: .local(fixture.source), name: "renamed"))
        let handoff = await queue.handoffForeground(copy.id)
        XCTAssertEqual(handoff, .backgroundRunning)
        let overlap = await queue.startForeground(.copy([.local(fixture.source)], to: .local(fixture.destination)))
        XCTAssertEqual(overlap, .overlap)
        let didCancel = await queue.cancel(copy.id)
        XCTAssertTrue(didCancel)
        await queue.waitUntilFinished(copy.id)
        let row = await queue.snapshot().operations.first
        XCTAssertEqual(row?.report?.items, [.init(source: .local(fixture.source), destination: .local(fixture.output), outcome: .cancelled)])
        XCTAssertEqual(row?.report?.wasCancelled, true)
        let rename = UUID()
        XCTAssertNoThrow(try admission.beginInteractiveRename(rename, source: .local(fixture.source), name: "renamed"))
        admission.release(rename)
    }

    private struct Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        var sourceFolder: URL { root.appendingPathComponent("source", isDirectory: true) }
        var destination: URL { root.appendingPathComponent("destination", isDirectory: true) }
        var routeFile: URL { root.appendingPathComponent("route.json") }
        var source: URL { sourceFolder.appendingPathComponent("payload.txt") }
        var output: URL { destination.appendingPathComponent(source.lastPathComponent) }
        var executor: PaneFileOperations { PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [])) }

        init() throws {
            for folder in [sourceFolder, destination] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            try Data("data".utf8).write(to: source)
            try JSONEncoder().encode(["sourceMount": sourceFolder.path, "destinationMount": destination.path]).write(to: routeFile)
        }

        func copy(helperScript: String) throws -> PaneOperation {
            let helper = root.appendingPathComponent("fixture.pl")
            try Data(helperScript.utf8).write(to: helper)
            let plan = DirectCopyPlan(route: try DirectCopyRoute(path: routeFile.path), sourceFolder: sourceFolder, helper: helper)
            return PaneOperation(kind: .copy, sources: [.local(source)], destination: .local(destination), directCopy: plan)
        }

        func cleanUp() { try? FileManager.default.removeItem(at: root) }
    }
}
