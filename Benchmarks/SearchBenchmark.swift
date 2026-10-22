import Darwin
import Foundation

@main struct SearchBenchmark {
    static func main() throws {
        guard CommandLine.arguments.count == 3 else { fatalError("usage: SearchBenchmark <fixture> <case-sensitive|case-insensitive|slow>") }
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        let mode = CommandLine.arguments[2]
        let options: InspectorSearchOptions
        switch mode {
        case "case-sensitive": options = .init(encoding: .utf8, caseSensitive: true, chunkSize: 4 * 1024 * 1024)
        case "case-insensitive": options = .init(encoding: .utf8, caseSensitive: false, chunkSize: 4 * 1024 * 1024)
        default: options = .init(encoding: .utf8, caseSensitive: false, wholeWords: true, chunkSize: 4 * 1024 * 1024)
        }
        let reader = try PagedFileReader(url: url)
        for i in 1...3 {
            let start = DispatchTime.now().uptimeNanoseconds
            let result = try reader.search("not-a-present-marker", options: options)
            let seconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000
            let mbps = Double(reader.fileSize) / seconds / 1_000_000
            print("run=\(i) elapsed_s=\(String(format: "%.3f", seconds)) MB_s=\(String(format: "%.1f", mbps)) result=\(String(describing: result))")
        }
    }
}
