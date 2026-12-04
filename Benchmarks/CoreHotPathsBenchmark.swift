import Darwin
import Foundation

@main
struct CoreHotPathsBenchmark {
    static func main() async throws {
        guard CommandLine.arguments.count == 2 else {
            fatalError("usage: CoreHotPathsBenchmark <work-dir>")
        }
        let workDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let fm = FileManager.default

        // 1. Hashing fixture (256 MiB semi-compressible pattern)
        let hashBytes = 256 * 1024 * 1024
        let hashFile = workDir.appendingPathComponent("hash-256m.bin")
        try createPatternFile(at: hashFile, totalBytes: hashBytes)

        for (label, algo): (String, ChecksumAlgorithm) in [
            ("hash_crc32_256m", .crc32),
            ("hash_sha3_256_256m", .sha3_256),
            ("hash_sha3_512_256m", .sha3_512),
            ("hash_blake3_256m", .blake3)
        ] {
            var digest = ""
            let stats = try measure(warmup: 1, runs: 3) {
                digest = try FileChecksums.digest(hashFile, algorithm: algo)
            }
            printResult(scenario: label, seconds: stats.median, bytes: hashBytes, extra: "digest=\(digest.prefix(12))")
        }

        // 2. Binary compare fixture (two identical 256 MiB files)
        let hashFileCopy = workDir.appendingPathComponent("hash-256m-copy.bin")
        try fm.copyItem(at: hashFile, to: hashFileCopy)
        do {
            var cmpResult: BinaryComparisonResult?
            let stats = try measure(warmup: 1, runs: 3) {
                cmpResult = try FileComparison.binary(hashFile, hashFileCopy)
            }
            printResult(scenario: "compare_binary_256m", seconds: stats.median, bytes: hashBytes * 2,
                        extra: "identical=\(cmpResult?.identical ?? false)")
        }

        // 3. Lister whole-word search + go-to-line on a 256 MiB line-structured fixture
        let textFile = workDir.appendingPathComponent("lister-256m.txt")
        let lineChunk = "The quick brown fox jumps over lazy dogs and runs fast along the river bank today.\n"
        try createRepeatedTextFile(at: textFile, line: lineChunk, targetBytes: hashBytes)
        let reader = try PagedFileReader(url: textFile)
        do {
            let opts = InspectorSearchOptions(encoding: .utf8, caseSensitive: false, wholeWords: true, chunkSize: 4 * 1024 * 1024)
            var found: InspectorSearchMatch?
            let stats = try measure(warmup: 1, runs: 3) {
                found = try reader.search("notpresentword", options: opts)
            }
            printResult(scenario: "lister_whole_word_256m", seconds: stats.median, bytes: Int(reader.fileSize),
                        extra: "match=\(found != nil)")
        }
        do {
            var offsetResult: UInt64 = 0
            let stats = try measure(warmup: 1, runs: 3) {
                offsetResult = try reader.offset(forLine: 2_000_000, chunkSize: 256 * 1024)
            }
            printResult(scenario: "lister_goto_line_2m", seconds: stats.median, bytes: Int(offsetResult),
                        extra: "offset=\(offsetResult)")
        }

        // 4. Text diff fixture (12,000 lines, ~1,500 scattered changes)
        let diffA = workDir.appendingPathComponent("diff-a.txt")
        let diffB = workDir.appendingPathComponent("diff-b.txt")
        var linesA = [String]()
        var linesB = [String]()
        linesA.reserveCapacity(12_000)
        linesB.reserveCapacity(12_000)
        for i in 0..<12_000 {
            let line = "line-\(i)-payload-alpha-bravo-charlie-delta-echo-foxtrot-golf-hotel-india-juliet"
            linesA.append(line)
            if i % 8 == 3 {
                linesB.append("line-\(i)-MODIFIED-zulu-yankee-xray-whiskey-victor-uniform-tango-sierra")
            } else {
                linesB.append(line)
            }
        }
        try linesA.joined(separator: "\n").write(to: diffA, atomically: true, encoding: .utf8)
        try linesB.joined(separator: "\n").write(to: diffB, atomically: true, encoding: .utf8)
        do {
            var diffCount = 0
            let stats = try measure(warmup: 1, runs: 3) {
                diffCount = try FileComparison.text(diffA, diffB).count
            }
            let diffBytes = (linesA.joined(separator: "\n").utf8.count) * 2
            printResult(scenario: "compare_text_12k_lines", seconds: stats.median, bytes: diffBytes,
                        extra: "diff_lines=\(diffCount)")
        }

        // 5. ZIP create & extract fixture (200 x 256 KiB = 50 MiB)
        let zipSrc = workDir.appendingPathComponent("zip-src", isDirectory: true)
        try fm.createDirectory(at: zipSrc, withIntermediateDirectories: true)
        let entrySize = 256 * 1024
        var baseEntry = Data(capacity: entrySize)
        let sampleBlock = Data("WS Commander ZIP Benchmark Payload 0123456789 ABCDEFGHIJKLMNOPQRSTUVWXYZ.\n".utf8)
        while baseEntry.count < entrySize {
            let remaining = min(sampleBlock.count, entrySize - baseEntry.count)
            baseEntry.append(sampleBlock.prefix(remaining))
        }
        for i in 0..<200 {
            var payload = baseEntry
            let tag = Data("entry-\(i)-tag-".utf8)
            payload.replaceSubrange(0..<min(tag.count, payload.count), with: tag)
            let fileURL = zipSrc.appendingPathComponent("file-\(String(format: "%03d", i)).txt")
            try payload.write(to: fileURL)
        }
        let zipTotalBytes = 200 * entrySize
        var lastZipURL: URL?
        do {
            var counter = 0
            let stats = try measure(warmup: 1, runs: 3) {
                counter += 1
                let outZip = workDir.appendingPathComponent("archive-\(counter).zip")
                if fm.fileExists(atPath: outZip.path) { try? fm.removeItem(at: outZip) }
                _ = try ZipArchiveWriter.create(from: [zipSrc], at: outZip, method: .deflate)
                lastZipURL = outZip
            }
            printResult(scenario: "zip_create_200x256k", seconds: stats.median, bytes: zipTotalBytes,
                        extra: "entries=200")
        }
        if let zipURL = lastZipURL {
            var counter = 0
            let archive = try ZipArchive(url: zipURL)
            let stats = try measure(warmup: 1, runs: 3) {
                counter += 1
                let outDir = workDir.appendingPathComponent("zip-extract-\(counter)", isDirectory: true)
                if fm.fileExists(atPath: outDir.path) { try? fm.removeItem(at: outDir) }
                try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
                _ = try archive.extract(to: outDir)
                try? fm.removeItem(at: outDir)
            }
            printResult(scenario: "zip_extract_200x256k", seconds: stats.median, bytes: zipTotalBytes,
                        extra: "entries=200")
        }

        // 6. Find Files & Quick Search tree (100 dirs x 40 files x 8 KiB = 4,000 files, 32 MiB)
        let searchTree = workDir.appendingPathComponent("search-tree", isDirectory: true)
        try fm.createDirectory(at: searchTree, withIntermediateDirectories: true)
        let normalBody = String(repeating: "func helper() { let value = 42; return value }\n", count: 170)
        let matchBody = normalBody + "\n// special needleTargetMarker inside source file\n"
        for d in 0..<100 {
            let sub = searchTree.appendingPathComponent("dir-\(String(format: "%03d", d))", isDirectory: true)
            try fm.createDirectory(at: sub, withIntermediateDirectories: true)
            for f in 0..<40 {
                let ext = f % 3 == 0 ? "swift" : (f % 3 == 1 ? "md" : "txt")
                let ignoreTag = f % 10 == 9 ? "_ignore" : ""
                let fileURL = sub.appendingPathComponent("item_\(f)\(ignoreTag).\(ext)")
                let text = (d % 5 == 0 && f == 7) ? matchBody : normalBody
                try Data(text.utf8).write(to: fileURL)
            }
        }
        let searchTreeBytes = 4000 * normalBody.utf8.count
        do {
            let criteria = SearchCriteria(namePatterns: "*.swift;*.md|*_ignore*")
            var count = 0
            let stats = try measure(warmup: 1, runs: 3) {
                let report = try SearchCriteria.walk(roots: [searchTree], criteria: criteria)
                count = report.matches.count
            }
            printResult(scenario: "find_files_glob_4k", seconds: stats.median, bytes: searchTreeBytes,
                        extra: "matches=\(count)")
        }
        do {
            let criteria = SearchCriteria(
                namePatterns: "*.swift;*.txt",
                content: SearchContentCriteria(
                    text: "needleTargetMarker",
                    isRegularExpression: false,
                    caseSensitive: false,
                    wholeWords: true,
                    encoding: .utf8
                )
            )
            var count = 0
            let stats = try measure(warmup: 1, runs: 3) {
                let report = try SearchCriteria.walk(roots: [searchTree], criteria: criteria)
                count = report.matches.count
            }
            printResult(scenario: "find_files_content_4k", seconds: stats.median, bytes: searchTreeBytes,
                        extra: "matches=\(count)")
        }
        do {
            let searcher = LocalDirectorySearcher()
            let request = DirectorySearchRequest(root: searchTree, query: "needleTargetMarker", includeContents: true)
            var count = 0
            let stats = try await measureAsync(warmup: 1, runs: 3) {
                let report = try await searcher.search(request)
                count = report.results.count
            }
            printResult(scenario: "quick_search_4k", seconds: stats.median, bytes: searchTreeBytes,
                        extra: "matches=\(count)")
        }

        // 7. Duplicate Finder tree (200 groups x 3 copies x 128 KiB = 600 files, 75 MiB)
        let dupTree = workDir.appendingPathComponent("dup-tree", isDirectory: true)
        try fm.createDirectory(at: dupTree, withIntermediateDirectories: true)
        let dupSize = 128 * 1024
        var dupTemplate = Data(repeating: 0x5A, count: dupSize)
        for g in 0..<200 {
            let header = Data("group-\(g)-".utf8)
            dupTemplate.replaceSubrange(0..<min(header.count, dupSize), with: header)
            for copy in 0..<3 {
                let u = dupTree.appendingPathComponent("g\(String(format: "%03d", g))_c\(copy).bin")
                try dupTemplate.write(to: u)
            }
        }
        let dupBytes = 600 * dupSize
        do {
            var groupCount = 0
            let stats = try measure(warmup: 1, runs: 3) {
                let report = try DuplicateFinder.find(in: [dupTree])
                groupCount = report.groups.count
            }
            printResult(scenario: "duplicate_finder_600x128k", seconds: stats.median, bytes: dupBytes,
                        extra: "groups=\(groupCount)")
        }
    }

    private struct TimingStats {
        let median: Double
        let runs: [Double]
    }

    private static func measure(warmup: Int, runs: Int, _ body: () throws -> Void) throws -> TimingStats {
        for _ in 0..<warmup { try body() }
        var timings = [Double]()
        timings.reserveCapacity(runs)
        for _ in 0..<runs {
            let start = DispatchTime.now().uptimeNanoseconds
            try body()
            timings.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000)
        }
        let sorted = timings.sorted()
        return TimingStats(median: sorted[sorted.count / 2], runs: timings)
    }

    private static func measureAsync(warmup: Int, runs: Int, _ body: () async throws -> Void) async throws -> TimingStats {
        for _ in 0..<warmup { try await body() }
        var timings = [Double]()
        timings.reserveCapacity(runs)
        for _ in 0..<runs {
            let start = DispatchTime.now().uptimeNanoseconds
            try await body()
            timings.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000)
        }
        let sorted = timings.sorted()
        return TimingStats(median: sorted[sorted.count / 2], runs: timings)
    }

    private static func printResult(scenario: String, seconds: Double, bytes: Int, extra: String) {
        let ms = seconds * 1000.0
        let mbps = (Double(bytes) / max(seconds, 1e-9)) / 1_000_000.0
        print("scenario=\(scenario) p50_ms=\(String(format: "%.2f", ms)) MB_s=\(String(format: "%.1f", mbps)) \(extra)")
    }

    private static func createPatternFile(at url: URL, totalBytes: Int) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        guard fd >= 0 else { throw CorePOSIXError(errno) }
        defer { _ = close(fd) }
        let blockSize = 1024 * 1024
        var block = [UInt8](repeating: 0, count: blockSize)
        for i in 0..<blockSize {
            block[i] = UInt8((i &* 31 &+ 17) & 0xff)
        }
        var remaining = totalBytes
        while remaining > 0 {
            let chunk = min(blockSize, remaining)
            try block.withUnsafeBytes { ptr in
                var written = 0
                while written < chunk {
                    let w = Darwin.write(fd, ptr.baseAddress!.advanced(by: written), chunk - written)
                    if w <= 0 {
                        if errno == EINTR { continue }
                        throw CorePOSIXError(errno)
                    }
                    written += w
                }
            }
            remaining -= chunk
        }
    }

    private static func createRepeatedTextFile(at url: URL, line: String, targetBytes: Int) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        guard fd >= 0 else { throw CorePOSIXError(errno) }
        defer { _ = close(fd) }
        let lineData = Array(line.utf8)
        var block = [UInt8]()
        block.reserveCapacity(1024 * 1024)
        while block.count + lineData.count <= 1024 * 1024 {
            block.append(contentsOf: lineData)
        }
        var remaining = targetBytes
        while remaining > 0 {
            let chunk = min(block.count, remaining)
            try block.withUnsafeBytes { ptr in
                var written = 0
                while written < chunk {
                    let w = Darwin.write(fd, ptr.baseAddress!.advanced(by: written), chunk - written)
                    if w <= 0 {
                        if errno == EINTR { continue }
                        throw CorePOSIXError(errno)
                    }
                    written += w
                }
            }
            remaining -= chunk
        }
    }
}
