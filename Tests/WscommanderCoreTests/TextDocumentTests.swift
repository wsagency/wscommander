import Darwin
import XCTest
@testable import WscommanderCore

final class TextDocumentTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("text-document-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: Line endings

    func testLineEndingDetectionPicksDominantSequenceAndDefaultsToLF() {
        XCTAssertEqual(TextLineEnding.detect(in: ""), .lf)
        XCTAssertEqual(TextLineEnding.detect(in: "single line"), .lf)
        XCTAssertEqual(TextLineEnding.detect(in: "a\nb\n"), .lf)
        XCTAssertEqual(TextLineEnding.detect(in: "a\r\nb\r\nc"), .crlf)
        XCTAssertEqual(TextLineEnding.detect(in: "a\rb\rc"), .cr)
        XCTAssertEqual(TextLineEnding.detect(in: "a\r\nb\r\nc\nd"), .crlf)
        XCTAssertEqual(TextLineEnding.detect(in: "a\nb\r\n"), .lf, "Ties prefer LF.")
    }

    func testNormalizationConvertsCRLFAndCRToLF() {
        XCTAssertEqual(TextLineEnding.normalize("a\r\nb\rc\nd"), "a\nb\nc\nd")
        XCTAssertEqual(TextLineEnding.normalize("\r\r\n"), "\n\n")
    }

    // MARK: Encoding round trips

    func testWindows1252CRLFRoundTripsByteForByte() throws {
        let original = try XCTUnwrap("Café crème\r\nnaïve €5\r\n".data(using: .windowsCP1252))
        let decoded = try TextDocumentCodec.decode(original)
        XCTAssertEqual(decoded.format, TextDocumentFormat(encoding: .windowsCP1252, includesByteOrderMark: false, lineEnding: .crlf))
        XCTAssertEqual(decoded.text, "Café crème\nnaïve €5\n")
        XCTAssertEqual(try TextDocumentCodec.encode(decoded.text, format: decoded.format), original)
        let edited = try TextDocumentCodec.encode(decoded.text + "añadido", format: decoded.format)
        XCTAssertEqual(edited, try XCTUnwrap("Café crème\r\nnaïve €5\r\nañadido".data(using: .windowsCP1252)))
    }

    func testUTF8ByteOrderMarkAndCRLineEndingsArePreserved() throws {
        let original = Data([0xEF, 0xBB, 0xBF]) + Data("one\rtwo\rčšž".utf8)
        let decoded = try TextDocumentCodec.decode(original)
        XCTAssertEqual(decoded.format, TextDocumentFormat(encoding: .utf8, includesByteOrderMark: true, lineEnding: .cr))
        XCTAssertEqual(decoded.text, "one\ntwo\nčšž")
        XCTAssertEqual(try TextDocumentCodec.encode(decoded.text, format: decoded.format), original)
    }

    func testUTF16LittleAndBigEndianWithByteOrderMarkRoundTrip() throws {
        for (encoding, foundation, mark) in [(InspectorTextEncoding.utf16LittleEndian, String.Encoding.utf16LittleEndian, [UInt8]([0xFF, 0xFE])),
                                             (.utf16BigEndian, .utf16BigEndian, [0xFE, 0xFF])] {
            let original = Data(mark) + (try XCTUnwrap("Zdravo\r\nđak 🙂".data(using: foundation)))
            let decoded = try TextDocumentCodec.decode(original)
            XCTAssertEqual(decoded.format, TextDocumentFormat(encoding: encoding, includesByteOrderMark: true, lineEnding: .crlf))
            XCTAssertEqual(decoded.text, "Zdravo\nđak 🙂")
            XCTAssertEqual(try TextDocumentCodec.encode(decoded.text, format: decoded.format), original)
        }
    }

    func testExplicitEncodingReinterpretsBytes() throws {
        let bytes = try XCTUnwrap("čćđ".data(using: .windowsCP1250))
        XCTAssertEqual(try TextDocumentCodec.decode(bytes).format.encoding, .windowsCP1252)
        let reopened = try TextDocumentCodec.decode(bytes, encoding: .windowsCP1250)
        XCTAssertEqual(reopened.text, "čćđ")
        XCTAssertEqual(try TextDocumentCodec.encode(reopened.text, format: reopened.format), bytes)
    }

    func testEncodingConversionAndUnrepresentableCharacters() throws {
        let format = TextDocumentFormat(encoding: .utf8, includesByteOrderMark: false, lineEnding: .crlf)
        let latin = format.converting(to: .isoLatin1)
        XCTAssertEqual(latin, TextDocumentFormat(encoding: .isoLatin1, includesByteOrderMark: false, lineEnding: .crlf))
        XCTAssertEqual(try TextDocumentCodec.encode("é\n", format: latin), Data([0xE9, 0x0D, 0x0A]))
        XCTAssertThrowsError(try TextDocumentCodec.encode("🙂", format: latin)) { error in
            XCTAssertEqual(error as? TextDocumentError, .unrepresentable(.isoLatin1))
        }
        XCTAssertTrue(format.converting(to: .utf16LittleEndian).includesByteOrderMark)
        XCTAssertFalse(format.converting(to: .utf16LittleEndian).converting(to: .utf8).includesByteOrderMark)
        let utf16WithoutMark = TextDocumentFormat(encoding: .utf16BigEndian, includesByteOrderMark: false, lineEnding: .lf)
        XCTAssertFalse(utf16WithoutMark.converting(to: .utf16LittleEndian).includesByteOrderMark)
        XCTAssertFalse(TextDocumentFormat(encoding: .macRoman, includesByteOrderMark: true, lineEnding: .lf).includesByteOrderMark)
    }

    // MARK: Binary and size guards

    func testBinaryAndUndecodableContentIsRejected() {
        XCTAssertThrowsError(try TextDocumentCodec.decode(Data([0x41, 0x00, 0x42, 0xFF, 0x00, 0x10, 0x00, 0x00]))) { error in
            XCTAssertEqual(error as? TextDocumentError, .binaryContent)
        }
        XCTAssertThrowsError(try TextDocumentCodec.decode(Data("text\u{0}more".utf8))) { error in
            XCTAssertEqual(error as? TextDocumentError, .binaryContent)
        }
        XCTAssertThrowsError(try TextDocumentCodec.decode(Data([0xC3, 0x28]), encoding: .utf8)) { error in
            XCTAssertEqual(error as? TextDocumentError, .undecodable(.utf8))
        }
        XCTAssertNoThrow(try TextDocumentCodec.decode(Data()))
    }

    func testLoadRefusesFilesAboveTheSizeLimitAndDirectories() throws {
        XCTAssertEqual(TextDocumentCodec.maximumEditableFileSize, 32 * 1024 * 1024)
        let url = directory.appendingPathComponent("big.txt")
        try Data(repeating: 0x61, count: 2048).write(to: url)
        XCTAssertThrowsError(try TextDocumentFile.load(from: url, sizeLimit: 1024)) { error in
            XCTAssertEqual(error as? TextDocumentError, .tooLarge(size: 2048, limit: 1024))
        }
        XCTAssertEqual(try TextDocumentFile.load(from: url, sizeLimit: 2048).document.text.count, 2048)
        XCTAssertThrowsError(try TextDocumentFile.load(from: directory)) { error in
            XCTAssertEqual(error as? TextDocumentError, .notRegularFile)
        }
    }

    // MARK: Saving

    func testWritePreservesPermissionsAndExtendedAttributesAndReplacesAtomically() throws {
        let url = directory.appendingPathComponent("script.sh")
        try Data("echo one\n".utf8).write(to: url)
        XCTAssertEqual(chmod(url.path, 0o751), 0)
        let value = Array("kept".utf8)
        XCTAssertEqual(setxattr(url.path, "org.wscommander.test", value, value.count, 0, 0), 0)
        XCTAssertEqual(setxattr(url.path, "com.apple.TextEncoding", "utf-8;134217984", 15, 0, 0), 0)
        let before = try XCTUnwrap(TextFileSnapshot.current(at: url))

        let snapshot = try TextDocumentFile.write(Data("echo two\n".utf8), to: url, discardingTextEncodingAttribute: true)

        XCTAssertEqual(try Data(contentsOf: url), Data("echo two\n".utf8))
        XCTAssertNotEqual(snapshot, before)
        XCTAssertEqual(snapshot, TextFileSnapshot.current(at: url))
        var info = stat()
        XCTAssertEqual(stat(url.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o7777, 0o751)
        var buffer = [UInt8](repeating: 0, count: 16)
        let length = getxattr(url.path, "org.wscommander.test", &buffer, buffer.count, 0, 0)
        XCTAssertEqual(Array(buffer.prefix(max(0, length))), value)
        XCTAssertEqual(getxattr(url.path, "com.apple.TextEncoding", nil, 0, 0, 0), -1, "A stale encoding hint is dropped.")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.contains("wscommander-") }
        XCTAssertEqual(leftovers, [])
    }

    func testWriteCreatesNewFilesAndKeepsHardLinksIntact() throws {
        let created = directory.appendingPathComponent("new.txt")
        try TextDocumentFile.write(Data("fresh".utf8), to: created)
        XCTAssertEqual(try Data(contentsOf: created), Data("fresh".utf8))

        let link = directory.appendingPathComponent("link.txt")
        XCTAssertEqual(Darwin.link(created.path, link.path), 0)
        try TextDocumentFile.write(Data("shared".utf8), to: created)
        XCTAssertEqual(try Data(contentsOf: link), Data("shared".utf8))
    }

    func testWriteRefusesReadOnlyFiles() throws {
        let url = directory.appendingPathComponent("locked.txt")
        try Data("original".utf8).write(to: url)
        XCTAssertEqual(chmod(url.path, 0o444), 0)
        XCTAssertThrowsError(try TextDocumentFile.write(Data("changed".utf8), to: url)) { error in
            XCTAssertEqual(error as? TextDocumentError, .readOnly)
        }
        XCTAssertEqual(try Data(contentsOf: url), Data("original".utf8))
    }

    func testSnapshotDetectsExternalModification() throws {
        let url = directory.appendingPathComponent("watched.txt")
        try Data("a".utf8).write(to: url)
        let loaded = try TextDocumentFile.load(from: url)
        XCTAssertEqual(loaded.snapshot, TextFileSnapshot.current(at: url))
        try Data("ab".utf8).write(to: url)
        XCTAssertNotEqual(loaded.snapshot, TextFileSnapshot.current(at: url))
        try FileManager.default.removeItem(at: url)
        XCTAssertNil(TextFileSnapshot.current(at: url))
    }

    // MARK: Line positions

    func testLineAndColumnPositions() {
        let text = "first\nsecond 🙂x\n\nlast" as NSString
        XCTAssertEqual(TextLinePosition.position(at: 0, in: text).line, 1)
        XCTAssertEqual(TextLinePosition.position(at: 3, in: text).column, 4)
        let afterEmoji = TextLinePosition.position(at: 6 + 7 + 2, in: text)
        XCTAssertEqual(afterEmoji.line, 2)
        XCTAssertEqual(afterEmoji.column, 9, "Columns count characters, not UTF-16 units.")
        XCTAssertEqual(TextLinePosition.position(at: text.length, in: text).line, 4)
        let hinted = TextLinePosition.position(at: text.length, in: text, startingFrom: TextLinePosition.position(at: 8, in: text))
        XCTAssertEqual(hinted, TextLinePosition.position(at: text.length, in: text))
        XCTAssertEqual(TextLinePosition.location(ofLine: 1, in: text), 0)
        XCTAssertEqual(TextLinePosition.location(ofLine: 2, in: text), 6)
        XCTAssertEqual(TextLinePosition.location(ofLine: 4, in: text), text.length - 4)
        XCTAssertNil(TextLinePosition.location(ofLine: 5, in: text))
        XCTAssertNil(TextLinePosition.location(ofLine: 0, in: text))
    }

    // MARK: Settings

    func testEditorBehaviorDefaultsToBuiltInAndMigratesExistingSettings() throws {
        XCTAssertEqual(ApplicationSettings.default.viewerEditorTerminal.editorBehavior, .builtInEditor)
        let url = directory.appendingPathComponent("settings.json")
        var settings = ApplicationSettings.default
        settings.viewerEditorTerminal.editorBehavior = .externalApplication
        settings.viewerEditorTerminal.editorBundleIdentifier = "org.example.editor"
        let store = SettingsStore(url: url)
        try store.save(settings)
        XCTAssertEqual(try store.loadOrBackup().settings.viewerEditorTerminal.editorBehavior, .externalApplication)

        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var storedSettings = try XCTUnwrap(document["settings"] as? [String: Any])
        var viewer = try XCTUnwrap(storedSettings["viewerEditorTerminal"] as? [String: Any])
        viewer.removeValue(forKey: "editorBehavior")
        storedSettings["viewerEditorTerminal"] = viewer
        document["settings"] = storedSettings
        try JSONSerialization.data(withJSONObject: document).write(to: url)
        let migrated = try store.loadOrBackup()
        XCTAssertEqual(migrated.settings.viewerEditorTerminal.editorBehavior, .builtInEditor)
        XCTAssertEqual(migrated.settings.viewerEditorTerminal.editorBundleIdentifier, "org.example.editor")
        let backups = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0 != "settings.json" }
        XCTAssertEqual(backups, [], "Migration must not back up the existing document.")
    }
}
