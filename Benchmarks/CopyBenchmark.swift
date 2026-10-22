import CryptoKit
import Darwin
import Foundation

func randomData(count: Int) throws -> Data {
    let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: "/dev/urandom"))
    defer { try? handle.close() }
    let data = try handle.read(upToCount: count) ?? Data()
    guard data.count == count else { throw NSError(domain: "CopyBenchmark", code: 6, userInfo: [NSLocalizedDescriptionKey: "short random fixture read"]) }
    return data
}

struct StreamingCapabilities: FileSystemCapabilities {
    private let darwin = DarwinFileSystemCapabilities()
    func volumeIdentifier(for url: URL) throws -> UInt64 { try darwin.volumeIdentifier(for: url) }
    func cloneFile(from source: URL, to destination: URL) throws -> Bool { false }
    func isCaseSensitive(at url: URL) -> Bool { darwin.isCaseSensitive(at: url) }
}

func fail(_ message: String) -> Never {
    fputs("error: \(message)\n", stderr)
    exit(1)
}

func percentile(_ values: [Double], _ percentile: Double) -> Double {
    let sorted = values.sorted()
    return sorted[max(0, Int(ceil(percentile * Double(sorted.count))) - 1)]
}

func sharedBlocks(_ url: URL) throws -> Bool {
    var attributes = attrlist()
    attributes.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
    attributes.forkattr = attrgroup_t(ATTR_CMNEXT_EXT_FLAGS)
    let bufferSize = MemoryLayout<(UInt32, UInt32, UInt32)>.size
    var resultBuffer = (length: UInt32(0), flagsLow: UInt32(0), flagsHigh: UInt32(0))
    let result = url.withUnsafeFileSystemRepresentation { path -> Int32 in
        guard let path else { return -1 }
        return withUnsafeMutablePointer(to: &resultBuffer) { pointer in
            pointer.withMemoryRebound(to: UInt8.self, capacity: bufferSize) { buffer in
                getattrlist(path, &attributes, buffer, bufferSize, UInt32(FSOPT_ATTR_CMN_EXTENDED))
            }
        }
    }
    guard result == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "getattrlist failed for \(url.path)"]) }
    return resultBuffer.flagsLow & UInt32(EF_MAY_SHARE_BLOCKS) != 0
}

func runCopy(_ sources: [URL], into destination: URL, operations: LocalFileOperations) async throws -> Double {
    let start = DispatchTime.now().uptimeNanoseconds
    let report = await operations.perform(
        .copy(sources: sources, destinationDirectory: destination),
        resolveConflict: { _ in .replace },
        progress: { _ in }
    )
    let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000
    guard report.items.count == sources.count, report.items.allSatisfy({ $0.outcome == .completed }) else {
        throw NSError(domain: "CopyBenchmark", code: 1, userInfo: [NSLocalizedDescriptionKey: "copy did not complete: \(report.items.map(\.outcome))"])
    }
    return elapsed
}

func digest(_ url: URL) throws -> SHA256.Digest {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    while true {
        let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
        if chunk.isEmpty { break }
        hasher.update(data: chunk)
    }
    return hasher.finalize()
}

func reportScenario(_ name: String, runs: [Double], bytes: Int64) {
    let p50 = percentile(runs, 0.50), p95 = percentile(runs, 0.95)
    let mbps = Double(bytes) / 1_000_000 / p50
    print("scenario=\(name) p50_s=\(String(format: "%.6f", p50)) p95_s=\(String(format: "%.6f", p95)) MB_s=\(String(format: "%.2f", mbps)) runs=\(runs.count) times_s=\(runs.map { String(format: "%.6f", $0) }.joined(separator: ","))")
}

func fcopyfileDataBaseline(_ source: URL, destination: URL) throws -> Double {
    let sourceDescriptor = source.withUnsafeFileSystemRepresentation {
        path in path.map { Darwin.open($0, O_RDONLY) } ?? -1
    }
    guard sourceDescriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    defer { _ = Darwin.close(sourceDescriptor) }
    let destinationDescriptor = destination.withUnsafeFileSystemRepresentation {
        path in path.map { Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL, mode_t(0o600)) } ?? -1
    }
    guard destinationDescriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    defer { _ = Darwin.close(destinationDescriptor) }
    let start = DispatchTime.now().uptimeNanoseconds
    guard Darwin.fcopyfile(sourceDescriptor, destinationDescriptor, nil, UInt32(COPYFILE_DATA)) == 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
    return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000
}

func rawDiskBaseline(_ url: URL, byteCount: Int64) throws -> (writeSeconds: Double, readSeconds: Double) {
    let descriptor = url.withUnsafeFileSystemRepresentation {
        path in path.map { Darwin.open($0, O_RDWR | O_CREAT | O_TRUNC, mode_t(0o600)) } ?? -1
    }
    guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    defer {
        _ = Darwin.close(descriptor)
        try? FileManager.default.removeItem(at: url)
    }
    _ = Darwin.fcntl(descriptor, F_NOCACHE, 1)
    var buffer = [UInt8](repeating: 0x5a, count: 8 * 1024 * 1024)
    let writeStart = DispatchTime.now().uptimeNanoseconds
    var writtenTotal: Int64 = 0
    while writtenTotal < byteCount {
        let amount = min(Int64(buffer.count), byteCount - writtenTotal)
        let wrote = buffer.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress!, Int(amount)) }
        if wrote < 0 {
            if errno == EINTR { continue }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard wrote > 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)) }
        writtenTotal += Int64(wrote)
    }
    guard Darwin.fsync(descriptor) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    let writeSeconds = Double(DispatchTime.now().uptimeNanoseconds - writeStart) / 1_000_000_000
    guard Darwin.lseek(descriptor, 0, SEEK_SET) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    let readStart = DispatchTime.now().uptimeNanoseconds
    var readTotal: Int64 = 0
    while readTotal < byteCount {
        let amount = min(Int64(buffer.count), byteCount - readTotal)
        let got = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress!, Int(amount)) }
        if got < 0 {
            if errno == EINTR { continue }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard got > 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)) }
        readTotal += Int64(got)
    }
    let readSeconds = Double(DispatchTime.now().uptimeNanoseconds - readStart) / 1_000_000_000
    return (writeSeconds, readSeconds)
}

@main struct CopyBenchmark {
    static func main() async {
        do {
            guard CommandLine.arguments.count >= 2 else {
                fail("usage: CopyBenchmark <fixture-root> [--scenario all|single-clone|single-streaming|tree-clone|tree-streaming] [--runs count]")
            }
            var selectedScenario = "all"
            var runCount = 5
            var argumentIndex = 2
            while argumentIndex < CommandLine.arguments.count {
                let option = CommandLine.arguments[argumentIndex]
                guard argumentIndex + 1 < CommandLine.arguments.count else { fail("missing value for \(option)") }
                let value = CommandLine.arguments[argumentIndex + 1]
                switch option {
                case "--scenario": selectedScenario = value
                case "--runs":
                    guard let count = Int(value), count > 0 else { fail("--runs must be a positive integer") }
                    runCount = count
                default: fail("unknown option: \(option)")
                }
                argumentIndex += 2
            }
            let validScenarios: Set<String> = ["all", "single-clone", "single-streaming", "tree-clone", "tree-streaming"]
            guard validScenarios.contains(selectedScenario) else { fail("unknown scenario: \(selectedScenario)") }
            let runAll = selectedScenario == "all"
            let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            let source = root.appendingPathComponent("large-source.bin")
            let cloneDir = root.appendingPathComponent("large-clone", isDirectory: true)
            let streamDir = root.appendingPathComponent("large-stream", isDirectory: true)
            let cloneOps = LocalFileOperations()
            let streamOps = LocalFileOperations(capabilities: StreamingCapabilities())
            if runAll || selectedScenario.hasPrefix("single-") {
                let baseline = try rawDiskBaseline(root.appendingPathComponent("raw-disk-baseline.bin"), byteCount: 1_073_741_824)
                let bytes = 1_073_741_824.0
                print("raw_disk_baseline bytes=1073741824 write_s=\(String(format: "%.6f", baseline.writeSeconds)) write_MB_s=\(String(format: "%.2f", bytes / 1_000_000 / baseline.writeSeconds)) read_s=\(String(format: "%.6f", baseline.readSeconds)) read_MB_s=\(String(format: "%.2f", bytes / 1_000_000 / baseline.readSeconds))")
            }
            if runAll || selectedScenario.hasPrefix("single-") {
                try FileManager.default.createDirectory(at: cloneDir, withIntermediateDirectories: true)
                try FileManager.default.createDirectory(at: streamDir, withIntermediateDirectories: true)
                let expectedDigest = try digest(source)
                if runAll || selectedScenario == "single-streaming" {
                    let fcopyfileDestination = root.appendingPathComponent("fcopyfile-data-baseline.bin")
                    var fcopyfileTimes: [Double] = []
                    for _ in 1...runCount {
                        try? FileManager.default.removeItem(at: fcopyfileDestination)
                        fcopyfileTimes.append(try fcopyfileDataBaseline(source, destination: fcopyfileDestination))
                        guard try digest(fcopyfileDestination) == expectedDigest else {
                            throw NSError(domain: "CopyBenchmark", code: 8, userInfo: [NSLocalizedDescriptionKey: "fcopyfile DATA baseline hash mismatch"])
                        }
                        try FileManager.default.removeItem(at: fcopyfileDestination)
                    }
                    reportScenario("single-1GiB-fcopyfile-COPYFILE_DATA", runs: fcopyfileTimes, bytes: 1_073_741_824)
                }
                if runAll || selectedScenario == "single-clone" {
                    var cloneTimes: [Double] = []
                    for _ in 1...runCount {
                        cloneTimes.append(try await runCopy([source], into: cloneDir, operations: cloneOps))
                        guard try digest(cloneDir.appendingPathComponent(source.lastPathComponent)) == expectedDigest else { throw NSError(domain: "CopyBenchmark", code: 2, userInfo: [NSLocalizedDescriptionKey: "clone copy SHA-256 mismatch"]) }
                    }
                    let cloneShared = try sharedBlocks(cloneDir.appendingPathComponent(source.lastPathComponent))
                    guard cloneShared else { throw NSError(domain: "CopyBenchmark", code: 3, userInfo: [NSLocalizedDescriptionKey: "default Darwin copy destination does not report EF_MAY_SHARE_BLOCKS"]) }
                    reportScenario("single-1GiB-clone", runs: cloneTimes, bytes: 1_073_741_824)
                    print("scenario=single-1GiB-clone SHA256=PASS shared_blocks=\(cloneShared)")
                }
                if runAll || selectedScenario == "single-streaming" {
                    var streamTimes: [Double] = []
                    for _ in 1...runCount {
                        streamTimes.append(try await runCopy([source], into: streamDir, operations: streamOps))
                        guard try digest(streamDir.appendingPathComponent(source.lastPathComponent)) == expectedDigest else { throw NSError(domain: "CopyBenchmark", code: 4, userInfo: [NSLocalizedDescriptionKey: "streaming copy SHA-256 mismatch"]) }
                    }
                    let streamShared = try sharedBlocks(streamDir.appendingPathComponent(source.lastPathComponent))
                    guard !streamShared else { throw NSError(domain: "CopyBenchmark", code: 5, userInfo: [NSLocalizedDescriptionKey: "forced streaming destination unexpectedly reports EF_MAY_SHARE_BLOCKS"]) }
                    reportScenario("single-1GiB-streaming", runs: streamTimes, bytes: 1_073_741_824)
                    print("scenario=single-1GiB-streaming SHA256=PASS shared_blocks=\(streamShared)")
                }
            }

            if runAll || selectedScenario.hasPrefix("tree-") {
                let tree = root.appendingPathComponent("tree", isDirectory: true)
                if !FileManager.default.fileExists(atPath: tree.path) {
                    try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: true)
                    for directoryIndex in 0..<100 {
                        let directory = tree.appendingPathComponent(String(format: "dir-%03d", directoryIndex), isDirectory: true)
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        for fileIndex in 0..<100 {
                            let file = directory.appendingPathComponent(String(format: "file-%03d.bin", fileIndex))
                            try randomData(count: 4096).write(to: file)
                        }
                    }
                }
                let treeClone = root.appendingPathComponent("tree-clone", isDirectory: true)
                let treeStream = root.appendingPathComponent("tree-stream", isDirectory: true)
                var treeCloneTimes: [Double] = [], treeStreamTimes: [Double] = []
                if runAll || selectedScenario == "tree-clone" {
                    try FileManager.default.createDirectory(at: treeClone, withIntermediateDirectories: true)
                    for _ in 1...runCount { treeCloneTimes.append(try await runCopy([tree], into: treeClone, operations: cloneOps)) }
                }
                if runAll || selectedScenario == "tree-streaming" {
                    try FileManager.default.createDirectory(at: treeStream, withIntermediateDirectories: true)
                    for _ in 1...runCount { treeStreamTimes.append(try await runCopy([tree], into: treeStream, operations: streamOps)) }
                }
                let streamRoot = treeStream.appendingPathComponent("tree", isDirectory: true)
                if !treeStreamTimes.isEmpty {
                    for relative in ["dir-000/file-000.bin", "dir-017/file-042.bin", "dir-099/file-099.bin"] {
                        let input = tree.appendingPathComponent(relative)
                        let output = streamRoot.appendingPathComponent(relative)
                        guard try Data(contentsOf: input) == Data(contentsOf: output) else {
                            throw NSError(domain: "CopyBenchmark", code: 7, userInfo: [NSLocalizedDescriptionKey: "streaming tree sample differs: \(relative)"])
                        }
                    }
                }
                let treeBytes: Int64 = 10_000 * 4096
                if !treeCloneTimes.isEmpty { reportScenario("tree-10000x4KiB-clone", runs: treeCloneTimes, bytes: treeBytes) }
                if !treeStreamTimes.isEmpty { reportScenario("tree-10000x4KiB-streaming", runs: treeStreamTimes, bytes: treeBytes) }
                if runAll { print("scenario=tree-10000x4KiB correctness=PASS") }
            }

        } catch { fail(String(describing: error)) }
    }
}

