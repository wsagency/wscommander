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

@main struct CopyBenchmark {
    static func main() async {
        do {
            guard CommandLine.arguments.count == 2 || (CommandLine.arguments.count == 4 && CommandLine.arguments[2] == "--scenario") else {
                fail("usage: CopyBenchmark <fixture-root> [--scenario all|single-clone|single-streaming|tree-clone|tree-streaming]")
            }
            let selectedScenario = CommandLine.arguments.count == 4 ? CommandLine.arguments[3] : "all"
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
                try FileManager.default.createDirectory(at: cloneDir, withIntermediateDirectories: true)
                try FileManager.default.createDirectory(at: streamDir, withIntermediateDirectories: true)
                let expectedDigest = try digest(source)
                if runAll || selectedScenario == "single-clone" {
                    var cloneTimes: [Double] = []
                    for _ in 1...5 {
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
                    for _ in 1...5 {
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
                    for _ in 1...5 { treeCloneTimes.append(try await runCopy([tree], into: treeClone, operations: cloneOps)) }
                }
                if runAll || selectedScenario == "tree-streaming" {
                    try FileManager.default.createDirectory(at: treeStream, withIntermediateDirectories: true)
                    for _ in 1...5 { treeStreamTimes.append(try await runCopy([tree], into: treeStream, operations: streamOps)) }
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

