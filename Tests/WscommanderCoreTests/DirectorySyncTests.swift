import XCTest
@testable import WscommanderCore

final class DirectorySyncTests: XCTestCase {
    func testComparisonExcludesRecoverySubtreesInBothDirections() async throws {
        let (root, left, right) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let staging = ".wsc-sync-" + UUID().uuidString
        for (folder, name) in [(left, staging), (right, ".WSCOMMANDER-VERSIONS")] {
            let recovery = folder.appendingPathComponent("nested").appendingPathComponent(name)
            try FileManager.default.createDirectory(at: recovery, withIntermediateDirectories: true)
            try put("only copy", at: "original", in: recovery)
        }
        try put("ordinary", at: ".wsc-sync-not-a-uuid", in: left)
        let sync = DirectorySync()
        let result = try sync.compare(left: left, right: right, maximumEntries: 2)
        XCTAssertEqual(result.comparisons.map(\.relativePath), [".wsc-sync-not-a-uuid", "nested"])
        for direction in [SyncDirection.leftToRight, .rightToLeft, .both] {
            let plan = sync.plan(comparisons: result.comparisons, leftRoot: left, rightRoot: right, direction: direction)
            XCTAssertTrue(plan.actions.allSatisfy { $0.relativePath == ".wsc-sync-not-a-uuid" })
            _ = await sync.execute(plan)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: right.appendingPathComponent("nested/" + staging).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: left.appendingPathComponent("nested/.WSCOMMANDER-VERSIONS").path))
        let alias = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: left.appendingPathComponent("nested/" + staging))
        XCTAssertThrowsError(try sync.compare(left: alias, right: right)) { XCTAssertEqual($0 as? SyncFailure, .unsafeRoots) }
        XCTAssertThrowsError(try sync.compare(left: right, right: alias)) { XCTAssertEqual($0 as? SyncFailure, .unsafeRoots) }
    }

    func testClassificationFilteringAndDateTolerance() throws {
        let (root, left, right) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }

        try put("left only", at: "left-only.txt", in: left)
        try put("right only", at: "right-only.md", in: right)
        try put("same", at: "identical.txt", in: left)
        try put("same", at: "identical.txt", in: right)
        try put("old", at: "newer-left.txt", in: left)
        try put("old", at: "newer-left.txt", in: right)
        try put("old", at: "newer-right.txt", in: left)
        try put("old", at: "newer-right.txt", in: right)
        try put("aaaa", at: "content-diff.txt", in: left)
        try put("bbbb", at: "content-diff.txt", in: right)
        try put("longer", at: "size-diff.txt", in: left)
        try put("x", at: "size-diff.txt", in: right)
        let nested = left.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try put("match", at: "keep.md", in: nested)
        try setDate(Date(timeIntervalSince1970: 1_700_000_000), of: "identical.txt", in: left)
        try setDate(Date(timeIntervalSince1970: 1_700_000_000), of: "identical.txt", in: right)

        let now = Date()
        try setDate(now, of: "newer-left.txt", in: left)
        try setDate(now.addingTimeInterval(-10), of: "newer-left.txt", in: right)
        try setDate(now, of: "newer-right.txt", in: right)
        try setDate(now.addingTimeInterval(-10), of: "newer-right.txt", in: left)
        try setDate(now, of: "content-diff.txt", in: left)
        try setDate(now, of: "content-diff.txt", in: right)
        try setDate(now, of: "size-diff.txt", in: left)
        try setDate(now, of: "size-diff.txt", in: right)

        let sync = DirectorySync()
        let result = try sync.compare(left: left, right: right, compareContents: true)
        XCTAssertEqual(difference("left-only.txt", in: result), .leftOnly)
        XCTAssertEqual(difference("right-only.md", in: result), .rightOnly)
        XCTAssertEqual(difference("identical.txt", in: result), .identical)
        XCTAssertEqual(difference("newer-left.txt", in: result), .newerLeft)
        XCTAssertEqual(difference("newer-right.txt", in: result), .newerRight)
        XCTAssertEqual(difference("content-diff.txt", in: result), .different(reason: .content))
        XCTAssertEqual(difference("size-diff.txt", in: result), .different(reason: .size))

        let tolerant = try sync.compare(left: left, right: right, dateTolerance: 20)
        XCTAssertEqual(difference("newer-left.txt", in: tolerant), .identical)
        let filtered = try sync.compare(left: left, right: right, includePattern: "*.txt;*.md")
        XCTAssertTrue(filtered.comparisons.contains { $0.relativePath == "nested" && $0.isDirectory })
        XCTAssertTrue(filtered.comparisons.contains { $0.relativePath == "nested/keep.md" })
        let matchingDescendant = try sync.compare(left: left, right: right, includePattern: "keep.md")
        XCTAssertTrue(matchingDescendant.comparisons.contains { $0.relativePath == "nested" && $0.isDirectory })
        XCTAssertTrue(matchingDescendant.comparisons.contains { $0.relativePath == "nested/keep.md" })
        let bothPlan = sync.plan(
            comparisons: result.comparisons,
            leftRoot: left,
            rightRoot: right,
            direction: .both
        )
        XCTAssertFalse(bothPlan.actions.contains { $0.relativePath == "content-diff.txt" })
        XCTAssertFalse(bothPlan.actions.contains { $0.relativePath == "size-diff.txt" })
        let topLevel = try sync.compare(left: left, right: right, recursive: false, compareContents: true)
        let dateOnly = topLevel.selectionMarks(compareSizes: false, compareContents: false)
        XCTAssertEqual(dateOnly.leftNames, ["left-only.txt", "newer-left.txt"])
        XCTAssertEqual(dateOnly.rightNames, ["right-only.md", "newer-right.txt"])
        let sizeComparison = topLevel.selectionMarks(compareSizes: true, compareContents: false)
        XCTAssertTrue(sizeComparison.leftNames.contains("size-diff.txt"))
        XCTAssertFalse(sizeComparison.leftNames.contains("content-diff.txt"))
        let contentComparison = topLevel.selectionMarks(compareSizes: false, compareContents: true)
        XCTAssertTrue(contentComparison.leftNames.contains("content-diff.txt"))
        XCTAssertFalse(contentComparison.leftNames.contains("size-diff.txt"))
    }

    func testSyncDirectionsDirectoryNodesReviewAndNoDeletion() async throws {
        let (root, left, right) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }

        let oneSidedDirectory = left.appendingPathComponent("tree", isDirectory: true)
        try FileManager.default.createDirectory(at: oneSidedDirectory, withIntermediateDirectories: true)
        try put("child", at: "tree/child.txt", in: left)
        try put("left", at: "left-only.txt", in: left)
        try put("right", at: "right-only.txt", in: right)

        let sync = DirectorySync()
        let result = try sync.compare(left: left, right: right)
        let leftPlan = sync.plan(comparisons: result.comparisons, leftRoot: left, rightRoot: right, direction: .leftToRight)
        XCTAssertTrue(leftPlan.actions.contains { $0.relativePath == "tree" && $0.kind == .createDirectoryLeftToRight })
        XCTAssertTrue(leftPlan.actions.contains { $0.relativePath == "tree/child.txt" && $0.kind == .copyLeftToRight })
        XCTAssertFalse(leftPlan.actions.contains { $0.relativePath == "right-only.txt" })

        var reviewPlan = leftPlan
        if let index = reviewPlan.actions.firstIndex(where: { $0.relativePath == "tree/child.txt" }) {
            reviewPlan.actions[index].enabled = false
        }
        let execution = await sync.execute(reviewPlan)
        XCTAssertFalse(execution.wasCancelled)
        XCTAssertTrue(FileManager.default.fileExists(atPath: right.appendingPathComponent("tree").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: right.appendingPathComponent("tree/child.txt").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: right.appendingPathComponent("left-only.txt").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: left.appendingPathComponent("left-only.txt").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: right.appendingPathComponent("right-only.txt").path))

        let rightPlan = sync.plan(comparisons: result.comparisons, leftRoot: left, rightRoot: right, direction: .rightToLeft)
        XCTAssertTrue(rightPlan.actions.contains { $0.relativePath == "right-only.txt" })
        XCTAssertFalse(rightPlan.actions.contains { $0.relativePath == "left-only.txt" })
        let bothPlan = sync.plan(comparisons: result.comparisons, leftRoot: left, rightRoot: right, direction: .both)
        XCTAssertTrue(bothPlan.actions.contains { $0.relativePath == "left-only.txt" })
        XCTAssertTrue(bothPlan.actions.contains { $0.relativePath == "right-only.txt" })
    }

    func testNewDestinationAfterPlanningIsSkipped() async throws {
        let (root, left, right) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try put("planned source", at: "new.txt", in: left)

        let sync = DirectorySync()
        let compared = try sync.compare(left: left, right: right)
        let plan = sync.plan(comparisons: compared.comparisons, leftRoot: left, rightRoot: right, direction: .leftToRight)
        try put("arrived later", at: "new.txt", in: right)

        let report = await sync.execute(plan)
        XCTAssertEqual(report.outcomes.first?.outcome, .skipped)
        XCTAssertEqual(try String(contentsOf: right.appendingPathComponent("new.txt"), encoding: .utf8), "arrived later")
    }
    func testPlannedExistingDifferenceIsReplaced() async throws {
        let (root, left, right) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try put("fresh", at: "replace.txt", in: left)
        try put("stale", at: "replace.txt", in: right)
        let sharedDate = Date()
        try setDate(sharedDate, of: "replace.txt", in: left)
        try setDate(sharedDate, of: "replace.txt", in: right)

        let sync = DirectorySync()
        let compared = try sync.compare(left: left, right: right, compareContents: true)
        let plan = sync.plan(
            comparisons: compared.comparisons,
            leftRoot: left,
            rightRoot: right,
            direction: .leftToRight
        )
        XCTAssertTrue(plan.actions.first { $0.relativePath == "replace.txt" }?.overwritesExisting ?? false)
        let report = await sync.execute(plan)

        XCTAssertEqual(report.outcomes.first?.outcome, .completed)
        XCTAssertEqual(try String(contentsOf: right.appendingPathComponent("replace.txt"), encoding: .utf8), "fresh")
    }


    func testTypeMismatchDisabledAndInaccessiblePathsReported() throws {
        let (root, left, right) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let leftFile = left.appendingPathComponent("mismatch")
        try Data("file".utf8).write(to: leftFile)
        try FileManager.default.createDirectory(at: right.appendingPathComponent("mismatch"), withIntermediateDirectories: true)

        let result = try DirectorySync().compare(left: left, right: right)
        XCTAssertEqual(difference("mismatch", in: result), .typeMismatch)
        let plan = DirectorySync().plan(comparisons: result.comparisons, leftRoot: left, rightRoot: right, direction: .leftToRight)
        XCTAssertFalse(plan.actions.first { $0.relativePath == "mismatch" }?.enabled ?? true)

        let invalidRoot = root.appendingPathComponent("not-a-directory")
        try Data("not a directory".utf8).write(to: invalidRoot)
        let inaccessible = try DirectorySync().compare(left: invalidRoot, right: right)
        XCTAssertTrue(inaccessible.inaccessiblePaths.contains(invalidRoot.path))
    }
    func testSymlinkedRootIsResolvedBeforeScanning() throws {
        let (root, left, right) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try put("same", at: "same.txt", in: left)
        try put("same", at: "same.txt", in: right)
        let leftAlias = root.appendingPathComponent("left-alias", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: leftAlias, withDestinationURL: left)

        let result = try DirectorySync().compare(left: leftAlias, right: right, dateTolerance: 60)
        XCTAssertEqual(difference("same.txt", in: result), .identical)
    }

    func testCancelledComparisonThrowsInsteadOfReturningPartialData() async throws {
        let (root, left, right) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let waiting = DispatchSemaphore(value: 0)
        let continueScan = DispatchSemaphore(value: 0)
        let task = Task.detached {
            waiting.signal()
            continueScan.wait()
            return try DirectorySync().compare(left: left, right: right)
        }
        let waitTask = Task.detached {
            waiting.wait(timeout: .now() + 5)
        }
        let waitResult = await waitTask.value
        XCTAssertEqual(waitResult, .success)
        task.cancel()
        continueScan.signal()

        do {
            _ = try await task.value
            XCTFail("Expected a cancelled comparison to throw.")
        } catch is CancellationError {
        } catch {
            XCTFail("Unexpected comparison error: \(error)")
        }
    }

    private func fixture() throws -> (URL, URL, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let left = root.appendingPathComponent("left", isDirectory: true)
        let right = root.appendingPathComponent("right", isDirectory: true)
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: right, withIntermediateDirectories: true)
        return (root, left, right)
    }

    private func put(_ contents: String, at path: String, in root: URL) throws {
        try Data(contents.utf8).write(to: root.appendingPathComponent(path))
    }

    private func setDate(_ date: Date, of path: String, in root: URL) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: date],
            ofItemAtPath: root.appendingPathComponent(path).path
        )
    }

    private func difference(_ path: String, in result: DirectorySyncResult) -> SyncDifference? {
        result.comparisons.first { $0.relativePath == path }?.difference
    }
}
