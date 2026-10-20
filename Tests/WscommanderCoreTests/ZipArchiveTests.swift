import XCTest
@testable import WscommanderCore

final class ZipArchiveTests: XCTestCase {
    func testDeflateRoundTripAndExternalToolInteroperability() throws {
        let (root, source) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }

        let nested = source.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let payload = Data(String(repeating: "zip payload ", count: 20_000).utf8)
        let sourceFile = nested.appendingPathComponent("data.txt")
        try payload.write(to: sourceFile)

        let archiveURL = root.appendingPathComponent("created.zip")
        _ = try ZipArchiveWriter.create(from: [source], at: archiveURL, method: .deflate)
        let archive = try ZipArchive(url: archiveURL)

        let virtualChild = try XCTUnwrap(archive.children(of: "source").first)
        let directoryEntry = try XCTUnwrap(archive.entries.first { $0.path == "source/nested/" })
        XCTAssertEqual(virtualChild, directoryEntry)
        let destination = root.appendingPathComponent("out", isDirectory: true)
        _ = try archive.extract(to: destination)
        XCTAssertEqual(
            try Data(contentsOf: destination.appendingPathComponent("source/nested/data.txt")),
            payload
        )

        try run("/usr/bin/unzip", ["-t", archiveURL.path])
        try run(
            "/usr/bin/ditto",
            ["-x", "-k", archiveURL.path, root.appendingPathComponent("ditto-out").path]
        )
    }

    func testEOCDCommentContainingSignatureBytes() throws {
        let (root, source) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }

        let sourceFile = source.appendingPathComponent("file.txt")
        try Data("comment fixture".utf8).write(to: sourceFile)
        let originalURL = root.appendingPathComponent("original.zip")
        _ = try ZipArchiveWriter.create(from: [sourceFile], at: originalURL, method: .store)

        var bytes = try Data(contentsOf: originalURL)
        bytes.append(contentsOf: [0x50, 0x4b, 0x50, 0x4b])
        let commentLengthOffset = bytes.count - 6
        bytes[commentLengthOffset] = 4
        bytes[commentLengthOffset + 1] = 0
        let commentedURL = root.appendingPathComponent("commented.zip")
        try bytes.write(to: commentedURL)

        XCTAssertEqual(try ZipArchive(url: commentedURL).entries.count, 1)
    }

    func testReadsArchivesCreatedByDittoAndZip() throws {
        let (root, source) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }

        try Data("external archive fixture".utf8).write(to: source.appendingPathComponent("file.txt"))
        let dittoArchive = root.appendingPathComponent("ditto.zip")
        try run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", source.path, dittoArchive.path])
        XCTAssertTrue(try ZipArchive(url: dittoArchive).entries.contains { $0.path.contains("file.txt") })

        let zipExecutable = "/usr/bin/zip"
        guard FileManager.default.isExecutableFile(atPath: zipExecutable) else {
            throw XCTSkip("/usr/bin/zip is unavailable")
        }
        let zipArchive = root.appendingPathComponent("zip.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: zipExecutable)
        process.currentDirectoryURL = source
        process.arguments = ["-q", "-r", zipArchive.path, "."]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)

        let parsed = try ZipArchive(url: zipArchive)
        XCTAssertTrue(parsed.entries.contains { $0.path.contains("file.txt") })
        _ = try parsed.extract(to: root.appendingPathComponent("zip-out"))
    }

    func testFailedReplacementExtractionPreservesDestinationAndRemovesStage() throws {
        let (root, source) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }

        let sourceFile = source.appendingPathComponent("payload.txt")
        try Data("archive payload".utf8).write(to: sourceFile)
        let archiveURL = root.appendingPathComponent("corrupt-replacement.zip")
        _ = try ZipArchiveWriter.create(from: [sourceFile], at: archiveURL, method: .store)
        let archive = try ZipArchive(url: archiveURL)
        let entry = try XCTUnwrap(archive.entries.first)
        var bytes = try Data(contentsOf: archiveURL)
        let localOffset = Int(entry.localOffset)
        let fileNameLength = Int(bytes[localOffset + 26]) | (Int(bytes[localOffset + 27]) << 8)
        let extraFieldLength = Int(bytes[localOffset + 28]) | (Int(bytes[localOffset + 29]) << 8)
        bytes[localOffset + 30 + fileNameLength + extraFieldLength] ^= 1
        try bytes.write(to: archiveURL)

        let destination = root.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let existing = destination.appendingPathComponent(sourceFile.lastPathComponent)
        let original = Data("previous complete file".utf8)
        try original.write(to: existing)

        XCTAssertThrowsError(try ZipArchive(url: archiveURL).extract(to: destination, conflict: .replace))
        XCTAssertEqual(try Data(contentsOf: existing), original)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: destination.path),
            [existing.lastPathComponent]
        )
    }

    func testCRCZipSlipEncryptedUnsupportedAndSymlinkRejection() throws {
        let (root, source) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }

        let sourceFile = source.appendingPathComponent("12345678")
        try Data("content to validate".utf8).write(to: sourceFile)
        let archiveURL = root.appendingPathComponent("base.zip")
        _ = try ZipArchiveWriter.create(from: [sourceFile], at: archiveURL, method: .store)
        let archive = try ZipArchive(url: archiveURL)
        let entry = try XCTUnwrap(archive.entries.first)

        var corruptBytes = try Data(contentsOf: archiveURL)
        corruptBytes[Int(entry.localOffset) + 30 + 8 + 20] ^= 1
        let corruptURL = root.appendingPathComponent("corrupt.zip")
        try corruptBytes.write(to: corruptURL)
        XCTAssertThrowsError(
            try ZipArchive(url: corruptURL).extract(to: root.appendingPathComponent("crc-out"))
        ) { error in
            guard case ZipArchiveError.crcMismatch(let path) = error else {
                XCTFail("Expected a CRC-32 mismatch, got \(error)")
                return
            }
            XCTAssertEqual(path, entry.path)
        }

        let slip = ZipEntry(
            path: "../x.txt",
            uncompressedSize: entry.uncompressedSize,
            compressedSize: entry.compressedSize,
            modificationDate: nil,
            isDirectory: false,
            method: 0,
            isEncrypted: false,
            crc32: entry.crc32,
            localOffset: entry.localOffset,
            externalAttributes: 0
        )
        XCTAssertThrowsError(try archive.extract([slip], to: root.appendingPathComponent("slip-out")))

        let encrypted = ZipEntry(
            path: entry.path,
            uncompressedSize: entry.uncompressedSize,
            compressedSize: entry.compressedSize,
            modificationDate: nil,
            isDirectory: false,
            method: 0,
            isEncrypted: true,
            crc32: entry.crc32,
            localOffset: entry.localOffset,
            externalAttributes: 0
        )
        XCTAssertThrowsError(try archive.extract([encrypted], to: root.appendingPathComponent("encrypted-out")))

        let unsupported = ZipEntry(
            path: entry.path,
            uncompressedSize: entry.uncompressedSize,
            compressedSize: entry.compressedSize,
            modificationDate: nil,
            isDirectory: false,
            method: 99,
            isEncrypted: false,
            crc32: entry.crc32,
            localOffset: entry.localOffset,
            externalAttributes: 0
        )
        XCTAssertThrowsError(try archive.extract([unsupported], to: root.appendingPathComponent("unsupported-out")))

        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let archiveSymlink = ZipEntry(
            path: entry.path,
            uncompressedSize: 0,
            compressedSize: 0,
            modificationDate: nil,
            isDirectory: false,
            method: 0,
            isEncrypted: false,
            crc32: 0,
            localOffset: entry.localOffset,
            externalAttributes: UInt32(0xa000) << 16
        )
        XCTAssertThrowsError(try archive.extract([archiveSymlink], to: root.appendingPathComponent("archive-symlink-out")))

        let sourceFolder = source.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceFolder, withIntermediateDirectories: true)
        try Data("nested".utf8).write(to: sourceFolder.appendingPathComponent("victim.txt"))
        let treeArchiveURL = root.appendingPathComponent("tree.zip")
        _ = try ZipArchiveWriter.create(from: [sourceFolder], at: treeArchiveURL, method: .store)
        let destination = root.appendingPathComponent("nested-link-out", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: destination.appendingPathComponent("folder"),
            withDestinationURL: outside
        )
        XCTAssertThrowsError(try ZipArchive(url: treeArchiveURL).extract(to: destination))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent("victim.txt").path))
    }

    func testExtractionRejectsSymlinkAsFileParent() throws {
        let (root, source) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }

        let sourceFile = source.appendingPathComponent("payload.txt")
        let contents = Data("confined extraction".utf8)
        try contents.write(to: sourceFile)
        let archiveURL = root.appendingPathComponent("parent-symlink.zip")
        _ = try ZipArchiveWriter.create(from: [sourceFile], at: archiveURL, method: .store)
        let archive = try ZipArchive(url: archiveURL)
        let original = try XCTUnwrap(archive.entries.first)
        let redirected = ZipEntry(
            path: "link/payload.txt",
            uncompressedSize: original.uncompressedSize,
            compressedSize: original.compressedSize,
            modificationDate: original.modificationDate,
            isDirectory: false,
            method: original.method,
            isEncrypted: original.isEncrypted,
            crc32: original.crc32,
            localOffset: original.localOffset,
            externalAttributes: original.externalAttributes
        )
        let destination = root.appendingPathComponent("symlink-parent-out", isDirectory: true)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: destination.appendingPathComponent("link"),
            withDestinationURL: outside
        )

        XCTAssertThrowsError(try archive.extract([redirected], to: destination))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent("payload.txt").path))
    }

    func testTruncatedDeflateStreamTerminatesWithError() throws {
        let (root, source) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }

        let sourceFile = source.appendingPathComponent("data.bin")
        try Data(String(repeating: "deflate data", count: 8_000).utf8).write(to: sourceFile)
        let archiveURL = root.appendingPathComponent("deflate.zip")
        _ = try ZipArchiveWriter.create(from: [sourceFile], at: archiveURL, method: .deflate)
        let archive = try ZipArchive(url: archiveURL)
        let entry = try XCTUnwrap(archive.entries.first)
        let truncatedEntry = ZipEntry(
            path: entry.path,
            uncompressedSize: entry.uncompressedSize,
            compressedSize: entry.compressedSize - 1,
            modificationDate: entry.modificationDate,
            isDirectory: false,
            method: entry.method,
            isEncrypted: false,
            crc32: entry.crc32,
            localOffset: entry.localOffset,
            externalAttributes: entry.externalAttributes
        )

        XCTAssertThrowsError(try archive.extract([truncatedEntry], to: root.appendingPathComponent("truncated-out")))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("truncated-out/data.bin").path))
    }
    func testThrownCreationErrorRemovesPartialArchive() throws {
        let (root, source) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }

        let firstFile = source.appendingPathComponent("first.txt")
        let secondFile = source.appendingPathComponent("second.txt")
        try Data("first".utf8).write(to: firstFile)
        try Data("second".utf8).write(to: secondFile)
        let archiveURL = root.appendingPathComponent("failed.zip")

        XCTAssertThrowsError(
            try ZipArchiveWriter.create(from: [firstFile, secondFile], at: archiveURL, method: .store) { path, _, _ in
                if path == firstFile.lastPathComponent {
                    try? FileManager.default.removeItem(at: secondFile)
                }
            }
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: archiveURL.path))
    }


    func testCancellationRemovesPartialArchive() async throws {
        let (root, source) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }

        let sourceFile = source.appendingPathComponent("large.bin")
        try Data(repeating: 0x41, count: 8 * 1024 * 1024).write(to: sourceFile)
        let archiveURL = root.appendingPathComponent("cancelled.zip")
        let callbackEntered = DispatchSemaphore(value: 0)
        let releaseCallback = DispatchSemaphore(value: 0)
        let task = Task.detached {
            try ZipArchiveWriter.create(from: [sourceFile], at: archiveURL, method: .deflate) { _, _, _ in
                callbackEntered.signal()
                releaseCallback.wait()
            }
        }

        let waitTask = Task.detached {
            callbackEntered.wait(timeout: .now() + 10)
        }
        let callbackWaitResult = await waitTask.value
        XCTAssertEqual(callbackWaitResult, .success)
        task.cancel()
        releaseCallback.signal()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            XCTAssertFalse(FileManager.default.fileExists(atPath: archiveURL.path))
        } catch {
            XCTFail("Unexpected archive creation error: \(error)")
        }
    }

    private func fixture() throws -> (URL, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let source = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        return (root, source)
    }

    private func run(_ executable: String, _ arguments: [String]) throws {
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw XCTSkip("Missing tool: \(executable)")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "\(executable) \(arguments) failed")
    }
}
