import Foundation
import XCTest
import WscommanderCore

final class DirectorySearchingTests: XCTestCase {
    func testNameSearchReturnsMatchingFileURLsOnlyInsideRoot() async throws {
        let fixture = try SearchFixture()
        defer { try? fixture.tearDown() }
        let match = fixture.root.appendingPathComponent("nested/Report-Delta.txt")
        try fixture.write("ordinary", to: match)
        try fixture.write("outside", to: fixture.parent.appendingPathComponent("Report-Delta.txt"))

        let report = try await LocalDirectorySearcher().search(
            DirectorySearchRequest(root: fixture.root, query: "delta", includeContents: false)
        )

        XCTAssertEqual(report.results.map(\.url), [match])
        XCTAssertTrue(report.issues.isEmpty)
    }

    func testContentSearchMatchesUTF8Text() async throws {
        let fixture = try SearchFixture()
        defer { try? fixture.tearDown() }
        let match = fixture.root.appendingPathComponent("notes.txt")
        try fixture.write("Résumé: Grüße aus Montréal", to: match)

        let report = try await LocalDirectorySearcher().search(
            DirectorySearchRequest(root: fixture.root, query: "GRÜßE", includeContents: true)
        )

        XCTAssertEqual(report.results.map(\.url), [match])
    }

    func testContentSearchSkipsBinaryAndOversizedFiles() async throws {
        let fixture = try SearchFixture()
        defer { try? fixture.tearDown() }
        let binary = fixture.root.appendingPathComponent("binary.dat")
        try Data([0x66, 0x69, 0x6e, 0x64, 0x2d, 0x6d, 0x65, 0x00]).write(to: binary)
        let oversized = fixture.root.appendingPathComponent("large.txt")
        try Data(("find-me " + String(repeating: "x", count: 128)).utf8).write(to: oversized)

        let report = try await LocalDirectorySearcher(maximumTextFileSize: 64).search(
            DirectorySearchRequest(root: fixture.root, query: "find-me", includeContents: true)
        )

        XCTAssertTrue(report.results.isEmpty)
        XCTAssertEqual(report.skippedBinaryFiles, 1)
        XCTAssertEqual(report.skippedLargeFiles, 1)
    }

    func testSearchSkipsSymlinkTraversalAndReportsUnavailableRoot() async throws {
        let fixture = try SearchFixture()
        defer { try? fixture.tearDown() }
        let outside = fixture.parent.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try fixture.write("secret", to: outside.appendingPathComponent("needle.txt"))
        try FileManager.default.createSymbolicLink(at: fixture.root.appendingPathComponent("linked-outside"), withDestinationURL: outside)

        let report = try await LocalDirectorySearcher().search(
            DirectorySearchRequest(root: fixture.root, query: "needle", includeContents: true)
        )
        let unavailable = try await LocalDirectorySearcher().search(
            DirectorySearchRequest(root: fixture.root.appendingPathComponent("missing", isDirectory: true), query: "needle", includeContents: false)
        )

        XCTAssertTrue(report.results.isEmpty)
        XCTAssertTrue(unavailable.results.isEmpty)
        XCTAssertEqual(unavailable.issues.map(\.url), [fixture.root.appendingPathComponent("missing", isDirectory: true)])
    }

    func testSearchRespondsToCancellationDuringTraversal() async throws {
        let fixture = try SearchFixture()
        defer { try? fixture.tearDown() }
        for index in 0..<500 {
            try fixture.write("payload", to: fixture.root.appendingPathComponent("file-\(index).txt"))
        }
        let taskHolder = SearchTaskHolder()
        let task = Task {
            try await LocalDirectorySearcher().search(
                DirectorySearchRequest(root: fixture.root, query: "absent", includeContents: false),
                progress: { progress in
                    if progress.visitedEntries > 0 { taskHolder.cancel() }
                }
            )
        }
        taskHolder.set(task)

        do {
            _ = try await task.value
            XCTFail("Expected traversal cancellation")
        } catch is CancellationError {
            // Expected: cancellation is observed between filesystem entries.
        }
    }
}

private final class SearchTaskHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<DirectorySearchReport, Error>?
    private var cancellationRequested = false

    func set(_ task: Task<DirectorySearchReport, Error>) {
        lock.lock()
        self.task = task
        let cancelImmediately = cancellationRequested
        lock.unlock()
        if cancelImmediately { task.cancel() }
    }

    func cancel() {
        lock.lock()
        cancellationRequested = true
        let task = self.task
        lock.unlock()
        task?.cancel()
    }
}

private struct SearchFixture {
    let parent: URL
    let root: URL

    init() throws {
        parent = FileManager.default.temporaryDirectory.appendingPathComponent("WscommanderSearch-\(UUID().uuidString)", isDirectory: true)
        root = parent.appendingPathComponent("root", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("nested", isDirectory: true), withIntermediateDirectories: true)
    }

    func write(_ contents: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
    }

    func tearDown() throws { try FileManager.default.removeItem(at: parent) }
}
