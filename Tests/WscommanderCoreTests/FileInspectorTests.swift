import Foundation
import XCTest
import WscommanderCore

final class FileInspectorTests: XCTestCase {
    func testHexDumpShowsOffsetsHexBytesAndAscii() async throws {
        let fixture = try InspectorFixture()
        defer { try? fixture.remove() }
        let bytes = Data([0x41, 0x20, 0x7e, 0x00] + (0..<14).map(UInt8.init))
        let url = try fixture.write(bytes, name: "hex.bin")

        let inspection = try await LocalFileInspector().inspect(FileInspectionRequest(url: url, prefixLimit: bytes.count))

        XCTAssertEqual(inspection.fileSize, UInt64(bytes.count))
        XCTAssertEqual(inspection.bytesRead, UInt64(bytes.count))
        XCTAssertTrue(inspection.hexDump.contains("00000000"))
        XCTAssertTrue(inspection.hexDump.contains("41 20 7E 00"))
        XCTAssertTrue(inspection.hexDump.contains("|A ~."))
        XCTAssertTrue(inspection.hexDump.contains("00000010"))
    }

    func testTextPreviewDecodesUTF8Explicitly() async throws {
        let fixture = try InspectorFixture()
        defer { try? fixture.remove() }
        let url = try fixture.write(Data("Grüße aus Montréal".utf8), name: "utf8.txt")

        let inspection = try await LocalFileInspector().inspect(FileInspectionRequest(url: url, prefixLimit: 128))

        XCTAssertEqual(inspection.text, "Grüße aus Montréal")
        XCTAssertEqual(inspection.textEncodingUsed, .utf8)
    }

    func testSelectedWindowsEncodingIsUsedOnlyAfterUTF8Fails() async throws {
        let fixture = try InspectorFixture()
        defer { try? fixture.remove() }
        let url = try fixture.write(Data([0x63, 0x61, 0x66, 0xe9]), name: "legacy.txt")

        let inspection = try await LocalFileInspector().inspect(
            FileInspectionRequest(url: url, prefixLimit: 16, fallbackEncoding: .windowsCP1252)
        )

        XCTAssertEqual(inspection.text, "café")
        XCTAssertEqual(inspection.textEncodingUsed, .windowsCP1252)
    }

    func testPrefixBoundaryAndTruncationAreReportedExactly() async throws {
        let fixture = try InspectorFixture()
        defer { try? fixture.remove() }
        let url = try fixture.write(Data("abcdef".utf8), name: "boundary.txt")
        let inspector = LocalFileInspector()

        let exact = try await inspector.inspect(FileInspectionRequest(url: url, prefixLimit: 6))
        let truncated = try await inspector.inspect(FileInspectionRequest(url: url, prefixLimit: 3))
        let emptyPrefix = try await inspector.inspect(FileInspectionRequest(url: url, prefixLimit: 0))

        XCTAssertEqual(exact.text, "abcdef")
        XCTAssertFalse(exact.isTruncated)
        XCTAssertEqual(truncated.text, "abc")
        XCTAssertEqual(truncated.bytesRead, 3)
        XCTAssertTrue(truncated.isTruncated)
        XCTAssertEqual(emptyPrefix.bytesRead, 0)
        XCTAssertTrue(emptyPrefix.isTruncated)
    }

    func testInspectorRejectsDirectoriesSymlinksAndInvalidLimits() async throws {
        let fixture = try InspectorFixture()
        defer { try? fixture.remove() }
        let regular = try fixture.write(Data("file".utf8), name: "file.txt")
        let link = fixture.root.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: regular)
        let inspector = LocalFileInspector()

        do {
            _ = try await inspector.inspect(FileInspectionRequest(url: fixture.root, prefixLimit: 16))
            XCTFail("Expected a directory to be rejected")
        } catch { XCTAssertEqual(error as? FileInspectionError, .notRegularFile) }
        do {
            _ = try await inspector.inspect(FileInspectionRequest(url: link, prefixLimit: 16))
            XCTFail("Expected a symbolic link to be rejected")
        } catch { XCTAssertEqual(error as? FileInspectionError, .notRegularFile) }
        do {
            _ = try await inspector.inspect(FileInspectionRequest(url: regular, prefixLimit: LocalFileInspector.maximumPrefixLimit + 1))
            XCTFail("Expected an oversized prefix limit to be rejected")
        } catch { XCTAssertEqual(error as? FileInspectionError, .invalidPrefixLimit) }
    }
}

private struct InspectorFixture {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("WscommanderInspector-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func write(_ data: Data, name: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    func remove() throws { try FileManager.default.removeItem(at: root) }
}
