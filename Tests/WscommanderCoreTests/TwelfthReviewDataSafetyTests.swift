import Darwin
import Foundation
import XCTest
@testable import WscommanderCore

/// The reviewed cases of the data-safety half of the twelfth review (QA-B, of e2cec93):
/// decompression without a limit, a descriptor that leaked when a tool could not be started, a
/// staged SFTP upload that was published after a comparison by reading it back, and the dates
/// of TAR entries. What each test did before its fix is said at the test.
final class TwelfthReviewDataSafetyTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: "/tmp/wsc-r12b-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDown() {
        guard root.path.hasPrefix("/tmp/wsc-r12b-") else { return }
        try? FileManager.default.removeItem(at: root)
    }

    private static let mebibyte = 1024 * 1024

    private func run(_ executable: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "\(executable) \(arguments)")
    }

    private func names(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    private func reason(_ outcome: PaneOperationOutcome?) -> String {
        if case .failed(let reason)? = outcome { return reason }
        return ""
    }

    // MARK: Raw TAR headers

    /// One 512-byte header. `time` fills the twelve bytes of the modification time as given.
    private static func header(name: String, size: UInt64, type: UInt8 = 48, time: [UInt8] = Array("00000000000\0".utf8)) -> Data {
        precondition(name.utf8.count < 100 && time.count == 12)
        var header = Data(repeating: 0, count: 512)
        header.replaceSubrange(0..<name.utf8.count, with: Data(name.utf8))
        func putOctal(_ value: UInt64, offset: Int, length: Int) {
            header.replaceSubrange(offset..<(offset + length - 1), with: Data(String(format: "%0*llo", length - 1, value).utf8.suffix(length - 1)))
        }
        putOctal(0o644, offset: 100, length: 8)
        putOctal(0, offset: 108, length: 8)
        putOctal(0, offset: 116, length: 8)
        putOctal(size, offset: 124, length: 12)
        header.replaceSubrange(136..<148, with: Data(time))
        for index in 148..<156 { header[index] = 32 }
        header[156] = type
        header.replaceSubrange(257..<265, with: Data("ustar\u{0}00".utf8))
        let checksum = header.reduce(UInt64(0)) { $0 + UInt64($1) }
        header.replaceSubrange(148..<154, with: Data(String(format: "%06o", checksum).utf8))
        header[154] = 0
        header[155] = 32
        return header
    }

    private static func padded(_ data: Data) -> Data { data + Data(repeating: 0, count: (512 - data.count % 512) % 512) }

    /// One PAX record: its own length in decimal, a space, `key=value`, a newline.
    private static func paxRecord(_ key: String, _ value: String) -> Data {
        let body = " \(key)=\(value)\n"
        var length = body.utf8.count + 1
        while String(length).utf8.count + body.utf8.count != length { length = String(length).utf8.count + body.utf8.count }
        return Data("\(length)\(body)".utf8)
    }

    private func archive(_ name: String, _ blocks: [Data]) throws -> URL {
        let url = root.appendingPathComponent(name)
        try (blocks.reduce(Data(), +) + Data(repeating: 0, count: 1024)).write(to: url)
        return url
    }

    private func modified(_ url: URL) -> Double {
        var info = stat()
        return lstat(url.path, &info) == 0 ? Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000 : -1
    }

    // MARK: Finding 4. The date of a TAR entry

    /// The time of 2023-11-14 22:13:20 UTC.
    private static let stamp: UInt64 = 1_700_000_000

    /// A POSIX ustar header gives the modification time as octal digits. The reader turned
    /// the number into a `Double` with `.map(Double.init)`, which the compiler resolved to
    /// `Double(bitPattern:)`: every entry without a PAX `mtime` got a time within a fraction of
    /// a second of 1970, in the pane and on the extracted file. Before the fix the first
    /// assertion failed with 8.4e-315 in place of 1700000000.
    func testFinding4AUstarHeaderTimeIsReadAsOctalSeconds() throws {
        let octal = Array(String(format: "%011llo", Self.stamp).utf8) + [0]
        let url = try archive("ustar.tar", [Self.header(name: "a.txt", size: 3, time: octal), Self.padded(Data("abc".utf8))])
        let archive = try TarArchive(url: url)
        XCTAssertEqual(archive.entries.first?.modificationDate?.timeIntervalSince1970, Double(Self.stamp))

        let destination = root.appendingPathComponent("ustar-out", isDirectory: true)
        _ = try archive.extract(nil, to: destination, conflict: .fail, progress: nil)
        XCTAssertEqual(modified(destination.appendingPathComponent("a.txt")), Double(Self.stamp), "the extracted file has another date")
        // A field that ends in a space, as old tar implementations write it.
        let spaced = try self.archive("spaced.tar", [Self.header(name: "a.txt", size: 0, time: Array(String(format: "%011llo", Self.stamp).utf8) + [32])])
        XCTAssertEqual(try TarArchive(url: spaced).entries.first?.modificationDate?.timeIntervalSince1970, Double(Self.stamp))
    }

    /// GNU tar writes a time that does not fit eleven octal digits, or is before 1970, as a
    /// big-endian binary number with the high bit of the first byte set. Before the fix such
    /// an entry had no date at all.
    func testFinding4AGNUBase256HeaderTimeIsRead() throws {
        func base256(_ value: Int64) -> [UInt8] {
            let low = withUnsafeBytes(of: UInt64(bitPattern: value).bigEndian) { Array($0) }
            return [value < 0 ? 0xff : 0x80] + [UInt8](repeating: value < 0 ? 0xff : 0, count: 3) + low
        }
        for value in [Int64(Self.stamp), 8_589_934_592, -86_400] {
            let url = try archive("gnu-\(value).tar", [Self.header(name: "a.txt", size: 0, time: base256(value))])
            XCTAssertEqual(try TarArchive(url: url).entries.first?.modificationDate?.timeIntervalSince1970, Double(value), "\(value)")
        }
        // Neither digits nor a number of that form: the entry is listed without a date.
        let garbage = try archive("garbage.tar", [Self.header(name: "a.txt", size: 0, time: [0xc0] + [UInt8](repeating: 0x41, count: 11))])
        XCTAssertNil(try TarArchive(url: garbage).entries.first?.modificationDate)
    }

    /// A PAX `mtime` record comes before the header's field, with its fraction. A value that
    /// is not a time (`nan`, `1e300`) gives no date; before the fix extracting such an entry
    /// stopped the process, because the value was converted to an integer.
    func testFinding4APAXTimeOverridesTheHeaderTime() throws {
        let octal = Array(String(format: "%011llo", Self.stamp).utf8) + [0]
        let record = Self.paxRecord("mtime", "1600000000.5")
        let url = try archive("pax.tar", [Self.header(name: "PaxHeader", size: UInt64(record.count), type: 120), Self.padded(record),
                                          Self.header(name: "a.txt", size: 3, time: octal), Self.padded(Data("abc".utf8)),
                                          Self.header(name: "b.txt", size: 0, time: octal)])
        let archive = try TarArchive(url: url)
        XCTAssertEqual(archive.entries.map { $0.modificationDate?.timeIntervalSince1970 }, [1_600_000_000.5, Double(Self.stamp)],
                       "the record applies to the entry that follows it, and to no other")
        let destination = root.appendingPathComponent("pax-out", isDirectory: true)
        _ = try archive.extract(nil, to: destination, conflict: .fail, progress: nil)
        XCTAssertEqual(modified(destination.appendingPathComponent("a.txt")), 1_600_000_000.5, accuracy: 0.001)

        for value in ["nan", "inf", "1e300"] {
            let record = Self.paxRecord("mtime", value)
            let url = try self.archive("pax-\(value).tar", [Self.header(name: "PaxHeader", size: UInt64(record.count), type: 120), Self.padded(record),
                                                           Self.header(name: "a.txt", size: 0, time: octal)])
            let archive = try TarArchive(url: url)
            XCTAssertNil(archive.entries.first?.modificationDate, value)
            _ = try archive.extract(nil, to: root.appendingPathComponent("pax-out-\(value)", isDirectory: true), conflict: .fail, progress: nil)
        }
    }

    // MARK: Finding 1. TAR records that are read into memory have a limit

    /// A GNU long-name record and a PAX header are read into memory whole, as long as their
    /// header says. Before the fix a record of any length was read: these archives were
    /// indexed, with two and nine mebibytes allocated for one name and one header.
    func testFinding1ALongNameOrPAXRecordBeyondItsLimitIsRefused() throws {
        let name = try archive("longname.tar", [Self.header(name: "././@LongLink", size: 2 * 1024 * 1024, type: 76),
                                                Data(repeating: 0x61, count: 2 * 1024 * 1024),
                                                Self.header(name: "a.txt", size: 0)])
        XCTAssertThrowsError(try TarArchive(url: name)) { XCTAssertTrue("\($0)".contains("long name record is too large"), "\($0)") }

        let pax = try archive("pax.tar", [Self.header(name: "PaxHeader", size: 9 * 1024 * 1024, type: 120),
                                          Data(repeating: 0x20, count: 9 * 1024 * 1024),
                                          Self.header(name: "a.txt", size: 0)])
        XCTAssertThrowsError(try TarArchive(url: pax)) { XCTAssertTrue("\($0)".contains("pax header is too large"), "\($0)") }

        // Within the limits both are read as before: a name of 300 bytes, and a PAX path.
        let long = String(repeating: "n", count: 300)
        let record = Self.paxRecord("path", "from-pax.txt")
        let fine = try archive("fine.tar", [Self.header(name: "././@LongLink", size: UInt64(long.utf8.count + 1), type: 76),
                                            Self.padded(Data(long.utf8) + Data([0])),
                                            Self.header(name: "short", size: 0),
                                            Self.header(name: "PaxHeader", size: UInt64(record.count), type: 120), Self.padded(record),
                                            Self.header(name: "header-name", size: 0)])
        XCTAssertEqual(try TarArchive(url: fine).entries.map(\.path), [long, "from-pax.txt"])
    }

    /// A PAX `size` record gives the length of the entry's data in the archive. The reader
    /// took the entry's size from it and found the next header by the header's own field, so
    /// entries could share the same bytes: this archive of 1 MiB listed fifty entries of 1 MiB
    /// each and extracted to fifty times its size. The next header now follows the data.
    func testFinding1EntriesWithAPAXSizeDoNotShareTheirData() throws {
        let size = UInt64(Self.mebibyte)
        let record = Self.paxRecord("size", String(size))
        var blocks: [Data] = []
        for index in 0..<50 {
            blocks += [Self.header(name: "PaxHeader", size: UInt64(record.count), type: 120), Self.padded(record),
                       Self.header(name: "bomb-\(index)", size: 0)]
        }
        blocks.append(Data(repeating: 0, count: Self.mebibyte))
        let overlapping = try archive("overlap.tar", blocks)
        do {
            let archive = try TarArchive(url: overlapping)
            let listed = archive.entries.reduce(UInt64(0)) { $0 + $1.size }
            let stored = UInt64(try Data(contentsOf: overlapping).count)
            XCTAssertLessThanOrEqual(listed, stored, "the archive lists \(listed) bytes of entries in \(stored) bytes")
        } catch {
            // Read as PAX says, the first entry's data runs into the headers that follow it.
        }

        // An entry whose length is given only by PAX is read with that length.
        let payload = Data(repeating: 0x42, count: 700)
        let sized = Self.paxRecord("size", "700")
        let honest = try archive("sized.tar", [Self.header(name: "PaxHeader", size: UInt64(sized.count), type: 120), Self.padded(sized),
                                               Self.header(name: "a.bin", size: 0), Self.padded(payload),
                                               Self.header(name: "b.txt", size: 0)])
        let archive = try TarArchive(url: honest)
        XCTAssertEqual(archive.entries.map(\.path), ["a.bin", "b.txt"])
        let destination = root.appendingPathComponent("sized-out", isDirectory: true)
        _ = try archive.extract(nil, to: destination, conflict: .fail, progress: nil)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("a.bin")), payload)
    }

    // MARK: Finding 1. Decompression is held to a budget

    /// A TAR with one entry of `mebibytes` of zeros, compressed by bsdtar with `flag`.
    private func zeros(_ name: String, flag: String, mebibytes: Int) throws -> URL {
        let packed = root.appendingPathComponent("packed-\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: packed, withIntermediateDirectories: true)
        try Data(repeating: 0, count: mebibytes * Self.mebibyte).write(to: packed.appendingPathComponent("zeros.bin"))
        let archive = root.appendingPathComponent(name)
        try run("/usr/bin/tar", [flag, archive.path, "--disable-copyfile", "-C", packed.path, "zeros.bin"])
        try FileManager.default.removeItem(at: packed)
        return archive
    }

    private static let compressions: [(suffix: String, flag: String, format: ArchiveFormat)] =
        [("tar.gz", "-czf", .tarGzip), ("tar.bz2", "-cjf", .tarBzip2), ("tar.xz", "-cJf", .tarXZ)]

    /// As an automation API operation's task, with `budget` in place of the app's.
    private func automated<T>(_ budget: ExpansionBudget, _ work: () throws -> T) rethrows -> T {
        try ExpansionBudget.$replacement.withValue(budget) { try PathWritingTool.$startedByAutomation.withValue(true, operation: work) }
    }

    /// The reviewer's case: a few kilobytes of compressed TAR hold 48 MiB of zeros. The whole
    /// archive was decompressed into the temporary folder, whatever its size, before anything
    /// in it was looked at. With a budget of 4 MiB it is refused, for gzip and bzip2 (a child
    /// process, which is killed) and for xz (decoded here), and nothing stays held. Before
    /// the fix the reader was returned, with a decompressed file of 48 MiB behind it.
    func testFinding1ACompressedTarThatExpandsBeyondTheBudgetIsRefused() throws {
        for (suffix, flag, format) in Self.compressions {
            let archive = try zeros("bomb.\(suffix)", flag: flag, mebibytes: 48)
            XCTAssertLessThan(try Data(contentsOf: archive).count, Self.mebibyte, "\(suffix) is not small")
            let budget = ExpansionBudget(limit: UInt64(4 * Self.mebibyte), reserve: 0)
            let started = Date()
            XCTAssertThrowsError(try automated(budget) { try CompressedTarReader(url: archive, format: format) }, suffix) { error in
                XCTAssertTrue(error is ExpansionBudget.Exceeded, "\(suffix): \(error)")
                XCTAssertTrue(error.localizedDescription.contains("expands beyond the allowed size"), error.localizedDescription)
                XCTAssertTrue(error.localizedDescription.contains("bomb.\(suffix)"), error.localizedDescription)
            }
            XCTAssertLessThan(Date().timeIntervalSince(started), 10, "\(suffix): the decompressor was not stopped")
            XCTAssertEqual(budget.held, 0, "\(suffix): a refused archive still counts against the budget")
        }
        XCTAssertEqual(names(in: FileManager.default.temporaryDirectory).filter { $0.hasPrefix("wscommander-untar-") }, [])
    }

    /// The budget is one for all automation API operations: what a reader holds is not
    /// available to the next one, and is available again when the reader lets go of its file.
    func testFinding1TheBudgetIsSharedAndGivenBackWhenAReaderIsReleased() throws {
        let archive = try zeros("data.tar.gz", flag: "-czf", mebibytes: 6)
        let budget = ExpansionBudget(limit: UInt64(10 * Self.mebibyte), reserve: 0)
        var first: CompressedTarReader? = try automated(budget) { try CompressedTarReader(url: archive, format: .tarGzip) }
        XCTAssertEqual(first?.archive.entries.map(\.size), [UInt64(6 * Self.mebibyte)])
        XCTAssertGreaterThanOrEqual(budget.held, UInt64(6 * Self.mebibyte))
        XCTAssertLessThanOrEqual(budget.held, UInt64(7 * Self.mebibyte))

        XCTAssertThrowsError(try automated(budget) { try CompressedTarReader(url: archive, format: .tarGzip) }) {
            XCTAssertTrue($0 is ExpansionBudget.Exceeded, "\($0)")
        }
        XCTAssertGreaterThanOrEqual(budget.held, UInt64(6 * Self.mebibyte), "the refused reader took the first one's share")

        // The first reader still extracts: its file is intact. Since the thirteenth review
        // the entries are counted as well, where they are extracted to; here that is a folder
        // with a budget of its own, so that this stays about the decompressed file.
        let destination = root.appendingPathComponent("out", isDirectory: true)
        let folder = ExpansionBudget(limit: .max, reserve: 0).lease(for: archive)
        _ = try ExpansionBudget.$extraction.withValue(folder) { try first?.extract(nil, to: destination, progress: nil) }
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("zeros.bin")).count, 6 * Self.mebibyte)

        first = nil
        XCTAssertEqual(budget.held, 0)
        XCTAssertNoThrow(try automated(budget) { try CompressedTarReader(url: archive, format: .tarGzip) })
        XCTAssertEqual(budget.held, 0)
    }

    /// The volume keeps its reserve: an archive that fits the limit is refused when writing
    /// it would leave less free space than that.
    func testFinding1DecompressionLeavesTheReserveFreeOnTheVolume() throws {
        let archive = try zeros("data.tar.gz", flag: "-czf", mebibytes: 6)
        let reserve = UInt64(1024 * Self.mebibyte)
        /// A volume with `room` above the reserve, which the file that is written uses up.
        func volume(_ room: Int) -> @Sendable (Int32) -> UInt64? {
            { descriptor in
                var info = stat()
                guard fstat(descriptor, &info) == 0 else { return nil }
                return reserve + UInt64(max(0, Int64(room) - info.st_size))
            }
        }
        let tight = ExpansionBudget(limit: .max, reserve: reserve, freeSpace: volume(2 * Self.mebibyte))
        XCTAssertThrowsError(try automated(tight) { try CompressedTarReader(url: archive, format: .tarGzip) }) {
            XCTAssertTrue($0 is ExpansionBudget.Exceeded, "\($0)")
        }
        XCTAssertEqual(tight.held, 0)
        let unreadable = ExpansionBudget(limit: .max, reserve: 0, freeSpace: { _ in nil })
        XCTAssertThrowsError(try automated(unreadable) { try CompressedTarReader(url: archive, format: .tarGzip) })
        let roomy = ExpansionBudget(limit: .max, reserve: reserve, freeSpace: volume(64 * Self.mebibyte))
        XCTAssertNoThrow(try automated(roomy) { try CompressedTarReader(url: archive, format: .tarGzip) })
        // The app's own numbers, and the free space of a real volume.
        XCTAssertEqual(ExpansionBudget.automation.limit, 8 * 1024 * 1024 * 1024)
        XCTAssertEqual(ExpansionBudget.automation.reserve, 1024 * 1024 * 1024)
        let folder = open(root.path, O_RDONLY)
        defer { _ = close(folder) }
        XCTAssertGreaterThan(ExpansionBudget.freeSpace(onVolumeOf: folder) ?? 0, 0)
    }

    /// The file a decompressor writes into does not grow past what was admitted, and the tool
    /// is gone when the call returns: the file has the same size a moment later.
    func testFinding1TheDecompressorIsKilledAndWritesNothingMore() throws {
        let archive = try zeros("bomb.tar.gz", flag: "-czf", mebibytes: 64)
        let output = root.appendingPathComponent("plain.tar")
        let descriptor = open(output.path, O_CREAT | O_EXCL | O_RDWR, 0o600)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        defer { _ = close(descriptor) }
        let lease = ExpansionBudget(limit: UInt64(2 * Self.mebibyte), reserve: 0).lease(for: archive)
        XCTAssertThrowsError(try CompressedStreamArchiveReader.decompress(archive, format: .gzip, into: descriptor, lease: lease)) {
            XCTAssertTrue($0 is ExpansionBudget.Exceeded, "\($0)")
        }
        func size() -> Int64 {
            var info = stat()
            return fstat(descriptor, &info) == 0 ? info.st_size : -1
        }
        let written = size()
        XCTAssertLessThanOrEqual(written, Int64(2 * Self.mebibyte), "more was written than was admitted")
        usleep(200_000)
        XCTAssertEqual(size(), written, "the decompressor went on writing")
    }

    /// Cancelling the operation stops a decompression that is held to a budget, like one
    /// that is not: the tool is killed and the call ends as cancelled.
    func testFinding1ABudgetedDecompressionIsCancelled() async throws {
        let output = root.appendingPathComponent("slow.out")
        let descriptor = open(output.path, O_CREAT | O_EXCL | O_RDWR, 0o600)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        defer { _ = close(descriptor) }
        let admitted = Counter()
        let task = Task.detached {
            try ProcessGroupRunner.runToDescriptor(executable: "/bin/sh", arguments: ["-c", "while :; do echo tick; sleep 0.01; done"],
                                                   output: descriptor, admitting: { admitted.add($0) })
        }
        while admitted.total == 0 { try await Task.sleep(for: .milliseconds(5)) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("the tool ended by itself")
        } catch is CancellationError {
        }
        var info = stat()
        XCTAssertEqual(fstat(descriptor, &info), 0)
        XCTAssertEqual(Int(info.st_size), admitted.total, "what is in the file is not what was admitted")
        try await Task.sleep(for: .milliseconds(100))
        var later = stat()
        XCTAssertEqual(fstat(descriptor, &later), 0)
        XCTAssertEqual(later.st_size, info.st_size, "the tool went on writing after the cancellation")
    }

    /// A gzip, xz, or bzip2 stream of one file is extracted by the same code for an automation
    /// API operation and for the user. The operation's output is held to the budget; the
    /// user's is written as before, whatever its size.
    func testFinding1AStreamIsHeldToTheBudgetForAutomationOnly() throws {
        let plain = root.appendingPathComponent("zeros.bin")
        try Data(repeating: 0, count: 8 * Self.mebibyte).write(to: plain)
        let gzip = root.appendingPathComponent("zeros.bin.gz")
        try ProcessGroupRunner.runToFile(executable: "/usr/bin/gzip", arguments: ["-c", plain.path], outputURL: gzip)
        let bzip2 = root.appendingPathComponent("zeros.bin.bz2")
        try ProcessGroupRunner.runToFile(executable: "/usr/bin/bzip2", arguments: ["-c", plain.path], outputURL: bzip2)
        // bsdtar is the only xz encoder of a stock macOS: a raw stream of one file.
        let xz = root.appendingPathComponent("zeros.bin.xz")
        try run("/usr/bin/tar", ["--format", "raw", "-cJf", xz.path, "-C", root.path, "zeros.bin"])

        let budget = ExpansionBudget(limit: UInt64(2 * Self.mebibyte), reserve: 0)
        for (url, format) in [(gzip, ArchiveFormat.gzip), (bzip2, .bzip2), (xz, .xz)] {
            let reader = try CompressedStreamArchiveReader(url: url, format: format)
            let refused = root.appendingPathComponent("refused-\(format.rawValue)", isDirectory: true)
            XCTAssertThrowsError(try automated(budget) { try reader.extract(nil, to: refused, conflict: .fail, progress: nil) }, format.rawValue) {
                XCTAssertTrue($0 is ExpansionBudget.Exceeded, "\(format.rawValue): \($0)")
            }
            let partial = (try? Data(contentsOf: refused.appendingPathComponent("zeros.bin")).count) ?? 0
            XCTAssertLessThanOrEqual(partial, 2 * Self.mebibyte, format.rawValue)
            XCTAssertEqual(budget.held, 0, format.rawValue)

            // The user's own extraction has no budget, also while one is set for the task.
            let mine = root.appendingPathComponent("mine-\(format.rawValue)", isDirectory: true)
            _ = try ExpansionBudget.$replacement.withValue(budget) { try reader.extract(nil, to: mine, conflict: .fail, progress: nil) }
            XCTAssertEqual(try Data(contentsOf: mine.appendingPathComponent("zeros.bin")).count, 8 * Self.mebibyte, format.rawValue)

            // Within the budget an operation's stream is extracted, and holds nothing afterwards.
            let roomy = ExpansionBudget(limit: UInt64(16 * Self.mebibyte), reserve: 0)
            let theirs = root.appendingPathComponent("theirs-\(format.rawValue)", isDirectory: true)
            _ = try automated(roomy) { try reader.extract(nil, to: theirs, conflict: .fail, progress: nil) }
            XCTAssertEqual(try Data(contentsOf: theirs.appendingPathComponent("zeros.bin")).count, 8 * Self.mebibyte, format.rawValue)
            XCTAssertEqual(roomy.held, 0, format.rawValue)
        }
    }

    /// Through the operation an automation client queues: the item fails with the sentence
    /// that says why, nothing is extracted, and the extraction's folder is gone.
    func testFinding1AnAutomationExtractionOfAnArchiveBeyondTheBudgetFailsTheItem() async throws {
        let archive = try zeros("bomb.tar.gz", flag: "-czf", mebibytes: 48)
        let destination = root.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: []))
        let authority = OperationAuthority(permissions: { AutomationPermissions(mutations: true, unattendedDestructive: true) })
        let budget = ExpansionBudget(limit: UInt64(4 * Self.mebibyte), reserve: 0)
        let operation = PaneOperation.copy([.archive(archiveURL: archive, path: "")], to: .local(destination))

        let report = await ExpansionBudget.$replacement.withValue(budget) {
            await OperationAuthority.$current.withValue(authority) { await operations.perform(operation) }
        }
        XCTAssertTrue(reason(report.items.first?.outcome).contains("expands beyond the allowed size"), "\(report.items)")
        XCTAssertEqual(names(in: destination), [], "\(report.items)")
        XCTAssertEqual(budget.held, 0)

        // The reader is for automation API operations only, and is held to the budget whoever makes one.
        XCTAssertThrowsError(try ExpansionBudget.$replacement.withValue(budget) { try CompressedTarReader(url: archive, format: .tarGzip) })

        // The same archive, extracted by the user: bsdtar reads it, and no budget applies.
        let mine = await ExpansionBudget.$replacement.withValue(budget) { await operations.perform(operation) }
        XCTAssertEqual(mine.items.map(\.outcome), [.completed], "\(mine.items)")
        XCTAssertEqual(names(in: destination), ["zeros.bin"])
    }

    /// The index of a decompressed archive is held in memory, one record for each header, so
    /// it has a limit of its own; a TAR the user opens is indexed as before.
    func testFinding1TheIndexOfADecompressedArchiveHasALimit() throws {
        let url = try archive("many.tar", (0..<5).map { Self.header(name: "f\($0)", size: 0) })
        XCTAssertEqual(try TarArchive(url: url).entries.count, 5)
        XCTAssertEqual(try TarArchive(reading: FileHandle(forReadingFrom: url), url: url, entryLimit: 5).entries.count, 5)
        XCTAssertThrowsError(try TarArchive(reading: FileHandle(forReadingFrom: url), url: url, entryLimit: 4)) {
            XCTAssertTrue("\($0)".contains("more than 4 entries"), "\($0)")
        }
        XCTAssertEqual(CompressedTarReader.entryLimit, 1_000_000)
    }

    // MARK: Finding 2. A tool that cannot be started leaves no descriptor open

    /// The descriptors this process has open, without the one the listing itself uses.
    private func openDescriptors() -> Set<Int32> {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd")) ?? []).compactMap { Int32($0) }
            .filter { fcntl($0, F_GETFD) != -1 })
    }

    /// Lowers the limit of open files, opens files until none can be opened, and closes
    /// `free` of them again, so that exactly `free` more can be opened. Runs `body`, and
    /// returns how many can be opened after it. The limit and the fillers are undone.
    private func withFreeDescriptors(_ free: Int, _ body: () -> Void) throws -> Int {
        var limit = rlimit()
        XCTAssertEqual(getrlimit(RLIMIT_NOFILE, &limit), 0)
        let original = limit
        limit.rlim_cur = rlim_t((openDescriptors().max() ?? 2) + 40)
        try XCTSkipUnless(limit.rlim_cur <= original.rlim_cur && setrlimit(RLIMIT_NOFILE, &limit) == 0)
        var fillers: [Int32] = []
        defer {
            for descriptor in fillers { _ = close(descriptor) }
            var restored = original
            _ = setrlimit(RLIMIT_NOFILE, &restored)
        }
        func fill() -> Int {
            var opened = 0
            while true {
                let descriptor = open("/dev/null", O_RDONLY | O_CLOEXEC)
                guard descriptor >= 0 else { return opened }
                fillers.append(descriptor)
                opened += 1
            }
        }
        _ = fill()
        for _ in 0..<free { _ = close(fillers.removeLast()) }
        body()
        return fill()
    }

    /// The reviewer's case. With room for two more descriptors, the tool's standard input and
    /// the copy of the caller's output descriptor are opened, and the pipe for its standard
    /// error cannot be made. The call threw before its cleanup was in place: the copy of the
    /// output descriptor stayed open, and one descriptor was left where two had been. With
    /// room for three, a call that captures the output left both ends of its first pipe open.
    func testFinding2AFailedLaunchClosesEveryDescriptorItOpened() throws {
        let output = open(root.appendingPathComponent("out").path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        XCTAssertGreaterThanOrEqual(output, 0)
        defer { _ = close(output) }

        var failure: Error?
        let afterFile = try withFreeDescriptors(2) {
            do { _ = try ProcessGroupRunner.runToDescriptor(executable: "/usr/bin/true", arguments: [], output: output) } catch { failure = error }
        }
        XCTAssertTrue(failure?.localizedDescription.contains("Too many open files") == true, "\(String(describing: failure))")
        XCTAssertEqual(afterFile, 2, "the copy of the output descriptor stayed open")

        failure = nil
        let afterCapture = try withFreeDescriptors(3) {
            do { _ = try ProcessGroupRunner.runCaptured(executable: "/usr/bin/true", arguments: []) } catch { failure = error }
        }
        XCTAssertTrue(failure?.localizedDescription.contains("Too many open files") == true, "\(String(describing: failure))")
        XCTAssertEqual(afterCapture, 3, "the pipe for the standard output stayed open")

        failure = nil
        let afterBudget = try withFreeDescriptors(3) {
            do { _ = try ProcessGroupRunner.runToDescriptor(executable: "/usr/bin/true", arguments: [], output: output, admitting: { _ in }) } catch { failure = error }
        }
        XCTAssertNotNil(failure)
        XCTAssertEqual(afterBudget, 3, "the pipe a counted output goes through stayed open")
    }

    /// A tool that runs leaves nothing open either, in every way its output is taken.
    func testFinding2ACompletedRunLeavesNoDescriptorOpen() throws {
        let output = open(root.appendingPathComponent("out").path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        XCTAssertGreaterThanOrEqual(output, 0)
        defer { _ = close(output) }
        let before = openDescriptors()
        for _ in 0..<20 {
            _ = try ProcessGroupRunner.runCaptured(executable: "/bin/echo", arguments: ["captured"])
            _ = try ProcessGroupRunner.runToDescriptor(executable: "/bin/echo", arguments: ["file"], output: output)
            _ = try ProcessGroupRunner.runToDescriptor(executable: "/bin/echo", arguments: ["counted"], output: output, admitting: { _ in })
            XCTAssertThrowsError(try ProcessGroupRunner.runToDescriptor(executable: "/bin/echo", arguments: ["refused"], output: output,
                                                                        admitting: { _ in throw CancellationError() }))
            XCTAssertThrowsError(try ProcessGroupRunner.runCaptured(executable: "/nonexistent/tool", arguments: []))
        }
        XCTAssertEqual(openDescriptors().subtracting(before), [])
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("out"), encoding: .utf8),
                       String(repeating: "file\ncounted\n", count: 20))
    }

    // MARK: Finding 3. An SFTP server that cannot replace a file safely gets no replacing upload

    private let old = Data("OLD CONTENT".utf8), upload = Data("NEW UPLOAD!".utf8), theirs = Data("TAMPERED!!!".utf8)

    private func folder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private func profile(_ served: URL) -> RemoteConnectionProfile {
        RemoteConnectionProfile(id: "r", host: "127.0.0.1", username: "fixture", protocolKind: .sftp, initialPath: served.path)
    }

    private func server(_ served: URL) throws -> SFTPProcessTransport {
        let executable = URL(fileURLWithPath: "/usr/libexec/sftp-server")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: executable.path))
        return SFTPProcessTransport(executableURL: executable, arguments: ["-d", served.path])
    }

    /// The reviewer's case (`probe.swift`), against the real `sftp-server` with
    /// `posix-rename@openssh.com` hidden and no digest extension. The upload replaces a file.
    /// At e2cec93 the old file was renamed aside and the staged upload was read back a second
    /// time; when that read-back's OPEN was answered, another client renamed the staged file
    /// away and put its own file, of the same length, under the staged name. The read-back
    /// compared the handle it had opened, found the upload, and the rename published the
    /// other client's file: the destination held TAMPERED. No read-back closes that, because
    /// the rename goes by the name. The upload is now refused before anything is sent.
    func testFinding3AServerWithoutPosixRenameAndWithoutADigestGetsNoReplacingUpload() async throws {
        let served = try folder("served"), final = served.appendingPathComponent("final"), source = root.appendingPathComponent("local")
        try upload.write(to: source)
        try old.write(to: final)
        let swapped = Names()
        let transport = ReadBackSwapTransport(base: try server(served), served: served, upload: upload, theirs: theirs, record: swapped)
        let client = SFTPClient(profile: profile(served), transport: transport)

        var failure = ""
        do {
            _ = try await client.upload(from: source, to: final.path, conflict: .replace)
            XCTFail("the upload was carried out")
        } catch { failure = error.localizedDescription }
        let replaces = await client.canReplaceUploadedFile()
        await client.disconnect()

        XCTAssertEqual(try Data(contentsOf: final), old, "the destination was changed: \(failure)")
        XCTAssertEqual(names(in: served), ["final"], "something was staged or set aside: \(failure)")
        XCTAssertEqual(swapped.all, [], "a staged upload was there to be swapped")
        XCTAssertTrue(failure.contains("“final” already exists and was not replaced: this server cannot replace a file safely"), failure)
        XCTAssertFalse(replaces)
    }

    /// What is unaffected: an upload to a new name on that server, which replaces nothing;
    /// OpenSSH's server, which replaces in one request; and a server without that request
    /// that computes digests, where the old file is set aside and every comparison is the
    /// server's digest of the staged name. On that last one the staged file is never opened
    /// for reading: the comparison by read-back is gone from the path that sets a file aside.
    func testFinding3OtherUploadsAreCarriedOutAsBefore() async throws {
        let source = root.appendingPathComponent("local")
        try upload.write(to: source)

        // Neither extension, a new name.
        let bare = try folder("bare")
        let neither = SFTPClient(profile: profile(bare), transport: FilteringTransport(base: try server(bare), hidingPosixRename: true, onRequest: { _ in }))
        let created = try await neither.upload(from: source, to: bare.appendingPathComponent("new").path, conflict: .replace)
        await neither.disconnect()
        XCTAssertEqual(created, .completed)
        XCTAssertEqual(try Data(contentsOf: bare.appendingPathComponent("new")), upload)
        XCTAssertEqual(names(in: bare), ["new"])

        // OpenSSH's server.
        let openssh = try folder("openssh"), replaced = openssh.appendingPathComponent("final")
        try old.write(to: replaced)
        let posix = SFTPClient(profile: profile(openssh), transport: try server(openssh))
        let canReplace = await posix.canReplaceUploadedFile()
        let outcome = try await posix.upload(from: source, to: replaced.path, conflict: .replace)
        await posix.disconnect()
        XCTAssertTrue(canReplace)
        XCTAssertEqual(outcome, .completed)
        XCTAssertEqual(try Data(contentsOf: replaced), upload)
        XCTAssertEqual(names(in: openssh), ["final"])

        // No posix-rename, but a digest: set aside, published, and the old file removed.
        let digests = try folder("digests"), final = digests.appendingPathComponent("final")
        try old.write(to: final)
        let requests = Requests()
        let transport = FilteringTransport(base: try server(digests), hidingPosixRename: true, offeringCheckFile: true) { requests.note($0) }
        let digest = SFTPClient(profile: profile(digests), transport: transport)
        let offers = await digest.canReplaceUploadedFile()
        let published = try await digest.upload(from: source, to: final.path, conflict: .replace)
        await digest.disconnect()
        XCTAssertTrue(offers)
        XCTAssertEqual(published, .completed)
        XCTAssertEqual(try Data(contentsOf: final), upload)
        XCTAssertEqual(names(in: digests), ["final"])
        // SSH_FXP_OPEN is 3: once, for the staged file that is written. SSH_FXP_READ is 5.
        XCTAssertEqual(requests.count(3), 1, "the staged file was opened to be read back")
        XCTAssertEqual(requests.count(5), 0, "the staged file was read back")
        XCTAssertEqual(requests.count(18), 2, "set aside, and published")
    }

    /// A server that names a digest extension and then gives no digest: nothing is set aside
    /// for an upload it cannot identify. The staged file is removed and the file keeps its name.
    func testFinding3AServerWhoseDigestCannotBeReadSetsNothingAside() async throws {
        let served = try folder("served"), final = served.appendingPathComponent("final"), source = root.appendingPathComponent("local")
        try upload.write(to: source)
        try old.write(to: final)
        let transport = FilteringTransport(base: try server(served), hidingPosixRename: true, offeringCheckFile: true,
                                           refusingCheckFile: true, onRequest: { _ in })
        let client = SFTPClient(profile: profile(served), transport: transport)
        var failure = ""
        do { _ = try await client.upload(from: source, to: final.path, conflict: .replace) } catch { failure = error.localizedDescription }
        await client.disconnect()
        XCTAssertTrue(failure.contains("cannot replace a file safely"), failure)
        XCTAssertEqual(try Data(contentsOf: final), old, failure)
        XCTAssertEqual(names(in: served), ["final"], failure)
    }

    private func operations(_ served: URL) throws -> (PaneFileOperations, SFTPClient) {
        let profile = profile(served)
        let client = SFTPClient(profile: profile, transport: FilteringTransport(base: try server(served), hidingPosixRename: true, onRequest: { _ in }))
        return (PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in client })), client)
    }

    /// In the app: the question about the existing file does not offer Overwrite on such a
    /// server and offers Keep Both, which uploads under a free name next to the file. Skip
    /// leaves everything as it was.
    func testFinding3TheConflictOffersKeepBothInPlaceOfOverwrite() async throws {
        let served = try folder("served"), final = served.appendingPathComponent("report.txt")
        let source = try folder("mine").appendingPathComponent("report.txt")
        try upload.write(to: source)
        try old.write(to: final)
        try theirs.write(to: served.appendingPathComponent("report (2).txt"))
        let (operations, client) = try operations(served)
        let asked = Conflicts()
        let copy = PaneOperation.copy([.local(source)], to: .remote(profileID: "r", path: served.path))

        let kept = await operations.perform(copy, resolveConflict: { asked.note($0); return .keepBoth })
        XCTAssertEqual(kept.items.map(\.outcome), [.completed], "\(kept.items)")
        XCTAssertEqual(kept.items.first?.destination, .remote(profileID: "r", path: served.appendingPathComponent("report (3).txt").path))
        XCTAssertEqual(try Data(contentsOf: served.appendingPathComponent("report (3).txt")), upload)
        XCTAssertEqual(try Data(contentsOf: final), old)
        XCTAssertEqual(try Data(contentsOf: served.appendingPathComponent("report (2).txt")), theirs)
        let conflict = try XCTUnwrap(asked.all.first)
        XCTAssertTrue(conflict.serverCannotReplace)
        XCTAssertTrue(conflict.allowsKeepBoth)
        XCTAssertFalse(conflict.canOverwrite, "Overwrite is offered")

        let skipped = await operations.perform(copy, resolveConflict: { _ in .skip })
        XCTAssertEqual(skipped.items.map(\.outcome), [.skipped])

        // An Overwrite answer that reaches the upload anyway changes nothing and says why.
        let forced = await operations.perform(copy, resolveConflict: { _ in .replace })
        XCTAssertTrue(reason(forced.items.first?.outcome).contains("cannot replace a file safely"), "\(forced.items)")
        await client.disconnect()
        XCTAssertEqual(names(in: served), ["report (2).txt", "report (3).txt", "report.txt"])
        XCTAssertEqual(try Data(contentsOf: final), old)
    }

    /// Through the automation API: `overwrite` is refused with the reason, and nobody is
    /// asked in its place; `keepBoth` uploads under a free name; `skip` skips; `ask` asks.
    func testFinding3AnAutomationOverwriteFailsWithTheReasonAndKeepBothUploads() async throws {
        let served = try folder("served"), final = served.appendingPathComponent("report.txt")
        let source = try folder("mine").appendingPathComponent("report.txt")
        try upload.write(to: source)
        try old.write(to: final)
        let (operations, client) = try operations(served)
        let authority = OperationAuthority(permissions: { AutomationPermissions(mutations: true, unattendedDestructive: true) })
        let asked = Conflicts()
        func perform(_ policy: PaneConflictPolicy, move: Bool = false) async -> PaneOperationReport {
            let sources: [PaneEntryReference] = [.local(source)], destination = PaneLocation.remote(profileID: "r", path: served.path)
            let operation = (move ? PaneOperation.move(sources, to: destination) : .copy(sources, to: destination)).withConflictPolicy(policy)
            return await OperationAuthority.$current.withValue(authority) {
                await operations.perform(operation, resolveConflict: { asked.note($0); return .cancelRemaining })
            }
        }

        for policy in [PaneConflictPolicy.overwrite, .overwriteOlder] {
            let refused = await perform(policy, move: true)
            XCTAssertTrue(reason(refused.items.first?.outcome).contains("cannot replace a file safely"), "\(policy): \(refused.items)")
        }
        XCTAssertEqual(asked.all.count, 0, "the user was asked in place of the client")
        XCTAssertEqual(try Data(contentsOf: final), old)
        XCTAssertEqual(try Data(contentsOf: source), upload, "the source of a move that was refused is gone")
        XCTAssertEqual(names(in: served), ["report.txt"])

        let skipped = await perform(.skip)
        XCTAssertEqual(skipped.items.map(\.outcome), [.skipped])
        let kept = await perform(.keepBoth)
        XCTAssertEqual(kept.items.map(\.outcome), [.completed], "\(kept.items)")
        XCTAssertEqual(try Data(contentsOf: served.appendingPathComponent("report (2).txt")), upload)
        XCTAssertEqual(asked.all.count, 0)

        let cancelled = await perform(.ask)
        XCTAssertEqual(asked.all.count, 1, "\(cancelled.items)")
        await client.disconnect()
        XCTAssertEqual(try Data(contentsOf: final), old)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var total: Int { lock.lock(); defer { lock.unlock() }; return value }
    func add(_ count: Int) { lock.lock(); value += count; lock.unlock() }
}

private final class Names: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    var all: [String] { lock.lock(); defer { lock.unlock() }; return values }
    func append(_ name: String) { lock.lock(); values.append(name); lock.unlock() }
}

private final class Requests: @unchecked Sendable {
    private let lock = NSLock()
    private var types: [UInt8] = []
    func note(_ type: UInt8) { lock.lock(); types.append(type); lock.unlock() }
    func count(_ type: UInt8) -> Int { lock.lock(); defer { lock.unlock() }; return types.filter { $0 == type }.count }
}

private final class Conflicts: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [PaneFileConflict] = []
    var all: [PaneFileConflict] { lock.lock(); defer { lock.unlock() }; return values }
    func note(_ conflict: PaneFileConflict) { lock.lock(); values.append(conflict); lock.unlock() }
}

/// The reviewer's transport: the real `sftp-server` with `posix-rename@openssh.com` hidden.
/// When the OPEN of a read-back after the old file was renamed aside is answered (the handle
/// then names the uploaded file), and before the client sees that answer, the staged upload is
/// moved away and another file of the same length is put under its name.
private actor ReadBackSwapTransport: SFTPByteTransport {
    private let base: SFTPProcessTransport
    private let served: URL, upload: Data, theirs: Data
    private let record: Names
    private var renames = 0
    nonisolated var stderrText: String { "" }

    init(base: SFTPProcessTransport, served: URL, upload: Data, theirs: Data, record: Names) {
        self.base = base
        self.served = served
        self.upload = upload
        self.theirs = theirs
        self.record = record
    }

    func start() async throws { try await base.start() }
    func close() async { await base.close() }

    func writePacket(_ packet: Data) async throws {
        // length (4), type (1). SSH_FXP_RENAME is 18.
        if packet.count >= 5, packet[packet.startIndex + 4] == 18 { renames += 1 }
        try await base.writePacket(packet)
    }

    func readPacket() async throws -> SFTPPacket {
        let packet = try await base.readPacket()
        // SSH_FXP_VERSION is 2. The name keeps its length, so the packet stays well-formed.
        if packet.type == 2, let name = packet.payload.range(of: Data("posix-rename@openssh.com".utf8)) {
            var payload = packet.payload
            payload.replaceSubrange(name, with: Data("posix-hidden@openssh.com".utf8))
            return SFTPPacket(type: packet.type, id: packet.id, payload: payload)
        }
        // SSH_FXP_HANDLE is 102: the answer to the OPEN of the second read-back.
        if packet.type == 102, renames == 1, record.all.isEmpty,
           let stage = (try? FileManager.default.contentsOfDirectory(at: served, includingPropertiesForKeys: nil))?
            .first(where: { (try? Data(contentsOf: $0)) == upload }),
           (try? FileManager.default.moveItem(at: stage, to: served.appendingPathComponent("saved-upload"))) != nil,
           (try? theirs.write(to: stage)) != nil {
            record.append(stage.lastPathComponent)
        }
        return packet
    }
}
