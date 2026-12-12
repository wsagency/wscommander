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

    func testTextPagesMeetAtScalarBoundariesInBothDirections() throws {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let source = "abc😀č€🙂xy\u{feff}ÁĀ\nend"
        for (encoding, foundation) in [(InspectorTextEncoding.utf8, String.Encoding.utf8),
                                      (.utf16LittleEndian, .utf16LittleEndian), (.utf16BigEndian, .utf16BigEndian)] {
            let bytes = try XCTUnwrap(source.data(using: foundation))
            try bytes.write(to: url)
            let reader = try PagedFileReader(url: url)
            for size in 4...18 {
                let offsets = Array(stride(from: 0, to: bytes.count, by: size))
                var expectedStart: UInt64 = 0
                var joined = ""
                for offset in offsets {
                    let page = try reader.readTextPage(at: UInt64(offset), pageSize: size, encoding: encoding)
                    XCTAssertEqual(page.offset, expectedStart)
                    expectedStart += UInt64(page.data.count)
                    joined += PagedFileReader.decode(page.data, encoding: encoding, atFileStart: page.offset == 0).text
                }
                XCTAssertEqual(expectedStart, reader.fileSize)
                XCTAssertEqual(joined, source, "encoding \(encoding) size \(size)")
                var reversed = ""
                for offset in offsets.reversed() {
                    let page = try reader.readTextPage(at: UInt64(offset), pageSize: size, encoding: encoding)
                    reversed = PagedFileReader.decode(page.data, encoding: encoding, atFileStart: page.offset == 0).text + reversed
                }
                XCTAssertEqual(reversed, source)
            }
        }
    }

    func testLegacyPrefixDoesNotLoseAByteAtAnApparentUTF8Boundary() throws {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let bytes = Data([0x80, 0x41, 0x42, 0xc3, 0xa9, 0x43])
        try bytes.write(to: url)
        let reader = try PagedFileReader(url: url)
        let first = try reader.readTextPage(at: 0, pageSize: 4)
        let decoded = PagedFileReader.decode(first.data)
        XCTAssertEqual(decoded.encoding, .windowsCP1252)
        let next = try reader.readTextPage(at: 4, pageSize: 4, encoding: decoded.encoding)
        XCTAssertEqual(first.data + next.data, bytes)
        XCTAssertEqual(decoded.text + PagedFileReader.decode(next.data, encoding: decoded.encoding).text, "€ABÃ©C")
    }

    func testTextPageNavigationInsideScalarAndAtMalformedEOF() throws {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url) }
        for (encoding, foundation) in [(InspectorTextEncoding.utf8, String.Encoding.utf8),
                                      (.utf16LittleEndian, .utf16LittleEndian), (.utf16BigEndian, .utf16BigEndian)] {
            let prefix = try XCTUnwrap("abc".data(using: foundation))
            let suffix = try XCTUnwrap("🙂end".data(using: foundation))
            try (prefix + suffix).write(to: url)
            let reader = try PagedFileReader(url: url)
            for delta in 0...3 {
                let page = try reader.readTextPage(at: UInt64(prefix.count + delta), encoding: encoding)
                XCTAssertEqual(page.offset, UInt64(prefix.count))
                XCTAssertEqual(page.data, suffix)
                let automatic = try reader.readTextPage(at: UInt64(prefix.count + delta))
                XCTAssertEqual(automatic.offset, page.offset)
                XCTAssertEqual(automatic.data, page.data)
            }
            let incomplete = prefix + suffix.prefix(3)
            try incomplete.write(to: url)
            let truncated = try PagedFileReader(url: url)
            XCTAssertEqual(try truncated.readTextPage(at: 0, encoding: encoding).data, incomplete)
        }
    }

    func testGoToLineInUTF16IgnoresUnrelatedLineFeedBytes() throws {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url) }
        for (encoding, foundation) in [(InspectorTextEncoding.utf16LittleEndian, String.Encoding.utf16LittleEndian),
                                      (.utf16BigEndian, .utf16BigEndian)] {
            let line = "Ċ😀\u{0a01}\r\n"
            let bytes = try XCTUnwrap((line + "second").data(using: foundation))
            try bytes.write(to: url)
            let reader = try PagedFileReader(url: url)
            let offset = try reader.offset(forLine: 2, chunkSize: 5, encoding: encoding)
            let page = try reader.readTextPage(at: offset, encoding: encoding)
            XCTAssertEqual(PagedFileReader.decode(page.data, encoding: encoding).text, "second")
        }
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

    func testSearchesEncodingsAndNonASCIIWithoutCaseSensitivity() throws {
        let fixtures: [(InspectorTextEncoding, String.Encoding, String)] = [
            (.utf8, .utf8, "žluťoučký"),
            (.utf16LittleEndian, .utf16LittleEndian, "ČĆŽŠĐ"),
            (.utf16BigEndian, .utf16BigEndian, "ČĆŽŠĐ"),
            (.isoLatin1, .isoLatin1, "café"),
            (.windowsCP1250, .windowsCP1250, "čćžšđ")
        ]
        for (index, fixture) in fixtures.enumerated() {
            let url = temporaryFile()
            defer { try? FileManager.default.removeItem(at: url) }
            let text = "prefix-\(fixture.2)-suffix"
            let data = try XCTUnwrap(text.data(using: fixture.1))
            try data.write(to: url)
            let reader = try PagedFileReader(url: url)
            let needle = try XCTUnwrap(fixture.2.uppercased().data(using: fixture.1))
            let expected = try XCTUnwrap(data.range(of: try XCTUnwrap(fixture.2.data(using: fixture.1))))
            let chunkSize = fixture.0 == .utf16LittleEndian || fixture.0 == .utf16BigEndian ? 12 : max(1, needle.count - 1)
            XCTAssertEqual(try reader.find(fixture.2.uppercased(), encoding: fixture.0, chunkSize: chunkSize), UInt64(expected.lowerBound), "encoding case \(index)")
        }
    }

    func testCaseSensitiveByteSearchMatchesAcrossSupportedEncodings() throws {
        let fixtures: [(InspectorTextEncoding, String.Encoding, String)] = [
            (.utf8, .utf8, "café"),
            (.windowsCP1252, .windowsCP1252, "café"),
            (.isoLatin1, .isoLatin1, "café"),
            (.windowsCP1250, .windowsCP1250, "čćž"),
            (.macRoman, .macOSRoman, "café"),
            (.utf16LittleEndian, .utf16LittleEndian, "café"),
            (.utf16BigEndian, .utf16BigEndian, "café")
        ]
        for (encoding, foundationEncoding, query) in fixtures {
            let url = temporaryFile()
            defer { try? FileManager.default.removeItem(at: url) }
            let prefix = "pre-"
            let source = prefix + query + "-post"
            let data = try XCTUnwrap(source.data(using: foundationEncoding))
            try data.write(to: url)
            let reader = try PagedFileReader(url: url)
            let offset = UInt64(try XCTUnwrap(prefix.data(using: foundationEncoding)).count)
            let chunkSize = encoding == .utf16LittleEndian || encoding == .utf16BigEndian ? 6 : 3
            let fastOptions = InspectorSearchOptions(encoding: encoding, caseSensitive: true, chunkSize: chunkSize)
            let slowOptions = InspectorSearchOptions(encoding: encoding, caseSensitive: true, regularExpression: true, chunkSize: chunkSize)
            let fast = try reader.search(query, options: fastOptions)
            let slow = try reader.search(query, options: slowOptions)
            XCTAssertEqual(fast, slow, "encoding=\(encoding)")
            XCTAssertEqual(fast?.byteRange, offset..<(offset + UInt64(try XCTUnwrap(query.data(using: foundationEncoding)).count)))
            XCTAssertEqual(try reader.search(query, from: reader.fileSize, backwards: true, options: fastOptions), slow)
        }
    }

    func testASCIICaseInsensitiveByteSearchAcrossCompatibleEncodings() throws {
        let fixtures: [(InspectorTextEncoding, String.Encoding)] = [
            (.utf8, .utf8),
            (.windowsCP1252, .windowsCP1252),
            (.isoLatin1, .isoLatin1),
            (.windowsCP1250, .windowsCP1250),
            (.macRoman, .macOSRoman)
        ]
        for (encoding, foundationEncoding) in fixtures {
            let url = temporaryFile()
            defer { try? FileManager.default.removeItem(at: url) }
            let source = "pre-NeEdLe-post"
            try XCTUnwrap(source.data(using: foundationEncoding)).write(to: url)
            let reader = try PagedFileReader(url: url)
            let fastOptions = InspectorSearchOptions(encoding: encoding, caseSensitive: false, chunkSize: 3)
            let slowOptions = InspectorSearchOptions(encoding: encoding, caseSensitive: false, regularExpression: true, chunkSize: 3)
            let expected = InspectorSearchMatch(byteRange: 4..<10)
            XCTAssertEqual(try reader.search("needle", options: fastOptions), expected, "encoding=\(encoding)")
            XCTAssertEqual(try reader.search("needle", options: fastOptions), try reader.search("needle", options: slowOptions), "decoded encoding=\(encoding)")
            XCTAssertEqual(try reader.search("needle", from: reader.fileSize, backwards: true, options: fastOptions), expected, "backward encoding=\(encoding)")
        }
    }

    func testFindsMarkerNearEndOfSparseFileLargerThanFourGiB() throws {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let fd = open(url.path, O_CREAT | O_WRONLY, mode_t(0o600))
        XCTAssertGreaterThanOrEqual(fd, 0)
        let fileSize: off_t = 5_000_000_000
        XCTAssertEqual(ftruncate(fd, fileSize), 0)
        let marker = Data("four-gib-plus-marker".utf8)
        let location = fileSize - off_t(marker.count)
        let written = marker.withUnsafeBytes { Darwin.pwrite(fd, $0.baseAddress!, marker.count, location) }
        XCTAssertEqual(written, marker.count)
        _ = close(fd)
        let reader = try PagedFileReader(url: url)
        XCTAssertEqual(try reader.find("four-gib-plus-marker", from: UInt64(location - 4), encoding: .utf8, chunkSize: 32), UInt64(location))
    }

    func testRegexWholeWordAndExactByteRange() throws {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let data = Data("scatter catapult cat".utf8)
        try data.write(to: url)
        let reader = try PagedFileReader(url: url)
        let wholeWord = try XCTUnwrap(reader.search("cat", options: InspectorSearchOptions(encoding: .utf8, wholeWords: true, chunkSize: 4)))
        XCTAssertEqual(wholeWord.byteRange, 17..<20)
        let regex = try XCTUnwrap(reader.search("c.t", options: InspectorSearchOptions(encoding: .utf8, regularExpression: true, chunkSize: 4)))
        XCTAssertEqual(regex.byteRange, 1..<4)
    }

    func testByteSearchMatchesDecodedSearchAcrossRandomizedUTF8Chunks() throws {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url) }
        var state: UInt64 = 0x9e3779b97f4a7c15
        func nextByte() -> UInt8 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return UInt8((state >> 32) % 26) + 97
        }
        for iteration in 0..<40 {
            var prefix = Data((0..<28).map { _ in nextByte() })
            prefix.append(contentsOf: "é".utf8)
            XCTAssertEqual(prefix.count, 30)
            var bytes = prefix
            bytes.append(contentsOf: Array("NeEdLe".utf8))
            bytes.append(contentsOf: "界".utf8)
            bytes.append(contentsOf: (0..<80).map { _ in nextByte() })
            try bytes.write(to: url)
            let reader = try PagedFileReader(url: url)
            let expectedOffset = UInt64(prefix.count)
            for caseSensitive in [true, false] {
                let query = caseSensitive ? "NeEdLe" : "needle"
                let fastOptions = InspectorSearchOptions(encoding: .utf8, caseSensitive: caseSensitive, chunkSize: 32)
                let slowOptions = InspectorSearchOptions(encoding: .utf8, caseSensitive: caseSensitive, regularExpression: true, chunkSize: 32)
                let fast = try reader.search(query, options: fastOptions)
                let slow = try reader.search(query, options: slowOptions)
                XCTAssertEqual(fast, slow, "iteration=\(iteration), caseSensitive=\(caseSensitive)")
                XCTAssertEqual(fast?.byteRange, expectedOffset..<(expectedOffset + 6))
                let fastBackwards = try reader.search(query, from: reader.fileSize, backwards: true, options: fastOptions)
                let slowBackwards = try reader.search(query, from: reader.fileSize, backwards: true, options: slowOptions)
                XCTAssertEqual(fastBackwards, slowBackwards, "backward iteration=\(iteration), caseSensitive=\(caseSensitive)")
                XCTAssertEqual(fastBackwards?.byteRange, expectedOffset..<(expectedOffset + 6))
            }
        }
    }

    func testSearchReportsMonotonicProgress() throws {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(repeating: 0, count: 1_000_000).write(to: url)
        let reader = try PagedFileReader(url: url)
        let recorder = SearchProgressRecorder()
        XCTAssertNil(try reader.search("missing", options: InspectorSearchOptions(encoding: .utf8, chunkSize: 32 * 1024),
                                       progress: { recorder.append($0) }))
        let values = recorder.values
        XCTAssertFalse(values.isEmpty)
        XCTAssertEqual(values.last, 1)
        XCTAssertTrue(zip(values, values.dropFirst()).allSatisfy { $0 <= $1 })
    }

    func testHexSearchAndNoMatch() throws {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([0x00, 0xde, 0xad, 0xbe, 0xef, 0xff]).write(to: url)
        let reader = try PagedFileReader(url: url)
        XCTAssertEqual(try reader.find("DE AD BE EF", mode: .hexadecimal, chunkSize: 2), 1)
        XCTAssertNil(try reader.find("CA FE", mode: .hexadecimal, chunkSize: 2))
    }

    func testSearchHonorsTaskCancellation() async throws {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(repeating: 0, count: 1_000_000).write(to: url)
        let reader = try PagedFileReader(url: url)
        let search = Task.detached { try reader.find("not-present", encoding: .utf8, chunkSize: 32) }
        search.cancel()
        do {
            _ = try await search.value
            XCTFail("Expected a cancelled search")
        } catch is CancellationError { }
    }

    private func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("lister-\(UUID().uuidString).bin")
    }
}

private final class SearchProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Double] = []
    var values: [Double] { lock.lock(); defer { lock.unlock() }; return storage }
    func append(_ value: Double) { lock.lock(); storage.append(value); lock.unlock() }
}
