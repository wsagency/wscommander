import Foundation
import XCTest
@testable import WscommanderCore

final class DirectCopyTests: XCTestCase {
    func testMountPathsSelectRouteWithoutMountedVolumesAndExcludeSiblingPaths() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let paths = [fixture.routeFile.path]
        XCTAssertNotNil(try DirectCopyRoute.resolve(paths: paths, source: fixture.sourceFolder,
            destination: .intoDirectory(fixture.destination.appendingPathComponent("missing-subfolder"))))
        XCTAssertNil(try DirectCopyRoute.resolve(paths: paths, source: fixture.sourceFolder,
            destination: .intoDirectory(fixture.root.appendingPathComponent("destination-1"))))
        let alias = fixture.root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: fixture.destination)
        XCTAssertNotNil(try DirectCopyRoute.resolve(paths: paths, source: fixture.sourceFolder, destination: .intoDirectory(alias)))
    }

    func testNamedTargetUsesItsParentEvenWhenFinalSymlinkPointsIntoRoute() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try Data("occupant".utf8).write(to: fixture.output)
        let link = fixture.root.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fixture.output)
        let resolved = try TransferDestinationResolver.resolve(link.path, sources: [fixture.source],
            relativeTo: fixture.sourceFolder, homeDirectory: fixture.root)
        XCTAssertEqual(resolved, .item(link))
        XCTAssertNil(try DirectCopyRoute.resolve(paths: [fixture.routeFile.path], source: fixture.sourceFolder, destination: resolved))
    }

    func testUnknownRouteDoesNotRelaySMBPairAndPreservesClearlyUnmatchedCopies() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let missing = fixture.root.appendingPathComponent("missing.json").path
        let invalid = fixture.root.appendingPathComponent("invalid.json")
        try Data("not JSON".utf8).write(to: invalid)
        let invalidWithMounts = fixture.root.appendingPathComponent("invalid-schema.json")
        try JSONEncoder().encode(["sourceMount": fixture.sourceFolder.path, "destinationMount": fixture.destination.path])
            .write(to: invalidWithMounts)
        let named = TransferDestination.item(fixture.destination.appendingPathComponent("new.txt"))
        func resolve(_ paths: [String], to destination: TransferDestination, isSMB: (URL) -> Bool?) throws -> DirectCopyRoute? {
            try DirectCopyRoute.resolve(paths: paths, source: fixture.sourceFolder, destination: destination, isSMB: isSMB)
        }
        for path in [missing, invalid.path, invalidWithMounts.path, fixture.root.path] {
            XCTAssertThrowsError(try resolve([path], to: named, isSMB: { _ in true }))
        }
        XCTAssertThrowsError(try resolve([missing], to: named, isSMB: { $0 == fixture.sourceFolder ? true : nil }))
        XCTAssertThrowsError(try resolve([invalidWithMounts.path], to: named, isSMB: { _ in false }))
        XCTAssertNil(try resolve([missing], to: named, isSMB: { $0 == fixture.sourceFolder }))
        XCTAssertNil(try DirectCopyRoute.resolve(paths: [missing], source: fixture.sourceFolder, destination: named))
        XCTAssertNil(try resolve([fixture.routeFile.path], to: .intoDirectory(fixture.root), isSMB: { _ in true }))
        XCTAssertNil(try resolve([], to: named, isSMB: { _ in true }))
        XCTAssertNotNil(try resolve([missing, invalid.path, fixture.routeFile.path], to: named, isSMB: { _ in true }))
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
        let otherSource = fixture.sourceFolder.appendingPathComponent("unattempted.txt")
        try Data("later".utf8).write(to: otherSource)
        let copy = try fixture.copy(extraSources: [otherSource], helperScript: #"""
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
        let unattempted = row?.report?.items.last
        XCTAssertEqual(unattempted?.source, .local(otherSource))
        XCTAssertNil(unattempted?.destination)
        guard case .failed(let unattemptedReason) = unattempted?.outcome else { return XCTFail("Expected a reason for the unattempted item") }
        XCTAssertTrue(unattemptedReason.contains("before this item was attempted"))
    }

    func testPreflightFailureReportsTheMissingSourceWithoutStartingOtherItems() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let missing = fixture.sourceFolder.appendingPathComponent("missing.txt")
        let copy = try fixture.copy(extraSources: [missing], helperScript: "die 'Unexpected helper launch';")
        let report = await fixture.executor.perform(copy)
        XCTAssertEqual(report.items.map(\.source), [.local(fixture.source), .local(missing)])
        guard case .failed(let first)? = report.items.first?.outcome,
              case .failed(let last)? = report.items.last?.outcome else { return XCTFail("Expected both result rows") }
        XCTAssertTrue(first.contains("before this item was attempted"))
        XCTAssertTrue(last.contains(missing.lastPathComponent))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.output.path))
    }

    func testVerificationArgumentUsesCapturedSettingAndPlainABIStaysCompatible() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let script = #"""
            my $verified = $ARGV[0] eq '--verify-sha256';
            shift @ARGV if $verified;
            die "unexpected argv" unless @ARGV == 4 && -f $ARGV[0] && -d $ARGV[1] && -d $ARGV[2] && -f $ARGV[3];
            open(my $output, '>', "$ARGV[2]/payload.txt") or die $!;
            print $output $verified ? 'verified' : 'plain';
            close($output) or die $!;
            """#
        let plainCopy = try fixture.copy(helperScript: script)
        let verificationCopy = plainCopy.withSettings(.init(verifyCopiesWithChecksum: true))
        for (copy, output) in [(plainCopy, "plain"), (verificationCopy, "verified")] {
            let report = await fixture.executor.perform(copy) { _ in }
            XCTAssertTrue(report.succeeded)
            XCTAssertEqual(try String(contentsOf: fixture.output, encoding: .utf8), output)
        }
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
            try JSONSerialization.data(withJSONObject: [
                "schemaVersion": 1, "sshAlias": "source-mac", "sourceMount": sourceFolder.path,
                "destinationMount": destination.path, "sourceShare": "//source.local/Source",
                "destinationShare": "//nas.local/Destination", "sourceMacDestinationShare": "//nas.test/Destination",
                "sourceMacFolder": "/Users/test/Source", "sourceMacDestinationMount": "/Volumes/Destination"
            ]).write(to: routeFile)
        }

        func copy(extraSources: [URL] = [], helperScript: String) throws -> PaneOperation {
            let helper = root.appendingPathComponent("fixture.pl")
            try Data(helperScript.utf8).write(to: helper)
            let plan = DirectCopyPlan(route: try DirectCopyRoute(path: routeFile.path), sourceFolder: sourceFolder, helper: helper)
            return PaneOperation(kind: .copy, sources: ([source] + extraSources).map(PaneEntryReference.local),
                                 destination: .local(destination), directCopy: plan)
        }

        func cleanUp() { try? FileManager.default.removeItem(at: root) }
    }
}
