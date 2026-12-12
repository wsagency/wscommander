import Darwin
import XCTest
@testable import WscommanderCore

final class ZipArchiveTests: XCTestCase {
    func testArchiveFormatDetectionUsesMagicBeforeExtension() {
        XCTAssertEqual(ArchiveFormat.detect(data: Data([0x50, 0x4b, 0x03, 0x04]), fileExtension: "7z"), .zip)
        XCTAssertEqual(ArchiveFormat.detect(data: Data([0x1f, 0x8b]), fileExtension: "zip"), .gzip)
        XCTAssertEqual(ArchiveFormat.detect(data: Data([0xfd, 0x37, 0x7a, 0x58, 0x5a, 0x00]), fileExtension: ""), .xz)
        XCTAssertEqual(ArchiveFormat.detect(data: Data([0x42, 0x5a, 0x68, 0x39]), fileExtension: ""), .bzip2)
        XCTAssertEqual(ArchiveFormat.detect(data: Data([0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c]), fileExtension: ""), .sevenZip)
        XCTAssertEqual(ArchiveFormat.detect(data: Data(), fileExtension: "tbz2"), .tarBzip2)
        XCTAssertEqual(ArchiveFormat.detect(data: Data([0x1f, 0x8b]), fileExtension: "tgz"), .tarGzip)
        XCTAssertEqual(ArchiveFormat.detect(data: Data([0xfd, 0x37, 0x7a, 0x58, 0x5a, 0x00]), fileExtension: "txz"), .tarXZ)
        XCTAssertNil(ArchiveFormat.detect(data: Data(), fileExtension: "unknown"))
    }
    func testExtendedArchiveMagicCoversBsdtarReadFormats() {
        XCTAssertEqual(ArchiveFormat.detect(data: Data([0x52, 0x61, 0x72, 0x21, 0x1a, 0x07, 0x00]), fileExtension: ""), .rar)
        XCTAssertEqual(ArchiveFormat.detect(data: Data([0x52, 0x61, 0x72, 0x21, 0x1a, 0x07, 0x01, 0x00]), fileExtension: ""), .rar5)
        XCTAssertEqual(ArchiveFormat.detect(data: Data("MSCF".utf8), fileExtension: ""), .cab)
        XCTAssertEqual(ArchiveFormat.detect(data: Data("xar!".utf8), fileExtension: ""), .xar)
        XCTAssertEqual(ArchiveFormat.detect(data: Data("!<arch>\n".utf8), fileExtension: ""), .ar)
        XCTAssertEqual(ArchiveFormat.detect(data: Data([0, 0, 0x2d, 0x6c, 0x68, 0x30, 0x2d]), fileExtension: ""), .lzh)
        var iso = Data(repeating: 0, count: 0x8006)
        iso.replaceSubrange(0x8001..<0x8006, with: Data("CD001".utf8))
        XCTAssertEqual(ArchiveFormat.detect(data: iso, fileExtension: ""), .iso9660)
    }
    func testBsdtarReaderRoutesAllExtendedFormatsThroughRuntimeProbe() {
        let formats: [ArchiveFormat] = [
            .sevenZip, .rar, .rar5, .iso9660, .cab, .lzh, .xar, .cpio, .ar,
            .tarGzip, .tarXZ, .tarBzip2
        ]
        for format in formats {
            XCTAssertTrue(BsdtarArchiveReader.isProcessBacked(format), "\(format) must be probed by the runtime reader")
        }
        for format in [ArchiveFormat.zip, .tar, .gzip, .xz, .bzip2] {
            XCTAssertFalse(BsdtarArchiveReader.isProcessBacked(format), "\(format) uses its in-process or stream reader")
        }
    }
    func testBsdtarProbesWritableFormatsAtRuntime() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("probe.txt")
        try Data("capability probe payload".utf8).write(to: source)

        let writable = BsdtarCapabilityProbe.writableFormats
        XCTAssertTrue(writable.isSuperset(of: [.zip, .tar]))
        for format in [ArchiveFormat.tarGzip, .tarXZ, .tarBzip2, .sevenZip] {
            let output = root.appendingPathComponent("probe.\(format.filenameExtension)")
            if writable.contains(format) {
                _ = try BsdtarArchiveWriter.create(
                    from: [source], at: output,
                    options: ArchivePackOptions(format: format), progress: nil
                )
                if format == .sevenZip {
                    let reader = try BsdtarArchiveReader(url: output, format: format)
                    XCTAssertTrue(reader.entries.contains { URL(fileURLWithPath: $0.path).lastPathComponent == "probe.txt" })
                }
            } else {
                XCTAssertThrowsError(try BsdtarArchiveWriter.create(
                    from: [source], at: output,
                    options: ArchivePackOptions(format: format), progress: nil
                ))
            }
        }
    }
    func testSevenZipArchiveListsAndExtractsSelectedAndAllEntries() throws {
        let (root, source) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let nested = source.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        let selectedBytes = Data("selected 7z payload".utf8)
        let untouchedBytes = Data("untouched 7z payload".utf8)
        try selectedBytes.write(to: source.appendingPathComponent("selected.txt"))
        try untouchedBytes.write(to: nested.appendingPathComponent("untouched.txt"))
        let archiveURL = root.appendingPathComponent("fixture.7z")
        _ = try BsdtarArchiveWriter.create(
            from: [source], at: archiveURL, options: ArchivePackOptions(format: .sevenZip)
        )

        let reader = try BsdtarArchiveReader(url: archiveURL, format: .sevenZip)
        let selected = try XCTUnwrap(reader.entries.first { $0.path == "source/selected.txt" })
        XCTAssertTrue(reader.entries.contains { $0.path == "source/nested/untouched.txt" })

        let selectedDestination = root.appendingPathComponent("selected-out", isDirectory: true)
        _ = try reader.extract([selected], to: selectedDestination, conflict: .fail, progress: nil)
        XCTAssertEqual(try Data(contentsOf: selectedDestination.appendingPathComponent("source/selected.txt")),
                       selectedBytes)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: selectedDestination.appendingPathComponent("source/nested/untouched.txt").path
        ))

        let allDestination = root.appendingPathComponent("all-out", isDirectory: true)
        _ = try reader.extract(nil, to: allDestination, conflict: .fail, progress: nil)
        XCTAssertEqual(try Data(contentsOf: allDestination.appendingPathComponent("source/selected.txt")),
                       selectedBytes)
        XCTAssertEqual(try Data(contentsOf: allDestination.appendingPathComponent("source/nested/untouched.txt")),
                       untouchedBytes)
    }


    func testBsdtarReadsCompressedTarFormatsAvailableOnHost() throws {
        let (root, source) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let payload = Data("compressed TAR payload".utf8)
        try payload.write(to: source.appendingPathComponent("payload.txt"))

        for (format, archiveName, compressionFlag) in [
            (ArchiveFormat.tarXZ, "fixture.tar.xz", "-cJf"),
            (.tarBzip2, "fixture.tar.bz2", "-cjf")
        ] {
            let archiveURL = root.appendingPathComponent(archiveName)
            do {
                _ = try ProcessGroupRunner.run(
                    executable: "/usr/bin/tar",
                    arguments: [compressionFlag, archiveURL.path, "--disable-copyfile", "-C", root.path, "source"]
                )
            } catch {
                throw XCTSkip("The host /usr/bin/tar cannot create \(format.rawValue): \(error.localizedDescription)")
            }
            let detected = try XCTUnwrap(ArchiveFormat.detect(at: archiveURL))
            XCTAssertEqual(detected, format)
            let reader = try BsdtarArchiveReader(url: archiveURL, format: detected)
            XCTAssertTrue(reader.entries.contains { $0.path == "source/payload.txt" })
            let destination = root.appendingPathComponent("unpacked-\(format.rawValue)", isDirectory: true)
            _ = try reader.extract(nil, to: destination, conflict: .fail, progress: nil)
            XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("source/payload.txt")), payload)
        }
    }
    func testZipRewriteRawCopiesUnchangedCompressedDataAndChangesEntries() throws {
        let (root, source) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let keep = source.appendingPathComponent("keep.bin")
        let removed = source.appendingPathComponent("remove.txt")
        let added = root.appendingPathComponent("added.txt")
        let keepBytes = Data((0..<120_000).map { UInt8($0 % 239) })
        try keepBytes.write(to: keep)
        try Data("remove me".utf8).write(to: removed)
        try Data("add me".utf8).write(to: added)
        let originalURL = root.appendingPathComponent("original.zip")
        _ = try ZipArchiveWriter.create(from: [source], at: originalURL, method: .deflate)
        let original = try ZipArchive(url: originalURL)
        let originalEntry = try XCTUnwrap(original.entries.first { $0.path == "source/keep.bin" })

        let stagedURL = root.appendingPathComponent("staged.zip")
        let plan = ArchiveMutationPlan(
            additions: [ArchiveAddition(source: added, path: "source/added.txt",
                                        includeSubdirectories: true, excludedPaths: [])],
            removals: ["source/remove.txt"]
        )
        _ = try ZipArchiveWriter.rewrite(archiveURL: originalURL, at: stagedURL, plan: plan, progress: nil)

        let rewritten = try ZipArchive(url: stagedURL)
        XCTAssertEqual(Set(rewritten.entries.map(\.path)), ["source/", "source/keep.bin", "source/added.txt"])
        let rewrittenEntry = try XCTUnwrap(rewritten.entries.first { $0.path == "source/keep.bin" })
        XCTAssertEqual(try compressedPayload(in: originalURL, entry: originalEntry),
                       try compressedPayload(in: stagedURL, entry: rewrittenEntry))
    }

    private func compressedPayload(in archiveURL: URL, entry: ZipEntry) throws -> Data {
        let archive = try Data(contentsOf: archiveURL)
        let offset = Int(entry.localOffset)
        let localSignature = (
            UInt32(archive[offset]) | UInt32(archive[offset + 1]) << 8 |
            UInt32(archive[offset + 2]) << 16 | UInt32(archive[offset + 3]) << 24
        )
        XCTAssertEqual(localSignature, 0x04034b50)
        let nameLength = Int(UInt16(archive[offset + 26]) | UInt16(archive[offset + 27]) << 8)
        let extraLength = Int(UInt16(archive[offset + 28]) | UInt16(archive[offset + 29]) << 8)
        let dataOffset = offset + 30 + nameLength + extraLength
        return archive.subdata(in: dataOffset..<(dataOffset + Int(entry.compressedSize)))
    }



    func testNativeTarReaderIndexesAndExtractsPlainArchive() throws {
        let (root, source) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let nested = source.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let payload = Data(repeating: 0x5a, count: 310_000)
        try payload.write(to: nested.appendingPathComponent("data.bin"))
        let archiveURL = root.appendingPathComponent("fixture.tar")
        try run("/usr/bin/tar", ["--disable-copyfile", "-cf", archiveURL.path, "-C", root.path, "source"])

        let archive = try TarArchive(url: archiveURL)
        XCTAssertTrue(archive.entries.contains { $0.path == "source/nested/data.bin" && $0.size == UInt64(payload.count) })
        XCTAssertEqual(archive.children(of: "source").map(\.path), ["source/nested/"])
        let destination = root.appendingPathComponent("unpacked", isDirectory: true)
        _ = try archive.extract(nil, to: destination, conflict: .fail, progress: nil)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("source/nested/data.bin")), payload)
    }
    func testTarListingIndexesLargeSparseEntryWithoutReadingItsPayload() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let archiveURL = root.appendingPathComponent("sparse.tar")
        let payloadSize: UInt64 = 1 << 30
        var header = Data(repeating: 0, count: 512)
        header.replaceSubrange(0..<16, with: Data("large-sparse.bin".utf8))
        func putOctal(_ value: UInt64, offset: Int, length: Int) {
            let text = String(format: "%0*llo", length - 1, value)
            header.replaceSubrange(offset..<(offset + length - 1), with: Data(text.utf8.suffix(length - 1)))
            header[offset + length - 1] = 0
        }
        putOctal(0o644, offset: 100, length: 8)
        putOctal(0, offset: 108, length: 8)
        putOctal(0, offset: 116, length: 8)
        putOctal(payloadSize, offset: 124, length: 12)
        putOctal(0, offset: 136, length: 12)
        for index in 148..<156 { header[index] = 32 }
        header[156] = 48
        header.replaceSubrange(257..<263, with: Data([117, 115, 116, 97, 114, 0]))
        header.replaceSubrange(263..<265, with: Data("00".utf8))
        let checksum = header.reduce(UInt64(0)) { $0 + UInt64($1) }
        header.replaceSubrange(148..<154, with: Data(String(format: "%06o", checksum).utf8))
        header[154] = 0
        header[155] = 32
        FileManager.default.createFile(atPath: archiveURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: archiveURL)
        try handle.write(contentsOf: header)
        try handle.truncate(atOffset: 512 + payloadSize + 1024)
        try handle.close()

        let listing = try TarArchive(url: archiveURL)
        XCTAssertEqual(listing.entries.count, 1)
        XCTAssertEqual(listing.entries[0].path, "large-sparse.bin")
        XCTAssertEqual(listing.entries[0].size, payloadSize)
    }

    func testTarRewriteStreamCopiesUnchangedPayloadAndAppliesMutations() throws {
        let (root, source) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let keep = source.appendingPathComponent("keep.txt")
        let removed = source.appendingPathComponent("remove.txt")
        let added = root.appendingPathComponent("added.txt")
        let keepBytes = Data((0..<120_000).map { UInt8($0 % 241) })
        try keepBytes.write(to: keep)
        try Data("remove".utf8).write(to: removed)
        try Data("added".utf8).write(to: added)
        let originalURL = root.appendingPathComponent("original.tar")
        _ = try TarArchiveWriter.create(from: [source], at: originalURL,
                                        options: ArchivePackOptions(format: .tar))
        let original = try TarArchive(url: originalURL)
        let originalEntry = try XCTUnwrap(original.entries.first { $0.path == "source/keep.txt" })

        let stagedURL = root.appendingPathComponent("staged.tar")
        var plan = ArchiveMutationPlan()
        plan.additions = [ArchiveAddition(source: added, path: "source/added.txt",
                                          includeSubdirectories: true, excludedPaths: [])]
        plan.removals = ["source/remove.txt"]
        plan.renames = ["source/keep.txt": "source/renamed.txt"]
        plan.directories = ["source/empty"]
        _ = try TarArchiveWriter.rewrite(archiveURL: originalURL, at: stagedURL, plan: plan, progress: nil)

        let rewritten = try TarArchive(url: stagedURL)
        XCTAssertEqual(Set(rewritten.entries.map(\.path)),
                       ["source/", "source/renamed.txt", "source/added.txt", "source/empty/"])
        let rewrittenEntry = try XCTUnwrap(rewritten.entries.first { $0.path == "source/renamed.txt" })
        let originalBytes = try Data(contentsOf: originalURL)
            .subdata(in: Int(originalEntry.dataOffset)..<Int(originalEntry.dataOffset + originalEntry.size))
        let rewrittenBytes = try Data(contentsOf: stagedURL)
            .subdata(in: Int(rewrittenEntry.dataOffset)..<Int(rewrittenEntry.dataOffset + rewrittenEntry.size))
        XCTAssertEqual(originalBytes, rewrittenBytes)
    }

    func testNativeTarWriterInteroperatesWithSystemTar() throws {
        let (root, source) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let nested = source.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let payload = Data(String(repeating: "tar writer ", count: 10_000).utf8)
        try payload.write(to: nested.appendingPathComponent("payload.txt"))
        let archiveURL = root.appendingPathComponent("created.tar")
        _ = try TarArchiveWriter.create(from: [source], at: archiveURL, options: ArchivePackOptions(format: .tar))

        try run("/usr/bin/tar", ["-tf", archiveURL.path])
        let archive = try TarArchive(url: archiveURL)
        XCTAssertTrue(archive.entries.contains { $0.path == "source/nested/payload.txt" })
        let extracted = root.appendingPathComponent("system-extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: extracted, withIntermediateDirectories: false)
        try run("/usr/bin/tar", ["-xf", archiveURL.path, "-C", extracted.path])
        XCTAssertEqual(try Data(contentsOf: extracted.appendingPathComponent("source/nested/payload.txt")), payload)
    }

    func testBsdtarMtreeReaderListsAndExtractsCPIOWithEncodedNames() throws {
        let (root, source) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let names = ["with space café.txt", "literal*.txt", "question?.txt", "bracket[one].txt", "-leading.txt"]
        for (index, name) in names.enumerated() {
            try Data("payload-\(index)".utf8).write(to: source.appendingPathComponent(name))
        }
        let archiveURL = root.appendingPathComponent("fixture.cpio")
        do {
            _ = try ProcessGroupRunner.run(executable: "/usr/bin/tar",
                                       arguments: ["-cf", archiveURL.path, "--format=cpio",
                                                   "--disable-copyfile", "-C", root.path, "source"])
        } catch {
            throw XCTSkip("The host /usr/bin/tar cannot generate a CPIO fixture: \(error.localizedDescription)")
        }

        let format = try XCTUnwrap(ArchiveFormat.detect(at: archiveURL))
        XCTAssertEqual(format, .cpio)
        let archive = try BsdtarArchiveReader(url: archiveURL, format: format)
        XCTAssertTrue(names.allSatisfy { name in archive.entries.contains { $0.path == "source/\(name)" } })
        let destination = root.appendingPathComponent("staged", isDirectory: true)
        _ = try archive.extract(nil, to: destination, conflict: .fail, progress: nil)
        for (index, name) in names.enumerated() {
            XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("source").appendingPathComponent(name)),
                           Data("payload-\(index)".utf8))
        }
        let existingStage = root.appendingPathComponent("existing-stage", isDirectory: true)
        try FileManager.default.createDirectory(at: existingStage, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let marker = existingStage.appendingPathComponent("marker.txt")
        try Data("keep".utf8).write(to: marker)
        XCTAssertThrowsError(try archive.extract(nil, to: existingStage, conflict: .replace, progress: nil))
        XCTAssertEqual(try Data(contentsOf: marker), Data("keep".utf8))
    }
    func testBsdtarReadsARArchive() throws {
        let (root, source) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let payload = Data("AR reader payload".utf8)
        let input = source.appendingPathComponent("ar-payload.txt")
        try payload.write(to: input)
        let archiveURL = root.appendingPathComponent("fixture.ar")
        do {
            // Skip ranlib because it can discard the non-Mach-O text payload.
            _ = try ProcessGroupRunner.run(executable: "/usr/bin/ar",
                                           arguments: ["-crS", archiveURL.path, input.path])
        } catch {
            throw XCTSkip("The host ar tool cannot generate an AR fixture: \(error.localizedDescription)")
        }
        let format = try XCTUnwrap(ArchiveFormat.detect(at: archiveURL))
        XCTAssertEqual(format, .ar)
        let archive = try BsdtarArchiveReader(url: archiveURL, format: format)
        let entry = try XCTUnwrap(archive.entries.first { URL(fileURLWithPath: $0.path).lastPathComponent == input.lastPathComponent })
        let destination = root.appendingPathComponent("ar-staged", isDirectory: true)
        _ = try archive.extract([entry], to: destination, conflict: .fail, progress: nil)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent(entry.path)), payload)
    }
    func testBsdtarReadsAndExtractsXARFixture() throws {
        let (root, source) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let payload = Data("XAR fixture payload".utf8)
        try payload.write(to: source.appendingPathComponent("payload.txt"))
        let archiveURL = root.appendingPathComponent("fixture.xar")
        do {
            _ = try ProcessGroupRunner.run(
                executable: "/usr/bin/tar",
                arguments: ["-cf", archiveURL.path, "--format=xar", "--disable-copyfile", "-C", root.path, "source"]
            )
        } catch {
            throw XCTSkip("The host /usr/bin/tar cannot create XAR fixtures: \(error.localizedDescription)")
        }
        let format = try XCTUnwrap(ArchiveFormat.detect(at: archiveURL))
        XCTAssertEqual(format, .xar)
        let archive = try BsdtarArchiveReader(url: archiveURL, format: format)
        let entry = try XCTUnwrap(archive.entries.first { $0.path == "source/payload.txt" })
        let destination = root.appendingPathComponent("xar-staged", isDirectory: true)
        _ = try archive.extract([entry], to: destination, conflict: .fail, progress: nil)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent(entry.path)), payload)
    }

    func testBsdtarReadsAndExtractsISO9660Fixture() throws {
        let (root, source) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let payload = Data("ISO9660 fixture payload".utf8)
        try payload.write(to: source.appendingPathComponent("payload.txt"))
        let archiveURL = root.appendingPathComponent("fixture.iso")
        do {
            _ = try ProcessGroupRunner.run(
                executable: "/usr/bin/hdiutil",
                arguments: ["makehybrid", "-iso", "-joliet", "-o", archiveURL.path, source.path]
            )
        } catch {
            throw XCTSkip("hdiutil makehybrid could not create an ISO9660 fixture: \(error.localizedDescription)")
        }
        let format = try XCTUnwrap(ArchiveFormat.detect(at: archiveURL))
        XCTAssertEqual(format, .iso9660)
        let archive = try BsdtarArchiveReader(url: archiveURL, format: format)
        let entry = try XCTUnwrap(archive.entries.first { $0.path.lowercased().hasSuffix("payload.txt") })
        let destination = root.appendingPathComponent("iso-staged", isDirectory: true)
        _ = try archive.extract([entry], to: destination, conflict: .fail, progress: nil)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent(entry.path)), payload)
    }
    func testBsdtarKeepsLatin1TarNameVisibleAndExtractAllWorks() async throws {
        let (root, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let archiveURL = root.appendingPathComponent("latin1.tar")
        let memberName = [UInt8](arrayLiteral: 0x63, 0x61, 0x66, 0xe9, 0x2e, 0x74, 0x78, 0x74)
        let payload = Data("raw Latin-1 member bytes".utf8)
        try writeRawUstarArchive(at: archiveURL, name: memberName, payload: payload)

        let reader = try BsdtarArchiveReader(url: archiveURL, format: .tar)
        let entry = try XCTUnwrap(reader.entries.first)
        XCTAssertEqual(entry.path, "café.txt")
        XCTAssertTrue(entry.isLatin1FallbackName)
        XCTAssertFalse(entry.isIndividuallyExtractable)
        let listing = try await ArchivePaneLocationProvider().list(
            .archive(archiveURL: archiveURL, innerPath: "")
        )
        XCTAssertEqual(listing.entries.map(\.name), ["café.txt"])
        XCTAssertEqual(
            listing.entries.first?.attributes,
            "Latin-1 fallback; individual extraction unavailable"
        )
        let individualDestination = root.appendingPathComponent("individual-staged", isDirectory: true)
        XCTAssertThrowsError(
            try reader.extract([entry], to: individualDestination, conflict: .fail, progress: nil)
        ) { error in
            guard case ArchiveError.unsupportedEntry(let message) = error else {
                return XCTFail("Expected an explicit non-UTF-8 extraction error, got \(error)")
            }
            XCTAssertTrue(message.contains("Extract the whole archive"))
        }
        let destination = root.appendingPathComponent("all-staged", isDirectory: true)
        _ = try reader.extract(nil, to: destination, conflict: .fail, progress: nil)
        let extractedNames = try FileManager.default.contentsOfDirectory(atPath: destination.path)
        XCTAssertEqual(extractedNames.count, 1)
        XCTAssertEqual(
            try Data(contentsOf: destination.appendingPathComponent(try XCTUnwrap(extractedNames.first))),
            payload
        )
    }

    func testBsdtarCreatesEscapingSymlinkWithoutWritingOutsideStage() throws {
        let (root, source) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("preserved".utf8).write(to: outside.appendingPathComponent("marker.txt"))
        try FileManager.default.createSymbolicLink(at: source.appendingPathComponent("escape"),
                                                   withDestinationURL: outside)
        let archiveURL = root.appendingPathComponent("links.cpio")
        try run("/usr/bin/tar", ["--disable-copyfile", "-cf", archiveURL.path, "--format=cpio",
                                 "-C", root.path, "source"])
        let reader = try BsdtarArchiveReader(url: archiveURL, format: .cpio)
        let destination = root.appendingPathComponent("staged-links", isDirectory: true)
        _ = try reader.extract(nil, to: destination, conflict: .fail, progress: nil)

        let link = destination.appendingPathComponent("source/escape")
        let values = try link.resourceValues(forKeys: [.isSymbolicLinkKey])
        XCTAssertEqual(values.isSymbolicLink, true)
        XCTAssertEqual(try Data(contentsOf: outside.appendingPathComponent("marker.txt")), Data("preserved".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent("pwned").path))
    }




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

    private func writeRawUstarArchive(at url: URL, name: [UInt8], payload: Data) throws {
        precondition(name.count < 100)
        var header = Data(repeating: 0, count: 512)
        header.replaceSubrange(0..<name.count, with: Data(name))
        func putOctal(_ value: UInt64, offset: Int, length: Int) {
            let text = String(format: "%0*llo", length - 1, value)
            header.replaceSubrange(offset..<(offset + length - 1), with: Data(text.utf8.suffix(length - 1)))
            header[offset + length - 1] = 0
        }
        putOctal(0o644, offset: 100, length: 8)
        putOctal(0, offset: 108, length: 8)
        putOctal(0, offset: 116, length: 8)
        putOctal(UInt64(payload.count), offset: 124, length: 12)
        putOctal(0, offset: 136, length: 12)
        for index in 148..<156 { header[index] = 32 }
        header[156] = 48
        header.replaceSubrange(257..<263, with: Data([117, 115, 116, 97, 114, 0]))
        header.replaceSubrange(263..<265, with: Data("00".utf8))
        let checksum = header.reduce(UInt64(0)) { $0 + UInt64($1) }
        header.replaceSubrange(148..<154, with: Data(String(format: "%06o", checksum).utf8))
        header[154] = 0
        header[155] = 32
        var archive = header
        archive.append(payload)
        let padding = (512 - payload.count % 512) % 512
        archive.append(Data(repeating: 0, count: padding + 1024))
        try archive.write(to: url)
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
