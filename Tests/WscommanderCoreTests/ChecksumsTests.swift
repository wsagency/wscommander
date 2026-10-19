import Foundation
import XCTest
@testable import WscommanderCore

final class ChecksumsTests: XCTestCase {
    func testKnownSHA256Vectors() throws {
        let empty = try temporaryFile(Data())
        defer { try? FileManager.default.removeItem(at: empty) }
        XCTAssertEqual(try Checksums.sha256(of: empty).sha256, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        let abc = try temporaryFile(Data("abc".utf8))
        defer { try? FileManager.default.removeItem(at: abc) }
        XCTAssertEqual(try Checksums.sha256(of: abc).sha256, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testMultiChunkDigestAndByteCount() throws {
        let bytes = Data((0..<100_003).map { UInt8($0 % 251) })
        let url = try temporaryFile(bytes)
        defer { try? FileManager.default.removeItem(at: url) }
        let result = try Checksums.sha256(of: url, bufferSize: 997)
        XCTAssertEqual(result.sha256, "635e9a7d2f64ce04a46b1503cbe287b8721795f215f4b8cf24b256908acaab1a")
        XCTAssertEqual(result.bytesRead, UInt64(bytes.count))
    }

    func testMalformedExpectedHexThrows() throws {
        let url = try temporaryFile(Data("abc".utf8))
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertThrowsError(try Checksums.verify(url, expectedSHA256: "xyz")) { error in
            XCTAssertEqual(error as? ChecksumError, .invalidExpectedHex)
        }
    }

    func testDirectoryRejected() throws {
        XCTAssertThrowsError(try Checksums.sha256(of: FileManager.default.temporaryDirectory)) { error in
            XCTAssertEqual(error as? ChecksumError, .notRegularFile)
        }
    }

    func testCancellation() async throws {
        let url = try temporaryFile(Data(repeating: 0, count: 16_000_000))
        defer { try? FileManager.default.removeItem(at: url) }
        let task = Task.detached { try Checksums.sha256(of: url, bufferSize: 1) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError { }
    }

    private func temporaryFile(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: url)
        return url
    }
}
