import Foundation
import XCTest
@testable import WscommanderCore

final class BranchListingTests: XCTestCase {
    func testRecursiveListingReturnsFlatRelativeFilePaths() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let nested = root.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("root file".utf8).write(to: root.appendingPathComponent("root.txt"))
        try Data("nested file".utf8).write(to: nested.appendingPathComponent("child.txt"))

        let result = try BranchListing.list(root: root)

        XCTAssertFalse(result.truncated)
        XCTAssertTrue(result.inaccessibleDirectories.isEmpty)
        XCTAssertEqual(Set(result.entries.map(\.relativePath)), ["root.txt", "nested/child.txt"])
        XCTAssertTrue(result.entries.allSatisfy { !$0.isDirectory })
    }

    func testListingCanIncludeDirectoriesAndSkipsSymlinks() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let nested = root.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("content".utf8).write(to: nested.appendingPathComponent("file.txt"))
        let link = root.appendingPathComponent("linked-directory")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: nested)

        let result = try BranchListing.list(root: root, includeDirectories: true)

        XCTAssertTrue(result.entries.contains { $0.relativePath == "nested" && $0.isDirectory })
        XCTAssertTrue(result.entries.contains { $0.relativePath == "nested/file.txt" && !$0.isDirectory })
        XCTAssertFalse(result.entries.contains { $0.relativePath.hasPrefix("linked-directory") })
    }

    func testListingHonorsMaximumEntryCountAndReportsTruncation() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["one.txt", "two.txt", "three.txt"] {
            try Data(name.utf8).write(to: root.appendingPathComponent(name))
        }

        let result = try BranchListing.list(root: root, maxEntries: 2)

        XCTAssertEqual(result.entries.count, 2)
        XCTAssertTrue(result.truncated)
    }

    func testListingStreamsPartialResultsInBatches() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["one.txt", "two.txt", "three.txt"] {
            try Data(name.utf8).write(to: root.appendingPathComponent(name))
        }
        var batches: [[BranchFileEntry]] = []

        let result = try BranchListing.list(root: root, batchSize: 2) { batch in
            batches.append(batch)
        }

        XCTAssertEqual(batches.map(\.count), [2, 1])
        XCTAssertEqual(batches.flatMap { $0 }.map(\.relativePath), result.entries.map(\.relativePath))
    }

    func testListingRejectsDirectoryAsFileAndHonorsCancellation() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("file.txt")
        try Data("file".utf8).write(to: file)
        XCTAssertThrowsError(try BranchListing.list(root: file)) { error in
            XCTAssertTrue(error is BranchListingError)
        }

        let task = Task { try BranchListing.list(root: root) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Branch listing should observe cancellation.")
        } catch is CancellationError {}
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
