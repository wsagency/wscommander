import Darwin
import Foundation
import XCTest
import WscommanderCore

final class PagedFileReaderTests: XCTestCase {
    func testReadsOnlyRequestedPageAndSearchesAcrossChunkBoundary() throws {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let fd = open(url.path, O_CREAT | O_WRONLY, mode_t(0o600))
        XCTAssertGreaterThanOrEqual(fd, 0)
        XCTAssertEqual(ftruncate(fd, 3_000_000_000), 0)
        let marker = Data("cross-page-marker".utf8)
        let writeCount = marker.withUnsafeBytes { Darwin.pwrite(fd, $0.baseAddress!, marker.count, 1024 * 1024 - 8) }
        XCTAssertEqual(writeCount, marker.count)
        _ = close(fd)
        let reader = try PagedFileReader(url: url)

        XCTAssertEqual(reader.fileSize, 3_000_000_000)
        XCTAssertEqual(try reader.readPage(at: 1024 * 1024 - 8, pageSize: marker.count), marker)
        XCTAssertEqual(try reader.find("cross-page-marker", from: 1024 * 1024 - 16, encoding: .utf8, chunkSize: 16), 1024 * 1024 - 8)
        XCTAssertEqual(try reader.find("cross-page-marker", from: 1024 * 1024 + 100, backwards: true, encoding: .utf8, chunkSize: 16), 1024 * 1024 - 8)
    }

    func testDecodesAutomaticAndSelectedEncodings() {
        let utf16 = Data([0xff, 0xfe, 0x48, 0x00, 0x69, 0x00])
        XCTAssertEqual(PagedFileReader.decode(utf16).text, "Hi")
        XCTAssertEqual(PagedFileReader.decode(Data([0x48, 0x69])).encoding, .utf8)
        XCTAssertEqual(PagedFileReader.decode(Data([0x8a]), encoding: .windowsCP1250).encoding, .windowsCP1250)
    }

    func testHexFormattingAndGoToLineAcrossReadPages() throws {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let fd = open(url.path, O_CREAT | O_WRONLY, mode_t(0o600))
        XCTAssertGreaterThanOrEqual(fd, 0)
        XCTAssertEqual(ftruncate(fd, 3_000_000_000), 0)
        let prefix = Data("first\nsecond\n".utf8)
        let writeCount = prefix.withUnsafeBytes { Darwin.pwrite(fd, $0.baseAddress!, prefix.count, 0) }
        XCTAssertEqual(writeCount, prefix.count)
        _ = close(fd)
        let reader = try PagedFileReader(url: url)

        XCTAssertEqual(try reader.offset(forLine: 3, chunkSize: 4), 13)
        XCTAssertEqual(PagedFileReader.formatHexRow(Data([0x41, 0x20, 0xff]), offset: 16), "00000010  41 20 FF" + String(repeating: " ", count: 41) + "|A .|")
    }

    private func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("lister-\(UUID().uuidString).bin")
    }
}
