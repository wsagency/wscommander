import Darwin
import Foundation
import XCTest
@testable import WscommanderCore

final class FileUtilitiesTests: XCTestCase {
    func testKnownDigestVectorsForEmptyAndABCFixtures() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("input")
        let vectors: [(String, [String])] = [
            ("", [
                "00000000",
                "d41d8cd98f00b204e9800998ecf8427e",
                "da39a3ee5e6b4b0d3255bfef95601890afd80709",
                "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
                "38b060a751ac96384cd9327eb1b1e36a21fdb71114be07434c0cc7bf63f6e1da274edebfe76f65fbd51ad2f14898b95b",
                "cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e",
                "a7ffc6f8bf1ed76651c14756a061d662f580ff4de43b49fa82d80a4b80f8434a",
                "a69f73cca23a9ac5c8b567dc185a756e97c982164fe25859e0d1dcc1475c80a615b2123af1f5f94c11e3e9402c3ac558f500199d95b6d3e301758586281dcd26",
                "af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262"
            ]),
            ("abc", [
                "352441c2",
                "900150983cd24fb0d6963f7d28e17f72",
                "a9993e364706816aba3e25717850c26c9cd0d89d",
                "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
                "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7",
                "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f",
                "3a985da74fe225b2045c172d6bd390bd855f086e3e9d525b46bfe24511431532",
                "b751850b1a57168a5693cd924b6b096e08f621827444f70d884f5d0240d2712e10e116e9192af3c91a7ec57647e3934057340b4cf408d5a56592f8274eec53f0",
                "6437b3ac38465133ffb63b75273a8db548c558465d79db03fd359c6cd5bd9d85"
            ])
        ]

        for (contents, expectedDigests) in vectors {
            try Data(contents.utf8).write(to: file)
            for (index, algorithm) in ChecksumAlgorithm.allCases.enumerated() {
                XCTAssertEqual(try FileChecksums.digest(file, algorithm: algorithm), expectedDigests[index])
            }
        }
    }

    func testSplitCombineRoundTripAndNoOverwrite() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("fixture.bin")
        let contents = Data((0..<100_000).map { UInt8($0 % 251) })
        try contents.write(to: source)

        let split = try FileUtilities.split(source, partSize: 17_000, to: directory)
        XCTAssertThrowsError(try FileUtilities.split(source, partSize: 17_000, to: directory))

        let destination = directory.appendingPathComponent("joined")
        try FileUtilities.combine(firstPart: split.parts[0], to: destination)
        XCTAssertEqual(try Data(contentsOf: destination), contents)
    }

    func testCombineRejectsMissingAndCorruptedParts() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let contents = Data((0..<100_000).map { UInt8($0 % 251) })

        let corruptedSource = directory.appendingPathComponent("corrupted.bin")
        try contents.write(to: corruptedSource)
        let corruptedSplit = try FileUtilities.split(corruptedSource, partSize: 17_000, to: directory)
        try Data("bad".utf8).write(to: corruptedSplit.parts[1])
        let corruptedOutput = directory.appendingPathComponent("corrupted-output")
        XCTAssertThrowsError(try FileUtilities.combine(firstPart: corruptedSplit.parts[0], to: corruptedOutput))
        XCTAssertFalse(FileManager.default.fileExists(atPath: corruptedOutput.path))

        let missingSource = directory.appendingPathComponent("missing.bin")
        try contents.write(to: missingSource)
        let missingSplit = try FileUtilities.split(missingSource, partSize: 17_000, to: directory)
        try FileManager.default.removeItem(at: missingSplit.parts[1])
        XCTAssertThrowsError(
            try FileUtilities.combine(
                firstPart: missingSplit.parts[0],
                to: directory.appendingPathComponent("missing-output")
            )
        ) { error in
            XCTAssertTrue(error is FileUtilitiesError)
        }
    }

    func testChecksumWriteFormatAndVerificationStatuses() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let matchingFile = directory.appendingPathComponent("matching")
        let mismatchingFile = directory.appendingPathComponent("mismatching")
        let checksumFile = directory.appendingPathComponent("checksums.sha256")
        try Data("abc".utf8).write(to: matchingFile)
        try Data("wrong".utf8).write(to: mismatchingFile)

        try FileChecksums.write([matchingFile, mismatchingFile], algorithm: .sha256, to: checksumFile, relativeTo: directory)
        let text = try String(contentsOf: checksumFile, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad  matching\n"))
        let incorrectDigest = String(repeating: "0", count: 64)
        try "\(try FileChecksums.digest(matchingFile, algorithm: .sha256))  matching\n\(incorrectDigest)  mismatching\n"
            .write(to: checksumFile, atomically: true, encoding: .utf8)
        XCTAssertEqual(try FileChecksums.verify(checksumFile).entries.map(\.status), [.ok, .mismatch])
        XCTAssertThrowsError(try FileChecksums.write([matchingFile], algorithm: .sha256, to: checksumFile, relativeTo: directory))

        let missingAndMalformed = directory.appendingPathComponent("entries.sha256")
        let correctDigest = try FileChecksums.digest(matchingFile, algorithm: .sha256)
        let contents = "\(correctDigest)  matching\n\(correctDigest)  absent\nBAD\n"
        try contents.write(to: missingAndMalformed, atomically: true, encoding: .utf8)
        let verification = try FileChecksums.verify(missingAndMalformed)
        XCTAssertEqual(verification.entries.map(\.status), [.ok, .missing])
        XCTAssertEqual(verification.malformedLines, [3])

        let unreadable = directory.appendingPathComponent("unreadable.sha256")
        try (String(repeating: "0", count: 64) + "  .\n").write(to: unreadable, atomically: true, encoding: .utf8)
        XCTAssertEqual(try FileChecksums.verify(unreadable).entries.first?.status, .unreadable)
    }
    func testSFVAndSHA384WriteAndVerify() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let spacedFile = directory.appendingPathComponent("file with spaces.bin")
        let otherFile = directory.appendingPathComponent("other")
        try Data("abc".utf8).write(to: spacedFile)
        try Data("wrong".utf8).write(to: otherFile)

        let sfv = directory.appendingPathComponent("checksums.sfv")
        try FileChecksums.write([spacedFile], algorithm: .crc32, to: sfv, relativeTo: directory)
        XCTAssertEqual(try String(contentsOf: sfv, encoding: .utf8), "file with spaces.bin 352441C2\n")
        try "; generated\nfile with spaces.bin 352441C2\nother 00000000\nabsent BAD\nmalformed\n"
            .write(to: sfv, atomically: true, encoding: .utf8)
        let verified = try FileChecksums.verify(sfv)
        XCTAssertEqual(verified.entries.map(\.status), [.ok, .mismatch])
        XCTAssertEqual(verified.entries.map(\.name), ["file with spaces.bin", "other"])
        XCTAssertEqual(verified.malformedLines, [4, 5])

        let sha = directory.appendingPathComponent("checksums.sha384")
        try FileChecksums.write([spacedFile], algorithm: .sha384, to: sha, relativeTo: directory)
        XCTAssertEqual(try FileChecksums.verify(sha).entries.map(\.status), [.ok])
    }


    func testVerifyRejectsUnknownChecksumExtension() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("checksums.txt")
        try "not a checksum list\n".write(to: file, atomically: true, encoding: .utf8)

        XCTAssertThrowsError(try FileChecksums.verify(file)) { error in
            guard case FileUtilitiesError.unsupportedChecksumExtension = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testCancellationOfSplitCombineAndHash() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let largeFile = directory.appendingPathComponent("large")
        let descriptor = open(largeFile.path, O_WRONLY | O_CREAT, 0o600)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: 64 * 1024, alignment: 1)
        buffer.initializeMemory(as: UInt8.self, repeating: 1, count: 64 * 1024)
        for _ in 0..<512 { _ = Darwin.write(descriptor, buffer, 64 * 1024) }
        _ = close(descriptor)
        buffer.deallocate()

        let splitTask = Task { try FileUtilities.split(largeFile, partSize: 1_024, to: directory) }
        splitTask.cancel()
        do {
            _ = try await splitTask.value
            XCTFail("Split should observe cancellation.")
        } catch is CancellationError {}

        let seed = directory.appendingPathComponent("seed")
        try Data(repeating: 1, count: 100).write(to: seed)
        let parts = try FileUtilities.split(seed, partSize: 20, to: directory)
        let combineTask = Task {
            try FileUtilities.combine(firstPart: parts.parts[0], to: directory.appendingPathComponent("cancelled"))
        }
        combineTask.cancel()
        do {
            _ = try await combineTask.value
            XCTFail("Combine should observe cancellation.")
        } catch is CancellationError {}

        let hashTask = Task { try FileChecksums.digest(largeFile, algorithm: .sha256) }
        hashTask.cancel()
        do {
            _ = try await hashTask.value
            XCTFail("Hashing should observe cancellation.")
        } catch is CancellationError {}
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
