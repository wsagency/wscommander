import Foundation
import XCTest
@testable import WscommanderCore

final class PaneRestoreFallbackTests: XCTestCase {
    private let home = URL(fileURLWithPath: "/Users/tester", isDirectory: true)

    func testDeletedLocalFolderFallsBackToNearestExistingAncestor() {
        let existing: Set<String> = ["/Users/tester", "/Users/tester/Projects"]
        let next = PaneRestoreFallback.next(
            after: .local(URL(fileURLWithPath: "/Users/tester/Projects/gone/deeper", isDirectory: true)),
            home: home, directoryExists: { existing.contains($0.path) }, fileExists: { _ in false }
        )
        XCTAssertEqual(next, .local(URL(fileURLWithPath: "/Users/tester/Projects", isDirectory: true)))
    }

    func testUnmountedVolumeFallsBackToHomeInsteadOfVolumesOrRoot() {
        let next = PaneRestoreFallback.next(
            after: .local(URL(fileURLWithPath: "/Volumes/USB/Photos", isDirectory: true)),
            home: home, directoryExists: { ["/", "/Volumes", "/Users/tester"].contains($0.path) }, fileExists: { _ in false }
        )
        XCTAssertEqual(next, .local(home))
    }

    func testFailedHomeHasNoFurtherFallback() {
        XCTAssertNil(PaneRestoreFallback.next(after: .local(home), home: home,
                                              directoryExists: { _ in true }, fileExists: { _ in true }))
    }

    func testExistingArchiveStepsToInnerParent() {
        let archive = URL(fileURLWithPath: "/Users/tester/bundle.zip")
        let next = PaneRestoreFallback.next(
            after: .archive(archiveURL: archive, innerPath: "docs/old"), home: home,
            directoryExists: { _ in true }, fileExists: { $0 == archive }
        )
        XCTAssertEqual(next, .archive(archiveURL: archive, innerPath: "docs"))
    }

    func testMissingArchiveFallsBackToContainingFolder() {
        let archive = URL(fileURLWithPath: "/Users/tester/Downloads/bundle.zip")
        let next = PaneRestoreFallback.next(
            after: .archive(archiveURL: archive, innerPath: "docs"), home: home,
            directoryExists: { $0.path == "/Users/tester/Downloads" }, fileExists: { _ in false }
        )
        XCTAssertEqual(next, .local(URL(fileURLWithPath: "/Users/tester/Downloads", isDirectory: true)))
    }

    func testRemoteStepsToParentThenHomeAtRoot() {
        XCTAssertEqual(PaneRestoreFallback.next(after: .remote(profileID: "p", path: "/srv/www/gone"), home: home),
                       .remote(profileID: "p", path: "/srv/www"))
        XCTAssertEqual(PaneRestoreFallback.next(after: .remote(profileID: "p", path: "/srv"), home: home),
                       .remote(profileID: "p", path: "/"))
        XCTAssertEqual(PaneRestoreFallback.next(after: .remote(profileID: "p", path: "/"), home: home), .local(home))
    }

    func testRealFilesystemDeletedDirectoryResolvesToSurvivingParent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let kept = root.appendingPathComponent("kept", isDirectory: true)
        let removed = kept.appendingPathComponent("removed", isDirectory: true)
        try FileManager.default.createDirectory(at: removed, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.removeItem(at: removed)
        XCTAssertEqual(PaneRestoreFallback.next(after: .local(removed), home: home), .local(kept.standardizedFileURL))
    }
}
