import Foundation
import XCTest
@testable import WscommanderCore

final class TransferByteProgressTests: XCTestCase {
    func testASelectedLargeFileAdvancesBeforeItsItemCompletes() async throws {
        let (source, destination) = try folders()
        let largeCount = 16 * 1024 * 1024
        let large = source.appendingPathComponent("large.bin")
        let small = source.appendingPathComponent("small.bin")
        try Data(repeating: 0x91, count: largeCount).write(to: large)
        try Data([1, 2, 3]).write(to: small)
        let samples = ByteProgressSamples()
        let report = await operations().perform(
            .copy([.local(large), .local(small)], to: .local(destination))
                .withSettings(.init(verifyCopiesWithChecksum: true, cloneEnabled: false)),
            progress: { samples.record($0) }
        )

        let total = Int64(largeCount + 3)
        XCTAssertEqual(report.items.map(\.outcome), [.completed, .completed])
        XCTAssertEqual(samples.values.first?.totalBytes, total)
        let streaming = try XCTUnwrap(samples.values.first {
            $0.completedItems == 0 && 0 < $0.completedBytes && $0.completedBytes < Int64(largeCount)
        })
        XCTAssertEqual(streaming.totalBytes, total)
        XCTAssertEqual(streaming.bytesCopied, streaming.completedBytes)
        let afterLarge = try XCTUnwrap(samples.values.first { $0.completedItems == 1 })
        XCTAssertEqual(afterLarge.completedBytes, Int64(largeCount))
        XCTAssertEqual(afterLarge.totalBytes, total)
        XCTAssertEqual(samples.values.last?.completedBytes, total)
        XCTAssertEqual(samples.values.last?.bytesCopied, total, "verification is outside the transfer counter")
    }

    func testFolderUsesIndeterminateTotalAndCountsParallelFilesAndLinksOnce() async throws {
        let (source, destination) = try folders()
        let tree = source.appendingPathComponent("tree", isDirectory: true)
        try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: false)
        let payload = Data(repeating: 0x53, count: 2 * 1024 * 1024)
        for index in 0..<4 { try payload.write(to: tree.appendingPathComponent("child-\(index)")) }
        let unselected = source.appendingPathComponent("unselected", isDirectory: true)
        try FileManager.default.createDirectory(at: unselected, withIntermediateDirectories: false)
        try payload.write(to: unselected.appendingPathComponent("outside"))
        try FileManager.default.createSymbolicLink(at: tree.appendingPathComponent("link"), withDestinationURL: unselected)
        let samples = ByteProgressSamples()
        let report = await operations().perform(.copy([.local(tree)], to: .local(destination))
            .withSettings(.init(cloneEnabled: false)), progress: { samples.record($0) })

        let total = Int64(4 * payload.count)
        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertTrue(samples.values.allSatisfy { $0.totalBytes == nil })
        XCTAssertTrue(samples.values.contains { $0.completedItems == 0 && $0.completedBytes > 0 })
        XCTAssertEqual(samples.values.last?.bytesCopied, total)
        XCTAssertEqual(samples.values.last?.completedBytes, total)
        let link = destination.appendingPathComponent("tree/link")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), unselected.path)
    }

    func testFolderMergeCountsFileBytesAfterSourceShrinks() async throws {
        let (source, destination) = try folders()
        let sourceTree = source.appendingPathComponent("tree", isDirectory: true)
        let destinationTree = destination.appendingPathComponent("tree", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceTree, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: destinationTree, withIntermediateDirectories: false)
        let smallSize = 17
        let largeSize = 1024 * 1024
        try Data(repeating: 1, count: 8 * 1024).write(to: sourceTree.appendingPathComponent("small"))
        try Data(repeating: 1, count: 8 * 1024 * 1024).write(to: sourceTree.appendingPathComponent("large"))
        for name in ["small", "large"] { try Data([0]).write(to: destinationTree.appendingPathComponent(name)) }

        let local = LocalFileOperations(capabilities: ShrinkingCopySource(sizes: ["small": smallSize, "large": largeSize]))
        let panes = PaneFileOperations(local: local, remote: .init(profiles: []))
        let samples = ByteProgressSamples()
        let report = await panes.perform(.copy([.local(sourceTree)], to: .local(destination)),
                                         resolveConflict: { _ in .replace }, progress: { samples.record($0) })

        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(try Data(contentsOf: destinationTree.appendingPathComponent("small")).count, smallSize)
        XCTAssertEqual(try Data(contentsOf: destinationTree.appendingPathComponent("large")).count, largeSize)
        let progress = try XCTUnwrap(samples.values.last)
        XCTAssertEqual(progress.bytesCopied, Int64(smallSize + largeSize))
        XCTAssertEqual(progress.completedBytes, progress.bytesCopied)
    }

    func testRenameMoveCoversPayloadAndSkippedBytesRemainUncovered() async throws {
        let (source, destination) = try folders()
        let first = source.appendingPathComponent("first")
        let skipped = source.appendingPathComponent("skipped")
        let empty = source.appendingPathComponent("empty")
        try Data([1, 2, 3]).write(to: first)
        try Data(repeating: 9, count: 105).write(to: skipped)
        try Data().write(to: empty)
        try Data([0]).write(to: destination.appendingPathComponent("skipped"))
        let samples = ByteProgressSamples()
        let report = await operations().perform(.move([.local(first), .local(skipped)], to: .local(destination)),
            resolveConflict: { _ in .skip }, progress: { samples.record($0) })
        XCTAssertEqual(report.items.map(\.outcome), [.completed, .skipped])
        XCTAssertEqual(samples.values.last?.totalBytes, 108)
        XCTAssertEqual(samples.values.last?.completedBytes, 3)
        XCTAssertEqual(samples.values.last?.bytesCopied, 0)

        let emptySamples = ByteProgressSamples()
        _ = await operations().perform(.copy([.local(empty)], to: .local(destination)), progress: { emptySamples.record($0) })
        XCTAssertEqual(emptySamples.values.last?.totalBytes, 0)
        XCTAssertEqual(emptySamples.values.last?.completedBytes, 0)
        XCTAssertEqual(emptySamples.values.last?.completedItems, 1)
    }

    func testDiscardedReplacementAndRetryDoNotDuplicateCoverage() async throws {
        let (source, destination) = try folders()
        let input = source.appendingPathComponent("replace")
        let output = destination.appendingPathComponent("replace")
        let payload = Data(repeating: 0x81, count: 2 * 1024 * 1024)
        try payload.write(to: input)
        try Data([0]).write(to: output)
        let samples = ByteProgressSamples()
        let report = await operations().perform(
            .copy([.local(input)], to: .local(destination)).withSettings(.init(cloneEnabled: false)),
            resolveConflict: { _ in .replace }, progress: { update in
                if samples.record(update), update.bytesCopied > 0 {
                    try? Data([2, 3]).write(to: output, options: .atomic)
                }
            }
        )

        let size = Int64(payload.count)
        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(try Data(contentsOf: output), payload)
        XCTAssertTrue(samples.values.contains { $0.bytesCopied == size && $0.completedBytes == 0 })
        XCTAssertTrue(samples.values.allSatisfy { $0.completedBytes <= size && $0.totalBytes == size })
        XCTAssertEqual(samples.values.last?.bytesCopied, 2 * size)
        XCTAssertEqual(samples.values.last?.completedBytes, size)
    }

    func testAggregateRequiresEveryByteTotalAndRetainsItemCounts() {
        let first = FileOperationProgress(completedItems: 0, totalItems: 1, currentPath: "large",
                                          bytesCopied: 1_000, totalBytes: 10_000)
        let second = FileOperationProgress(completedItems: 1, totalItems: 3, currentPath: "small",
                                           bytesCopied: 0, totalBytes: 10, completedBytes: 5)
        let unknown = FileOperationProgress(completedItems: 2, totalItems: 4, currentPath: nil, bytesCopied: 123)
        XCTAssertEqual(first.completedBytes, 1_000)
        let known = FileOperationProgress.aggregate([first, second])
        XCTAssertEqual(known.totalBytes, 10_010)
        XCTAssertEqual(known.completedBytes, 1_005)
        XCTAssertEqual(known.bytesCopied, 1_000)
        let mixed = FileOperationProgress.aggregate([first, second, unknown])
        XCTAssertNil(mixed.totalBytes)
        XCTAssertEqual(mixed.completedItems, 3)
        XCTAssertEqual(mixed.totalItems, 8)
    }

    private func folders() throws -> (source: URL, destination: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("wsc-bytes-\(UUID().uuidString)", isDirectory: true)
        let source = root.appendingPathComponent("source", isDirectory: true)
        let destination = root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return (source, destination)
    }

    private func operations() -> PaneFileOperations {
        PaneFileOperations(remote: RemotePaneLocationProvider(profiles: []))
    }
}

private struct ShrinkingCopySource: FileSystemCapabilities {
    let sizes: [String: Int]

    func volumeIdentifier(for url: URL) throws -> UInt64 { 1 }

    func cloneFile(from source: URL, to destination: URL) throws -> Bool {
        // The engine has already opened and statted the source by this point.
        guard let size = sizes[source.lastPathComponent] else { return false }
        let writer = try FileHandle(forWritingTo: source)
        defer { try? writer.close() }
        try writer.truncate(atOffset: UInt64(size))
        return false
    }
}

final class ByteProgressSamples: @unchecked Sendable {
    private let lock = NSLock()
    private var updates: [FileOperationProgress] = []
    var values: [FileOperationProgress] { lock.withLock { updates } }

    /// Returns true on the first byte-bearing update.
    @discardableResult func record(_ update: FileOperationProgress) -> Bool {
        lock.withLock {
            let first = update.bytesCopied > 0 && (updates.last?.bytesCopied ?? 0) == 0
            updates.append(update)
            return first
        }
    }
}
