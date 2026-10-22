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

    func testBLAKE3SeparateStreamingUpdates() {
        let input = Data((0..<31_744).map { UInt8($0 % 251) })
        var hasher = BLAKE3()
        for offset in stride(from: 0, to: input.count, by: 257) {
            hasher.update(input.subdata(in: offset..<min(offset + 257, input.count)))
        }
        XCTAssertEqual(hasher.finalize().map { String(format: "%02x", $0) }.joined(), "62b6960e1a44bcc1eb1a611a8d6235b6b4b78f32e7abc4fb4c6cdcce94895c47")
    }

    func testSHA3AndBLAKE3StandardChecksumExtensions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("sample.bin")
        try Data("abc".utf8).write(to: file)
        let sha3FileResult = try Checksums.sha3_256(of: file)
        XCTAssertEqual(sha3FileResult.digest, "3a985da74fe225b2045c172d6bd390bd855f086e3e9d525b46bfe24511431532")
        XCTAssertEqual(sha3FileResult.bytesRead, 3)
        let blakeFileResult = try Checksums.blake3(of: file)
        XCTAssertEqual(blakeFileResult.digest, "6437b3ac38465133ffb63b75273a8db548c558465d79db03fd359c6cd5bd9d85")
        XCTAssertEqual(blakeFileResult.bytesRead, 3)

        for (algorithm, ext, expected) in [
            (ChecksumAlgorithm.sha3_256, "sha3-256", "3a985da74fe225b2045c172d6bd390bd855f086e3e9d525b46bfe24511431532"),
            (ChecksumAlgorithm.sha3_512, "sha3-512", "b751850b1a57168a5693cd924b6b096e08f621827444f70d884f5d0240d2712e10e116e9192af3c91a7ec57647e3934057340b4cf408d5a56592f8274eec53f0"),
            (ChecksumAlgorithm.blake3, "blake3", "6437b3ac38465133ffb63b75273a8db548c558465d79db03fd359c6cd5bd9d85")
        ] {
            let checksum = directory.appendingPathComponent("sum.\(ext)")
            try FileChecksums.write([file], algorithm: algorithm, to: checksum, relativeTo: directory)
            let line = try String(contentsOf: checksum, encoding: .utf8)
            XCTAssertTrue(line.hasPrefix(expected + "  sample.bin\n"))
            let verification = try FileChecksums.verify(checksum)
            XCTAssertEqual(verification.entries.map(\.status), [.ok])
            XCTAssertTrue(verification.malformedLines.isEmpty)
        }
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

    func testSHA3StreamingAcrossRateBoundariesAndRandomChunks() {
        func hexDigest(_ hasher: inout SHA3) -> String {
            hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }

        let input = Data((0..<1_200).map { UInt8(truncatingIfNeeded: $0 * 31 + 17) })
        let cases: [(bits: Int, splits: [Int])] = [
            (256, [135, 136, 137, 271, 272, 273]),
            (512, [71, 72, 73])
        ]
        for (bits, splits) in cases {
            var oneShot = SHA3(bits: bits)
            oneShot.update(input)
            let expected = hexDigest(&oneShot)

            for split in splits {
                var streamed = SHA3(bits: bits)
                streamed.update(input.subdata(in: 0..<split))
                streamed.update(input.subdata(in: split..<input.count))
                XCTAssertEqual(hexDigest(&streamed), expected, "SHA3-\(bits) split at byte \(split)")
            }

            var randomChunked = SHA3(bits: bits)
            var offset = 0
            var seed: UInt64 = 0x9e3779b97f4a7c15
            while offset < input.count {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1
                let length = min(1 + Int(seed % 257), input.count - offset)
                randomChunked.update(input.subdata(in: offset..<(offset + length)))
                offset += length
            }
            XCTAssertEqual(hexDigest(&randomChunked), expected, "SHA3-\(bits) randomized chunk sizes")
        }
    }

    func testSHA3KnownVectorsAndStreamingBoundaries() throws {
        func digest(_ input: Data, bits: Int) -> String {
            var hasher = SHA3(bits: bits)
            hasher.update(input)
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }
        XCTAssertEqual(digest(Data(), bits: 256), "a7ffc6f8bf1ed76651c14756a061d662f580ff4de43b49fa82d80a4b80f8434a")
        XCTAssertEqual(digest(Data("abc".utf8), bits: 256), "3a985da74fe225b2045c172d6bd390bd855f086e3e9d525b46bfe24511431532")
        XCTAssertEqual(digest(Data(), bits: 512), "a69f73cca23a9ac5c8b567dc185a756e97c982164fe25859e0d1dcc1475c80a615b2123af1f5f94c11e3e9402c3ac558f500199d95b6d3e301758586281dcd26")
        XCTAssertEqual(digest(Data("abc".utf8), bits: 512), "b751850b1a57168a5693cd924b6b096e08f621827444f70d884f5d0240d2712e10e116e9192af3c91a7ec57647e3934057340b4cf408d5a56592f8274eec53f0")
        let message448 = Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)
        XCTAssertEqual(digest(message448, bits: 256), "41c0dba2a9d6240849100376a8235e2c82e1b9998a999e21db32dd97496d3376")
        XCTAssertEqual(digest(message448, bits: 512), "04a371e84ecfb5b8b77cb48610fca8182dd457ce6f326a0fd3d7ec2f1e91636dee691fbe0c985302ba1b0d8dc78c086346b533b49c030d99a27daf1139d6e75e")
        let message896 = Data("abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu".utf8)
        XCTAssertEqual(digest(message896, bits: 256), "916f6061fe879741ca6469b43971dfdb28b1a32dc36cb3254e812be27aad1d18")
        XCTAssertEqual(digest(message896, bits: 512), "afebb2ef542e6579c50cad06d2e578f9f8dd6881d7dc824d26360feebf18a4fa73e3261122948efcfd492e74e82e2189ed0fb440d187f382270cb455f21dd185")

        let long = Data(repeating: 0x61, count: 1_000_000)
        XCTAssertEqual(digest(long, bits: 256), "5c8875ae474a3634ba4fd55ec85bffd661f32aca75c6d699d0cdcb6c115891c1")
        XCTAssertEqual(digest(Data(repeating: 0x61, count: 56), bits: 256), "f6fe8de5c8f5014786f07e9f7b08130f920dd55e587d47021686b26cf2323deb")
        XCTAssertEqual(digest(Data(repeating: 0x61, count: 112), bits: 256), "25b135a86f4912961363e247a5d77f9dfaba85ae5d5e937e3aaec62054856e9e")
        XCTAssertEqual(digest(Data(repeating: 0x61, count: 56), bits: 512), "302d75b7947aa354a54872df954dc0dfe673cf60faedebdea7e9b22263a3bdf39e346a4f2868639836955396f186a67b02ec8e3365bdf59867070f81849c2c35")
        XCTAssertEqual(digest(Data(repeating: 0x61, count: 112), bits: 512), "fd2ea10c443c3c0c2e1d328cb554a56163d9e23df41fefdee09d28bf17f2caec3c485c9d47fa42973be8f95e830334eac622744ecaeff3e48195abae060d2ca5")
        XCTAssertEqual(digest(long, bits: 512), "3c3a876da14034ab60627c077bb98f7e120a2a5370212dffb3385a18d4f38859ed311d0a9d5141ce9cc5c66ee689b266a8aa18ace8282a0e0db596c90b0a7b87")
        var streamed = SHA3(bits: 256)
        for offset in stride(from: 0, to: long.count, by: 997) {
            streamed.update(long.subdata(in: offset..<min(offset + 997, long.count)))
        }
        XCTAssertEqual(streamed.finalize().map { String(format: "%02x", $0) }.joined(), digest(long, bits: 256))
    }

    func testBLAKE3OfficialHashVectorsAtChunkTreeBoundaries() {
        let vectors: [(Int, String)] = [
            (0, "af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262"),
            (1, "2d3adedff11b61f14c886e35afa036736dcd87a74d27b5c1510225d0f592e213"),
            (1023, "10108970eeda3eb932baac1428c7a2163b0e924c9a9e25b35bba72b28f70bd11"),
            (1024, "42214739f095a406f3fc83deb889744ac00df831c10daa55189b5d121c855af7"),
            (1025, "d00278ae47eb27b34faecf67b4fe263f82d5412916c1ffd97c8cb7fb814b8444"),
            (2048, "e776b6028c7cd22a4d0ba182a8bf62205d2ef576467e838ed6f2529b85fba24a"),
            (2049, "5f4d72f40d7a5f82b15ca2b2e44b1de3c2ef86c426c95c1af0b6879522563030"),
            (3072, "b98cb0ff3623be03326b373de6b9095218513e64f1ee2edd2525c7ad1e5cffd2"),
            (3073, "7124b49501012f81cc7f11ca069ec9226cecb8a2c850cfe644e327d22d3e1cd3"),
            (4096, "015094013f57a5277b59d8475c0501042c0b642e531b0a1c8f58d2163229e969"),
            (4097, "9b4052b38f1c5fc8b1f9ff7ac7b27cd242487b3d890d15c96a1c25b8aa0fb995"),
            (5120, "9cadc15fed8b5d854562b26a9536d9707cadeda9b143978f319ab34230535833"),
            (5121, "628bd2cb2004694adaab7bbd778a25df25c47b9d4155a55f8fbd79f2fe154cff"),
            (6144, "3e2e5b74e048f3add6d21faab3f83aa44d3b2278afb83b80b3c35164ebeca205"),
            (6145, "f1323a8631446cc50536a9f705ee5cb619424d46887f3c376c695b70e0f0507f"),
            (7168, "61da957ec2499a95d6b8023e2b0e604ec7f6b50e80a9678b89d2628e99ada77a"),
            (7169, "a003fc7a51754a9b3c7fae0367ab3d782dccf28855a03d435f8cfe74605e7817"),
            (8192, "aae792484c8efe4f19e2ca7d371d8c467ffb10748d8a5a1ae579948f718a2a63"),
            (8193, "bab6c09cb8ce8cf459261398d2e7aef35700bf488116ceb94a36d0f5f1b7bc3b"),
            (16384, "f875d6646de28985646f34ee13be9a576fd515f76b5b0a26bb324735041ddde4"),
            (31744, "62b6960e1a44bcc1eb1a611a8d6235b6b4b78f32e7abc4fb4c6cdcce94895c47"),
            (102400, "bc3e3d41a1146b069abffad3c0d44860cf664390afce4d9661f7902e7943e085")
        ]
        for (length, expected) in vectors {
            let input = Data((0..<length).map { UInt8($0 % 251) })
            var hasher = BLAKE3()
            hasher.update(input)
            XCTAssertEqual(hasher.finalize().map { String(format: "%02x", $0) }.joined(), expected, "Length: \(length)")
        }
    }

    private func temporaryFile(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: url)
        return url
    }
}
