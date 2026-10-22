import Foundation
import XCTest
@testable import WscommanderCore

final class FileEncodingTests: XCTestCase {
    func testBase64KnownVectorMIMEWrappingAndRoundTrip() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source.bin")
        let encoded = directory.appendingPathComponent("source.b64")
        let decoded = directory.appendingPathComponent("decoded.bin")
        try Data("Man".utf8).write(to: source)

        try FileEncoding.encodeBase64(from: source, to: encoded)
        XCTAssertEqual(try String(contentsOf: encoded, encoding: .utf8), "TWFu\n")
        try FileEncoding.decodeBase64(from: encoded, to: decoded)
        XCTAssertEqual(try Data(contentsOf: decoded), Data("Man".utf8))

        let large = directory.appendingPathComponent("large.bin")
        let largeEncoded = directory.appendingPathComponent("large.b64")
        let largeDecoded = directory.appendingPathComponent("large-decoded.bin")
        let bytes = Data((0..<200_000).map { UInt8($0 % 251) })
        try bytes.write(to: large)
        try FileEncoding.encodeBase64(from: large, to: largeEncoded)
        let lines = try String(contentsOf: largeEncoded, encoding: .utf8).components(separatedBy: "\n")
        XCTAssertTrue(lines.filter { !$0.isEmpty }.allSatisfy { $0.utf8.count <= 76 })
        try FileEncoding.decodeBase64(from: largeEncoded, to: largeDecoded)
        XCTAssertEqual(try Data(contentsOf: largeDecoded), bytes)
    }

    func testUuEncodeDecodeRoundTripAndPreservesMode() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source.bin")
        let encoded = directory.appendingPathComponent("source.uu")
        let decoded = directory.appendingPathComponent("decoded.bin")
        let bytes = Data((0..<5_123).map { UInt8($0 % 251) })
        try bytes.write(to: source)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: source.path)

        try FileEncoding.encodeUU(from: source, to: encoded, filename: "sample.bin")
        let header = try String(contentsOf: encoded, encoding: .ascii).components(separatedBy: "\n")[0]
        XCTAssertEqual(header, "begin 640 sample.bin")
        try FileEncoding.decodeUU(from: encoded, to: decoded)

        XCTAssertEqual(try Data(contentsOf: decoded), bytes)
        let attributes = try FileManager.default.attributesOfItem(atPath: decoded.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0, 0o640)
    }

    func testMalformedInputCleansPartialOutputAndNoOverwriteIsExplicit() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let malformed = directory.appendingPathComponent("malformed.b64")
        let output = directory.appendingPathComponent("output.bin")
        try "TWFu!".write(to: malformed, atomically: true, encoding: .utf8)

        XCTAssertThrowsError(try FileEncoding.decodeBase64(from: malformed, to: output))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))

        let source = directory.appendingPathComponent("source")
        try Data("existing".utf8).write(to: source)
        XCTAssertThrowsError(try FileEncoding.encodeBase64(from: source, to: source)) { error in
            XCTAssertTrue(error is FileEncodingError)
        }
        XCTAssertEqual(try Data(contentsOf: source), Data("existing".utf8))
    }

    func testCancellationRemovesPartialEncodedOutput() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("large.bin")
        let output = directory.appendingPathComponent("large.b64")
        try Data(repeating: 0x61, count: 16_000_000).write(to: source)

        let task = Task { try FileEncoding.encodeBase64(from: source, to: output) }
        task.cancel()
        do {
            try await task.value
            XCTFail("Encoding should observe cancellation.")
        } catch is CancellationError {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    func testXXEncodeLineFormatAndRoundTrip() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source.bin")
        let encoded = directory.appendingPathComponent("source.xxe")
        let decoded = directory.appendingPathComponent("decoded.bin")
        let bytes = Data((0..<5_123).map { UInt8($0 % 251) })
        try bytes.write(to: source)
        try FileEncoding.encodeXX(from: source, to: encoded, filename: "sample.bin")
        let text = try String(contentsOf: encoded, encoding: .ascii)
        XCTAssertTrue(text.hasPrefix("begin 644 sample.bin\n"))
        XCTAssertTrue(text.hasSuffix("+\nend\n"))
        try FileEncoding.decodeXX(from: encoded, to: decoded)
        XCTAssertEqual(try Data(contentsOf: decoded), bytes)
    }

    func testMalformedXXInputDoesNotLeaveOutput() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let malformed = directory.appendingPathComponent("bad.xxe")
        let output = directory.appendingPathComponent("output.bin")
        try "begin 644 bad\n?\nend\n".write(to: malformed, atomically: true, encoding: .ascii)
        XCTAssertThrowsError(try FileEncoding.decodeXX(from: malformed, to: output))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
