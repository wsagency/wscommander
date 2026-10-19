import Foundation
import Darwin

func fail(_ message: String) -> Never {
    fputs("error: \(message)\n", stderr)
    exit(1)
}

func timestamp() -> UInt64 {
    DispatchTime.now().uptimeNanoseconds
}

func runListing(_ url: URL, expected: Int) async throws -> (Double, Int) {
    let start = timestamp()
    let entries = try await LocalDirectoryListing().list(url)
    let elapsed = Double(timestamp() - start) / 1_000_000_000
    guard entries.count == expected else { throw NSError(domain: "ListingBenchmark", code: 1, userInfo: [NSLocalizedDescriptionKey: "expected \(expected) entries, got \(entries.count)"]) }
    guard Set(entries.map(\.name)).count == expected else { throw NSError(domain: "ListingBenchmark", code: 2, userInfo: [NSLocalizedDescriptionKey: "duplicate entry names"]) }
    return (elapsed, entries.count)
}

func percentile(_ values: [Double], _ percentile: Double) -> Double {
    let sorted = values.sorted()
    let index = max(0, Int(ceil(percentile * Double(sorted.count))) - 1)
    return sorted[index]
}

@main struct ListingBenchmark {
    static func main() async {
        do {
            guard CommandLine.arguments.count == 2 else { fail("usage: ListingBenchmark <fixture-root>") }
            let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            for count in [1_000, 10_000, 100_000] {
                let directory = root.appendingPathComponent("entries-\(count)", isDirectory: true)
                let cold = try await runListing(directory, expected: count)
                print("size=\(count) cold-start-attempt elapsed_s=\(String(format: "%.6f", cold.0)) entries=\(cold.1)")
                var times: [Double] = []
                for repetition in 1...10 {
                    let result = try await runListing(directory, expected: count)
                    times.append(result.0)
                    print("size=\(count) warm repetition=\(repetition) elapsed_s=\(String(format: "%.6f", result.0)) entries=\(result.1)")
                }
                print("size=\(count) warm p50_s=\(String(format: "%.6f", percentile(times, 0.50))) p95_s=\(String(format: "%.6f", percentile(times, 0.95))) runs=10 correctness=PASS")
            }
        } catch { fail(String(describing: error)) }
    }
}
