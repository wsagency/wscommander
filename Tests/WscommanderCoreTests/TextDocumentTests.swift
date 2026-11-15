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
        TextDocumentFile.injectedFailure = nil
        chmod(directory.path, 0o755)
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

    func testMixedLineEndingsAreReportedSoSavingCanAskBeforeNormalizing() throws {
        XCTAssertFalse(TextLineEnding.analyze("a\r\nb\r\n").isMixed)
        XCTAssertFalse(TextLineEnding.analyze("no breaks").isMixed)
        XCTAssertTrue(TextLineEnding.analyze("a\nb\r").isMixed)
        let bytes = Data("a\r\nb\r\nc\nd\r".utf8)
        let decoded = try TextDocumentCodec.decode(bytes)
        XCTAssertTrue(decoded.hasMixedLineEndings)
        XCTAssertEqual(decoded.format.lineEnding, .crlf)
        XCTAssertEqual(try TextDocumentCodec.encode(decoded.text, format: decoded.format), Data("a\r\nb\r\nc\r\nd\r\n".utf8),
                       "Encoding normalizes, which is why the editor confirms the first save.")
        XCTAssertFalse(try TextDocumentCodec.decode(Data("a\r\nb\r\n".utf8)).hasMixedLineEndings)
    }

    func testEveryEncodingLineEndingAndByteOrderMarkRoundTrips() throws {
        let encodings: [(InspectorTextEncoding, String.Encoding)] = [
            (.utf8, .utf8), (.utf16LittleEndian, .utf16LittleEndian), (.utf16BigEndian, .utf16BigEndian),
            (.windowsCP1250, .windowsCP1250), (.windowsCP1252, .windowsCP1252), (.macRoman, .macOSRoman), (.isoLatin1, .isoLatin1)
        ]
        var cases = 0
        for (encoding, foundation) in encodings {
            let marks: [Bool] = encoding == .utf8 ? [false, true] : TextDocumentFormat.supportsByteOrderMark(encoding) ? [true] : [false]
            for ending in ["\n", "\r\n", "\r"] {
                for trailing in [false, true] {
                    for mark in marks {
                        let text = "Café\(ending)text\t\u{1}\u{7}\u{1B}" + (trailing ? ending : "")
                        let bytes = Data(mark ? TextDocumentFormat.byteOrderMark(for: encoding) : []) + (try XCTUnwrap(text.data(using: foundation)))
                        let decoded = try TextDocumentCodec.decode(bytes, encoding: encoding)
                        XCTAssertFalse(decoded.hasMixedLineEndings)
                        XCTAssertEqual(try TextDocumentCodec.encode(decoded.text, format: decoded.format), bytes,
                                       "\(encoding), \(ending.debugDescription), trailing \(trailing), BOM \(mark)")
                        cases += 1
                    }
                }
            }
        }
        XCTAssertEqual(cases, 48)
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

    // MARK: Save failure safety

    private typealias Step = TextDocumentFile.WriteStep

    private func makeFile(_ name: String, _ contents: String = "valuable original\r\n") throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        return url
    }

    private func setAttribute(_ name: String, _ value: String, on url: URL) {
        let bytes = Array(value.utf8)
        XCTAssertEqual(setxattr(url.path, name, bytes, bytes.count, 0, 0), 0, name)
    }

    private func attribute(_ name: String, of url: URL) -> String? {
        var buffer = [UInt8](repeating: 0, count: 256)
        let length = getxattr(url.path, name, &buffer, buffer.count, 0, 0)
        return length < 0 ? nil : String(decoding: buffer.prefix(length), as: UTF8.self)
    }

    /// Fails `step` with `code`, optionally only from its `fromCall`-th invocation on.
    private func inject(_ step: Step, _ code: Int32, fromCall: Int = 1) {
        var calls = 0
        TextDocumentFile.injectedFailure = { candidate in
            guard candidate == step else { return nil }
            calls += 1
            return calls >= fromCall ? code : nil
        }
    }

    private func backups(named name: String) throws -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: TextDocumentFile.backupDirectory.path)) ?? [])
            .filter { $0.hasSuffix(name) }
    }

    func testInPlaceSaveFailuresLeaveHardLinkedOriginalIntact() throws {
        let original = Data("valuable original\r\n".utf8)
        let cases: [(Step, Int32, Int)] = [(.backup, ENOSPC, 1), (.reserve, ENOSPC, 1), (.inPlaceWrite, ENOSPC, 1),
                                          (.inPlaceWrite, EIO, 2), (.truncate, EIO, 1), (.inPlaceSync, EIO, 1)]
        for (index, (step, code, fromCall)) in cases.enumerated() {
            let name = "linked-\(index)-\(UUID().uuidString.prefix(6)).txt"
            let url = try makeFile(name)
            let peer = directory.appendingPathComponent("peer-\(index).txt")
            XCTAssertEqual(link(url.path, peer.path), 0)
            setAttribute("org.wscommander.test", "kept", on: url)
            let before = try XCTUnwrap(TextFileSnapshot.current(at: url))
            // Longer than one write chunk, so a later chunk can fail after earlier ones landed.
            let replacement = Data(repeating: 0x62, count: TextDocumentFile.writeChunkSize * 2 + 17)
            inject(step, code, fromCall: fromCall)
            XCTAssertThrowsError(try TextDocumentFile.write(replacement, to: url), "\(step)") { error in
                XCTAssertEqual(error as? TextDocumentError, .ioFailure(code), "\(step)")
            }
            TextDocumentFile.injectedFailure = nil
            XCTAssertEqual(try Data(contentsOf: url), original, "\(step) #\(fromCall)")
            XCTAssertEqual(try Data(contentsOf: peer), original, "\(step) #\(fromCall)")
            XCTAssertEqual(TextFileSnapshot.current(at: url)?.inode, before.inode)
            XCTAssertEqual(TextFileSnapshot.current(at: url)?.modificationSeconds, before.modificationSeconds)
            XCTAssertEqual(attribute("org.wscommander.test", of: url), "kept")
            XCTAssertEqual(try backups(named: name), [], "\(step): the backup is removed after restoring.")
        }
    }

    func testInPlaceSaveShrinksOnlyAfterTheNewBytesAreWritten() throws {
        let url = try makeFile("shrink.txt", "a much longer original line\n")
        XCTAssertEqual(link(url.path, directory.appendingPathComponent("shrink-peer.txt").path), 0)
        try TextDocumentFile.write(Data("short\n".utf8), to: url)
        XCTAssertEqual(try Data(contentsOf: url), Data("short\n".utf8))
        try TextDocumentFile.write(Data("grown again to a longer line\n".utf8), to: url)
        XCTAssertEqual(try Data(contentsOf: url), Data("grown again to a longer line\n".utf8))
    }

    func testFailedInPlaceRestoreKeepsAndReportsTheBackup() throws {
        let name = "unrestorable-\(UUID().uuidString.prefix(6)).txt"
        let url = try makeFile(name)
        XCTAssertEqual(link(url.path, directory.appendingPathComponent("unrestorable-peer.txt").path), 0)
        TextDocumentFile.injectedFailure = { [.inPlaceWrite, .restore].contains($0) ? EIO : nil }
        var backupPath: String?
        XCTAssertThrowsError(try TextDocumentFile.write(Data("new".utf8), to: url)) { error in
            guard case .restoreFailed(EIO, let path)? = error as? TextDocumentError else {
                return XCTFail("Unexpected error \(error)")
            }
            backupPath = path
            XCTAssertTrue(error.localizedDescription.contains(path))
        }
        TextDocumentFile.injectedFailure = nil
        let path = try XCTUnwrap(backupPath)
        defer { unlink(path) }
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), Data("valuable original\r\n".utf8))
        var info = stat()
        XCTAssertEqual(stat(path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
    }

    func testFailedTimeRestoreKeepsAndReportsTheBackup() throws {
        let name = "untimed-\(UUID().uuidString.prefix(6)).txt"
        let url = try makeFile(name)
        XCTAssertEqual(link(url.path, directory.appendingPathComponent("untimed-peer.txt").path), 0)
        TextDocumentFile.injectedFailure = { [.inPlaceWrite, .restoreTimes].contains($0) ? EIO : nil }
        var backupPath: String?
        XCTAssertThrowsError(try TextDocumentFile.write(Data("new".utf8), to: url)) { error in
            guard case .restoreFailed(EIO, let path)? = error as? TextDocumentError else {
                return XCTFail("Unexpected error \(error)")
            }
            backupPath = path
        }
        TextDocumentFile.injectedFailure = nil
        let path = try XCTUnwrap(backupPath)
        defer { unlink(path) }
        XCTAssertEqual(try Data(contentsOf: url), Data("valuable original\r\n".utf8), "The bytes are still written back.")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), Data("valuable original\r\n".utf8))
    }

    func testAtomicSaveOfLongNameUsesBoundedStagingName() throws {
        // 250 UTF-8 bytes: valid, but too long to carry a suffix within NAME_MAX (255).
        let name = String(repeating: "a", count: 246) + ".txt"
        XCTAssertEqual(name.utf8.count, 250)
        let url = try makeFile(name)
        let before = try XCTUnwrap(TextFileSnapshot.current(at: url))

        let snapshot = try TextDocumentFile.write(Data("saved".utf8), to: url)

        XCTAssertEqual(try Data(contentsOf: url), Data("saved".utf8))
        XCTAssertNotEqual(snapshot.inode, before.inode, "The save used the atomic rename, not the in-place fallback.")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.contains("wscommander-") }
        XCTAssertEqual(leftovers, [])
    }

    func testInPlaceSaveOfLongNameUsesBoundedBackupInAppDirectory() throws {
        // 230 UTF-8 bytes: a valid name that would exceed NAME_MAX inside a prefixed backup name.
        let name = String(repeating: "č", count: 113) + ".txt"
        XCTAssertEqual(name.utf8.count, 230)
        let url = try makeFile(name)
        XCTAssertEqual(link(url.path, directory.appendingPathComponent("long-peer.txt").path), 0)
        try TextDocumentFile.write(Data("replacement".utf8), to: url)
        XCTAssertEqual(try Data(contentsOf: url), Data("replacement".utf8))

        TextDocumentFile.injectedFailure = { [.inPlaceWrite, .restore].contains($0) ? EIO : nil }
        var backupPath: String?
        XCTAssertThrowsError(try TextDocumentFile.write(Data("new".utf8), to: url)) { error in
            if case .restoreFailed(_, let path)? = error as? TextDocumentError { backupPath = path }
        }
        TextDocumentFile.injectedFailure = nil
        let path = try XCTUnwrap(backupPath)
        defer { unlink(path) }
        let backup = URL(fileURLWithPath: path)
        XCTAssertEqual(backup.deletingLastPathComponent().standardizedFileURL, TextDocumentFile.backupDirectory.standardizedFileURL)
        XCTAssertLessThanOrEqual(backup.lastPathComponent.utf8.count, 101)
        XCTAssertEqual(try Data(contentsOf: backup), Data("replacement".utf8))
        var info = stat()
        XCTAssertEqual(stat(TextDocumentFile.backupDirectory.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o700)
    }

    func testRemoveStaleBackupsDeletesOnlyOldBackups() throws {
        let backups = directory.appendingPathComponent("backups", isDirectory: true)
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: false)
        let now = Date()
        let stale = backups.appendingPathComponent("stale.txt")
        let fresh = backups.appendingPathComponent("fresh.txt")
        try Data("old".utf8).write(to: stale)
        try Data("new".utf8).write(to: fresh)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-25 * 60 * 60)], ofItemAtPath: stale.path)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-60)], ofItemAtPath: fresh.path)
        XCTAssertEqual(TextDocumentFile.removeStaleBackups(in: backups, now: now), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
        XCTAssertEqual(TextDocumentFile.removeStaleBackups(in: directory.appendingPathComponent("missing"), now: now), 0)
    }

    func testUnwritableDirectoryRewritesInPlaceAndFailuresKeepTheOriginal() throws {
        let url = try makeFile("in-place.txt")
        let before = try XCTUnwrap(TextFileSnapshot.current(at: url))
        XCTAssertEqual(chmod(directory.path, 0o555), 0)
        defer { chmod(directory.path, 0o755) }
        inject(.inPlaceWrite, ENOSPC)
        XCTAssertThrowsError(try TextDocumentFile.write(Data("replacement".utf8), to: url))
        TextDocumentFile.injectedFailure = nil
        XCTAssertEqual(try Data(contentsOf: url), Data("valuable original\r\n".utf8))

        let saved = try TextDocumentFile.write(Data("replacement".utf8), to: url)
        XCTAssertEqual(saved.inode, before.inode)
        XCTAssertEqual(try Data(contentsOf: url), Data("replacement".utf8))
    }

    func testAtomicSaveFailuresLeaveOriginalAndRemoveTemporaryFile() throws {
        let metadataSteps: [Step] = [.metadataSource, .metadata, .permissions, .creationDate, .modificationDate]
        for step in [Step.temporaryWrite, .temporarySync, .rename] + metadataSteps {
            let url = try makeFile("atomic.txt")
            setAttribute("org.wscommander.test", "finder-data", on: url)
            inject(step, EIO)
            XCTAssertThrowsError(try TextDocumentFile.write(Data("replacement".utf8), to: url), "\(step)") { error in
                let expected: TextDocumentError = metadataSteps.contains(step) ? .metadataNotPreserved(EIO) : .ioFailure(EIO)
                XCTAssertEqual(error as? TextDocumentError, expected, "\(step)")
            }
            TextDocumentFile.injectedFailure = nil
            XCTAssertEqual(try Data(contentsOf: url), Data("valuable original\r\n".utf8), "\(step)")
            XCTAssertEqual(attribute("org.wscommander.test", of: url), "finder-data", "\(step)")
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["atomic.txt"], "\(step)")
            try FileManager.default.removeItem(at: url)
        }
        XCTAssertFalse(try XCTUnwrap(TextDocumentError.metadataNotPreserved(EIO).errorDescription).isEmpty)
    }

    func testUnreadableOriginalIsNotReplacedWithoutItsAttributes() throws {
        let url = try makeFile("write-only.txt")
        setAttribute("org.wscommander.test", "tag", on: url)
        XCTAssertEqual(chmod(url.path, 0o222), 0)
        defer { chmod(url.path, 0o600) }
        XCTAssertThrowsError(try TextDocumentFile.write(Data("new".utf8), to: url)) { error in
            XCTAssertEqual(error as? TextDocumentError, .metadataNotPreserved(EACCES))
        }
        XCTAssertEqual(chmod(url.path, 0o600), 0)
        XCTAssertEqual(try Data(contentsOf: url), Data("valuable original\r\n".utf8))
        XCTAssertEqual(attribute("org.wscommander.test", of: url), "tag")
    }

    func testUnsupportedMetadataCopyFallsBackToInPlaceRewrite() throws {
        let url = try makeFile("unsupported.txt")
        setAttribute("org.wscommander.test", "kept", on: url)
        let before = try XCTUnwrap(TextFileSnapshot.current(at: url))
        inject(.metadata, ENOTSUP)
        let saved = try TextDocumentFile.write(Data("new".utf8), to: url)
        TextDocumentFile.injectedFailure = nil
        XCTAssertEqual(saved.inode, before.inode)
        XCTAssertEqual(try Data(contentsOf: url), Data("new".utf8))
        XCTAssertEqual(attribute("org.wscommander.test", of: url), "kept")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["unsupported.txt"])
    }

    func testAtomicSaveKeepsCreationDateFlagsTagsAndACLButUpdatesModificationTime() throws {
        let url = try makeFile("dated.txt")
        let old = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.creationDate: old, .modificationDate: old], ofItemAtPath: url.path)
        XCTAssertEqual(chflags(url.path, UInt32(UF_HIDDEN)), 0)
        setAttribute("com.apple.metadata:_kMDItemUserTags", "review-tags", on: url)
        let finderInfo = [UInt8](repeating: 0, count: 8) + [0x01, 0x00] + [UInt8](repeating: 0, count: 22)
        XCTAssertEqual(setxattr(url.path, "com.apple.FinderInfo", finderInfo, finderInfo.count, 0, 0), 0)
        let acl = Process()
        acl.executableURL = URL(fileURLWithPath: "/bin/chmod")
        acl.arguments = ["+a", "everyone allow read", url.path]
        try acl.run()
        acl.waitUntilExit()
        XCTAssertEqual(acl.terminationStatus, 0)
        let aclBefore = aclText(url)
        var before = stat()
        XCTAssertEqual(stat(url.path, &before), 0)

        try TextDocumentFile.write(Data("new".utf8), to: url)

        var after = stat()
        XCTAssertEqual(stat(url.path, &after), 0)
        XCTAssertEqual(after.st_birthtimespec.tv_sec, 1_000_000_000)
        XCTAssertGreaterThan(after.st_mtimespec.tv_sec, 1_000_000_000)
        XCTAssertEqual(after.st_flags & UInt32(UF_HIDDEN), UInt32(UF_HIDDEN))
        XCTAssertEqual(attribute("com.apple.metadata:_kMDItemUserTags", of: url), "review-tags")
        var copiedInfo = [UInt8](repeating: 0, count: 32)
        XCTAssertEqual(getxattr(url.path, "com.apple.FinderInfo", &copiedInfo, copiedInfo.count, 0, 0), 32)
        XCTAssertEqual(copiedInfo, finderInfo)
        XCTAssertNotNil(aclBefore)
        XCTAssertEqual(aclText(url), aclBefore)
        XCTAssertNotEqual(after.st_ino, before.st_ino, "Atomic replacement gives the file a new inode.")
    }

    private func aclText(_ url: URL) -> String? {
        guard let acl = acl_get_file(url.path, ACL_TYPE_EXTENDED) else { return nil }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var length: ssize_t = 0
        guard let text = acl_to_text(acl, &length) else { return nil }
        defer { acl_free(text) }
        return String(cString: text)
    }

    func testSaveThroughResolvedSymlinkKeepsLinkAndAttributes() throws {
        let url = try makeFile("real.txt")
        let symbolic = directory.appendingPathComponent("alias.txt")
        XCTAssertEqual(symlink(url.path, symbolic.path), 0)
        setAttribute("com.apple.quarantine", "0081;5f5e1000;Wscommander;00000000-0000-0000-0000-000000000001", on: url)
        setAttribute("org.wscommander.empty", "", on: url)
        try TextDocumentFile.write(Data("new".utf8), to: symbolic.resolvingSymlinksInPath().standardizedFileURL)
        var info = stat()
        XCTAssertEqual(lstat(symbolic.path, &info), 0)
        XCTAssertEqual(info.st_mode & S_IFMT, S_IFLNK)
        XCTAssertEqual(try Data(contentsOf: url), Data("new".utf8))
        XCTAssertNotNil(attribute("com.apple.quarantine", of: url))
        XCTAssertEqual(attribute("org.wscommander.empty", of: url), "")
    }

    // MARK: External changes

    func testChangeTrackerStillConfirmsOverwriteAfterKeepEditing() throws {
        let url = try makeFile("tracked.txt")
        let loaded = TextFileSnapshot.current(at: url)
        var tracker = TextFileChangeTracker(loaded: loaded)
        XCTAssertFalse(tracker.shouldNotify(loaded))
        XCTAssertFalse(tracker.requiresOverwriteConfirmation(loaded))

        try Data("external".utf8).write(to: url)
        let external = TextFileSnapshot.current(at: url)
        XCTAssertTrue(tracker.shouldNotify(external))
        tracker.acknowledge(external)
        XCTAssertFalse(tracker.shouldNotify(external), "Keep Editing is not asked again for the same change.")
        XCTAssertTrue(tracker.requiresOverwriteConfirmation(external), "Saving must still confirm replacing it.")

        try FileManager.default.removeItem(at: url)
        XCTAssertTrue(tracker.shouldNotify(nil))
        tracker.acknowledge(nil)
        XCTAssertFalse(tracker.shouldNotify(nil))
        XCTAssertFalse(tracker.requiresOverwriteConfirmation(nil), "Saving recreates a removed file without asking.")

        let saved = try TextDocumentFile.write(Data("mine".utf8), to: url)
        tracker.didLoadOrSave(saved)
        XCTAssertFalse(tracker.shouldNotify(saved))
        XCTAssertFalse(tracker.requiresOverwriteConfirmation(saved))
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
