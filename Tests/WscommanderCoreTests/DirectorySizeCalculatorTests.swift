import Foundation
import XCTest
@testable import WscommanderCore

final class DirectorySizeCalculatorTests: XCTestCase {
    func testSelectedAndLocalDirectoriesExcludeParentAndFiles() {
        let dirA = makeEntry(name: "dirA", kind: .directory, ref: .local(URL(fileURLWithPath: "/tmp/dirA")))
        let dirB = makeEntry(name: "dirB", kind: .directory, ref: .local(URL(fileURLWithPath: "/tmp/dirB")))
        let parent = makeEntry(name: "..", kind: .directory, ref: .local(URL(fileURLWithPath: "/tmp")))
        let file = makeEntry(name: "file.txt", kind: .file, size: 120, ref: .local(URL(fileURLWithPath: "/tmp/file.txt")))
        let remoteDir = makeEntry(name: "remoteDir", kind: .directory, ref: .remote(profileID: "p1", path: "/remoteDir"))

        let selected = [parent, file, dirA, remoteDir, dirB]
        XCTAssertEqual(DirectorySizeCalculator.selectedDirectories(in: selected).map(\.name), ["dirA", "remoteDir", "dirB"])
        XCTAssertEqual(
            DirectorySizeCalculator.localDirectoryTargets(in: selected).map(\.entry.name),
            ["dirA", "dirB"]
        )
    }

    func testRecursiveSizeSumsNestedFilesAndSkipsSymlinksAndSupportsCancellation() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("wscommander-dir-size-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let sub = root.appendingPathComponent("nested", isDirectory: true)
        let empty = root.appendingPathComponent("empty", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 150).write(to: root.appendingPathComponent("a.bin"))
        try Data(repeating: 0x42, count: 275).write(to: sub.appendingPathComponent("b.bin"))
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("loop-link"),
            withDestinationURL: root
        )

        XCTAssertEqual(DirectorySizeCalculator.recursiveSize(of: root), 425)
        XCTAssertEqual(DirectorySizeCalculator.recursiveSize(of: empty), 0)

        var checks = 0
        XCTAssertNil(DirectorySizeCalculator.recursiveSize(of: root, isCancelled: {
            checks += 1
            return checks > 1
        }))

        // SFTP/local edge case: symlink to a large file must not contribute bytes, and live progress reports monotonically.
        let outsideFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("wscommander-outside-\(UUID().uuidString).bin")
        try Data(repeating: 0x43, count: 999).write(to: outsideFile)
        defer { try? FileManager.default.removeItem(at: outsideFile) }
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("file-link.bin"),
            withDestinationURL: outsideFile
        )

        let summary = try XCTUnwrap(DirectorySizeCalculator.recursiveSummary(of: root))
        XCTAssertEqual(summary.bytes, 425)
        XCTAssertEqual(summary.itemCount, 6)
        XCTAssertFalse(summary.incomplete)
        var fileA = stat(), fileB = stat()
        XCTAssertEqual(lstat(root.appendingPathComponent("a.bin").path, &fileA), 0)
        XCTAssertEqual(lstat(sub.appendingPathComponent("b.bin").path, &fileB), 0)
        XCTAssertEqual(summary.allocated, (fileA.st_blocks + fileB.st_blocks) * 512)
        XCTAssertNil(DirectorySizeCalculator.recursiveSummary(of: root, isCancelled: { true }))
        XCTAssertTrue(DirectorySizeCalculator.recursiveSummary(of: root.appendingPathComponent("loop-link"))?.incomplete == true)

        var reported: [Int64] = []
        let totalWithFileLink = DirectorySizeCalculator.recursiveSize(
            of: root,
            progressIntervalNanoseconds: 0,
            onProgress: { reported.append($0) }
        )
        XCTAssertEqual(totalWithFileLink, 425)
        XCTAssertFalse(reported.isEmpty)
        XCTAssertEqual(reported.last, 425)
        XCTAssertEqual(reported, reported.sorted())

        // Unreadable subdirectory should not prevent counting accessible sibling files.
        let locked = root.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        XCTAssertEqual(DirectorySizeCalculator.recursiveSize(of: root), 425)
    }

    func testScanCannotFollowSwappedAncestorOrAcceptReplacedRoot() throws {
        let fm = FileManager.default
        let fixture = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = fixture.appendingPathComponent("root", isDirectory: true)
        let ancestor = root.appendingPathComponent("ancestor", isDirectory: true)
        let moved = fixture.appendingPathComponent("moved", isDirectory: true)
        let outside = fixture.appendingPathComponent("outside", isDirectory: true)
        defer { try? fm.removeItem(at: fixture) }
        for (folder, size) in [(ancestor, 5), (outside, 12_345)] {
            let child = folder.appendingPathComponent("child", isDirectory: true)
            try fm.createDirectory(at: child, withIntermediateDirectories: true)
            try Data(repeating: 65, count: size).write(to: child.appendingPathComponent("file"))
        }

        // Exercise every checkpoint after root capture, including the gap between
        // queuing child and reopening it below an already scanned ancestor.
        var checkpoints = 0
        let baseline = DirectorySizeCalculator.recursiveSummary(of: root) { checkpoints += 1; return false }
        XCTAssertEqual(baseline?.bytes, 5)
        XCTAssertFalse(try XCTUnwrap(baseline).incomplete)
        XCTAssertGreaterThan(checkpoints, 2)
        for swapAt in 2...checkpoints {
            var step = 0
            let summary = try XCTUnwrap(DirectorySizeCalculator.recursiveSummary(of: root) {
                step += 1
                if step == swapAt {
                    XCTAssertEqual(rename(ancestor.path, moved.path), 0)
                    XCTAssertEqual(symlink(outside.path, ancestor.path), 0)
                }
                return false
            })
            XCTAssertLessThanOrEqual(summary.bytes, 5, "Escaped the root at checkpoint \(swapAt)")
            XCTAssertTrue(summary.incomplete, "Missed a change at checkpoint \(swapAt)")
            XCTAssertEqual(unlink(ancestor.path), 0)
            XCTAssertEqual(rename(moved.path, ancestor.path), 0)
        }

        var original = stat()
        XCTAssertEqual(lstat(root.path, &original), 0)
        try fm.moveItem(at: root, to: moved)
        try fm.moveItem(at: outside, to: root)
        let replaced = try XCTUnwrap(DirectorySizeCalculator.recursiveSummary(
            of: root, expected: LocalListingIdentity(original)
        ))
        XCTAssertEqual(replaced.bytes, 0)
        XCTAssertTrue(replaced.incomplete)
    }

    func testPaneEntryStatisticsSumsMixedFilesAndMultipleCalculatedFolderSizes() {
        let dirA = makeEntry(name: "dirA", kind: .directory, ref: .local(URL(fileURLWithPath: "/tmp/dirA")))
        let dirB = makeEntry(name: "dirB", kind: .directory, ref: .local(URL(fileURLWithPath: "/tmp/dirB")))
        let file = makeEntry(name: "file.txt", kind: .file, size: 50, ref: .local(URL(fileURLWithPath: "/tmp/file.txt")))

        let stats = PaneEntryStatistics(
            entries: [dirA, file, dirB],
            recursiveSizes: [dirA.id: 120, dirB.id: 330]
        )
        XCTAssertEqual(stats.entryCount, 3)
        XCTAssertEqual(stats.folderCount, 2)
        XCTAssertEqual(stats.fileCount, 1)
        XCTAssertEqual(stats.totalSize, 500)
    }

    private func makeEntry(name: String, kind: PaneEntryKind, size: UInt64? = nil, ref: PaneEntryReference) -> PaneEntry {
        let id: PaneEntryID
        switch ref {
        case .local(let url): id = .local(url.path)
        case .archive(let url, let path): id = .archive(url.path, path)
        case .remote(let profileID, let path): id = .remote(profileID, path)
        }
        return PaneEntry(
            id: id,
            reference: ref,
            name: name,
            kind: kind,
            size: size,
            modifiedAt: nil
        )
    }
}
