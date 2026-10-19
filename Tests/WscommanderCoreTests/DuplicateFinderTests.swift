import Darwin
import Foundation
import XCTest
@testable import WscommanderCore

final class DuplicateFinderTests: XCTestCase {
    func testGroupsIdenticalFilesAfterSizeAndPrefixChecks() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data((0..<12_000).map { UInt8($0 % 251) })
        let first = root.appendingPathComponent("first.bin")
        let second = root.appendingPathComponent("second.bin")
        let different = root.appendingPathComponent("different.bin")
        try bytes.write(to: first)
        try bytes.write(to: second)
        try Data("different contents".utf8).write(to: different)

        let result = try DuplicateFinder.find(in: [root])

        XCTAssertEqual(result.groups.count, 1)
        XCTAssertEqual(Set(result.groups[0].files.map(\.url)), Set([first, second]))
        XCTAssertEqual(result.groups[0].wastedBytes, UInt64(bytes.count))
        XCTAssertEqual(result.scannedFiles, 3)
    }

    func testOptionRequiresMatchingNames() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data("identical".utf8)
        let firstDirectory = root.appendingPathComponent("one", isDirectory: true)
        let secondDirectory = root.appendingPathComponent("two", isDirectory: true)
        try FileManager.default.createDirectory(at: firstDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondDirectory, withIntermediateDirectories: true)
        let first = firstDirectory.appendingPathComponent("same.dat")
        let second = secondDirectory.appendingPathComponent("same.dat")
        try bytes.write(to: first)
        try bytes.write(to: second)
        try bytes.write(to: root.appendingPathComponent("other-name.dat"))

        let result = try DuplicateFinder.find(in: [root], options: DuplicateFinderOptions(requireSameName: true))

        XCTAssertEqual(result.groups.count, 1)
        XCTAssertEqual(Set(result.groups[0].files.map(\.url)), Set([first, second]))
    }

    func testZeroByteFilesAreSkippedByDefaultAndCanBeIncluded() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appendingPathComponent("empty-one"))
        try Data().write(to: root.appendingPathComponent("empty-two"))

        XCTAssertTrue(try DuplicateFinder.find(in: [root]).groups.isEmpty)
        let result = try DuplicateFinder.find(in: [root], options: DuplicateFinderOptions(includeEmptyFiles: true))
        XCTAssertEqual(result.groups.count, 1)
        XCTAssertEqual(result.groups[0].wastedBytes, 0)
    }

    func testRootsAreScannedRecursivelyAndSymlinksAreNotFollowed() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let outside = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: outside) }
        let content = Data("duplicate".utf8)
        let nested = root.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try content.write(to: nested.appendingPathComponent("nested.txt"))
        try content.write(to: outside.appendingPathComponent("outside.txt"))
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("outside-link"),
            withDestinationURL: outside
        )

        let result = try DuplicateFinder.find(in: [root, outside])

        XCTAssertEqual(result.groups.count, 1)
        XCTAssertFalse(result.groups[0].files.contains { $0.url.path.contains("outside-link") })
        XCTAssertEqual(result.scannedFiles, 2)
    }

    func testProgressReportsDiscoveredFilesAndCancellationIsHonored() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0..<4 {
            try Data("file-\(index)".utf8).write(to: root.appendingPathComponent("\(index).txt"))
        }
        let progress = ProgressRecorder()

        let result = try DuplicateFinder.find(in: [root]) { progress.record($0) }

        XCTAssertEqual(result.scannedFiles, 4)
        XCTAssertEqual(progress.values.count, 4)
        XCTAssertEqual(progress.values.map(\.scannedFiles), [1, 2, 3, 4])

        let largeContents = Data(repeating: 0x41, count: 16_000_000)
        try largeContents.write(to: root.appendingPathComponent("large.bin"))
        try largeContents.write(to: root.appendingPathComponent("large-copy.bin"))
        let task = Task { try DuplicateFinder.find(in: [root]) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Duplicate scan should observe cancellation.")
        } catch is CancellationError {}
    }

    func testInaccessibleSubdirectoryIsReportedAndSearchContinues() throws {
        guard geteuid() != 0 else { throw XCTSkip("Root can traverse directories regardless of mode bits.") }
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let inaccessible = root.appendingPathComponent("blocked", isDirectory: true)
        try FileManager.default.createDirectory(at: inaccessible, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: inaccessible.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: inaccessible.path) }
        try Data("visible".utf8).write(to: root.appendingPathComponent("visible.txt"))

        let result = try DuplicateFinder.find(in: [root])

        XCTAssertTrue(result.inaccessibleDirectories.contains(inaccessible))
        XCTAssertEqual(result.scannedFiles, 1)
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [DuplicateFinderProgress] = []

    var values: [DuplicateFinderProgress] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func record(_ value: DuplicateFinderProgress) {
        lock.lock()
        defer { lock.unlock() }
        stored.append(value)
    }
}
