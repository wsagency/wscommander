import Foundation
import XCTest
@testable import WscommanderCore

final class FileComparisonTests: XCTestCase {
    func testBinaryComparisonOfIdenticalFiles() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let contents = Data((0..<90_000).map { UInt8($0 % 239) })
        let left = directory.appendingPathComponent("left.bin")
        let right = directory.appendingPathComponent("right.bin")
        try contents.write(to: left)
        try contents.write(to: right)

        let result = try FileComparison.binary(left, right)

        XCTAssertTrue(result.identical)
        XCTAssertNil(result.firstDifference)
        XCTAssertEqual(result.leftSize, UInt64(contents.count))
        XCTAssertEqual(result.rightSize, UInt64(contents.count))
    }

    func testBinaryComparisonReportsFirstDifferingOffset() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let left = directory.appendingPathComponent("left.bin")
        let right = directory.appendingPathComponent("right.bin")
        try Data([1, 2, 3, 4]).write(to: left)
        try Data([1, 2, 9, 4]).write(to: right)

        let result = try FileComparison.binary(left, right)

        XCTAssertFalse(result.identical)
        XCTAssertEqual(result.firstDifference, 2)
        XCTAssertEqual(result.leftSize, 4)
        XCTAssertEqual(result.rightSize, 4)
    }

    func testBinaryComparisonReportsEndOfShorterPrefix() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let left = directory.appendingPathComponent("short.bin")
        let right = directory.appendingPathComponent("long.bin")
        try Data([1, 2, 3]).write(to: left)
        try Data([1, 2, 3, 4, 5]).write(to: right)

        let result = try FileComparison.binary(left, right)

        XCTAssertFalse(result.identical)
        XCTAssertEqual(result.firstDifference, 3)
        XCTAssertEqual(result.leftSize, 3)
        XCTAssertEqual(result.rightSize, 5)
    }

    func testBinaryComparisonRejectsDirectories() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("file.bin")
        try Data([1, 2, 3]).write(to: file)

        XCTAssertThrowsError(try FileComparison.binary(directory, file)) { error in
            XCTAssertTrue(error is FileComparisonError)
        }
    }

    func testTextComparisonReportsInsertionsDeletionsAndChanges() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let left = directory.appendingPathComponent("left.txt")
        let right = directory.appendingPathComponent("right.txt")
        try "Alpha\nremove\nold\nstay\ngone\nend\n".write(to: left, atomically: true, encoding: .utf8)
        try "alpha\nnew\nextra\nextra2\nstay\nend\n".write(to: right, atomically: true, encoding: .utf8)

        let result = try FileComparison.text(left, right)

        XCTAssertTrue(result.contains { $0.kind == .changed })
        XCTAssertTrue(result.contains { $0.kind == .inserted })
        XCTAssertTrue(result.contains { $0.kind == .deleted })
        XCTAssertEqual(
            try FileComparison.text(left, right, options: TextComparisonOptions(ignoreCase: true)).first?.kind,
            .equal
        )
    }

    func testTextComparisonSupportsWhitespaceCaseAndLatin1Options() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let left = directory.appendingPathComponent("left.txt")
        let right = directory.appendingPathComponent("right.txt")
        try Data([0xe9, 0x20, 0x0a]).write(to: left)
        try "É\n".write(to: right, atomically: true, encoding: .utf8)

        let result = try FileComparison.text(
            left,
            right,
            options: TextComparisonOptions(ignoreWhitespace: true, ignoreCase: true)
        )

        XCTAssertEqual(result.first?.kind, .equal)
        XCTAssertEqual(result.first?.left, "é ")
    }

    func testTextComparisonEnforcesByteLimit() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let left = directory.appendingPathComponent("left.txt")
        let right = directory.appendingPathComponent("right.txt")
        try "longer text".write(to: left, atomically: true, encoding: .utf8)
        try "longer text".write(to: right, atomically: true, encoding: .utf8)

        XCTAssertThrowsError(
            try FileComparison.text(left, right, options: TextComparisonOptions(maxBytes: 2))
        ) { error in
            guard case FileComparisonError.textTooLarge = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
