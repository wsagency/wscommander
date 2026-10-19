import Foundation
import XCTest
import WscommanderCore

final class BatchRenamePlannerTests: XCTestCase {
    func testPlannerAppliesLiteralRulesTransformsAndCounterInSelectionOrder() {
        let urls = [
            URL(fileURLWithPath: "/fixtures/Report-old.TXT"),
            URL(fileURLWithPath: "/fixtures/Data-old.Log"),
            URL(fileURLWithPath: "/fixtures/README")
        ]
        let rules = BatchRenameRules(
            find: "old",
            replace: "new",
            prefix: "pre-",
            suffix: "-end",
            basenameTransform: .uppercase,
            extensionTransform: .lowercase,
            counter: BatchRenameCounter(start: 1, step: 2, zeroPaddingWidth: 3)
        )

        let plan = BatchRenamePlanner.makePlan(selection: urls, rules: rules)

        XCTAssertTrue(plan.issues.isEmpty)
        XCTAssertEqual(plan.pairs.map(\.source), urls)
        XCTAssertEqual(plan.pairs.map(\.newName), ["PRE-REPORT-NEW-END001.txt", "PRE-DATA-NEW-END003.log", "PRE-README-END005"])
    }

    func testPlannerHandlesUnicodeNamesAndPreservesExtensionSeparately() {
        let source = URL(fileURLWithPath: "/fixtures/café.TXT")
        let rules = BatchRenameRules(find: "fé", replace: "ffee", basenameTransform: .uppercase, extensionTransform: .lowercase)

        let plan = BatchRenamePlanner.makePlan(selection: [source], rules: rules)

        XCTAssertEqual(plan.pairs.map(\.newName), ["CAFFEE.txt"])
        XCTAssertTrue(plan.issues.isEmpty)
    }

    func testPlannerReportsNamesThatCannotBeFilesystemComponents() {
        let source = URL(fileURLWithPath: "/fixtures/name.txt")
        let plan = BatchRenamePlanner.makePlan(selection: [source], rules: BatchRenameRules(prefix: "../"))

        XCTAssertEqual(plan.pairs.count, 1)
        XCTAssertTrue(plan.issues.contains { $0.kind == .invalidName && $0.pairIndices == [0] })
    }
    func testPlannerKeepsRawInvalidTargetTextInThePreview() {
        let source = URL(fileURLWithPath: "/fixtures/name")
        for invalidName in ["", ".", "..", "bad/name", "bad:name", "bad\u{0}name"] {
            let plan = BatchRenamePlanner.makePlan(
                selection: [source],
                rules: BatchRenameRules(find: "name", replace: invalidName)
            )
            XCTAssertEqual(plan.pairs.first?.newName, invalidName)
            XCTAssertTrue(plan.issues.contains { $0.kind == .invalidName })
        }
    }
}

final class BatchRenameExecutorTests: XCTestCase {
    func testValidationRejectsDuplicateTargetsAndExistingOutsideSelection() throws {
        let fixture = try RenameFixture()
        defer { try? fixture.remove() }
        let first = try fixture.write("first", name: "first.txt")
        let second = try fixture.write("second", name: "second.txt")
        _ = try fixture.write("occupied", name: "occupied.txt")
        let executor = BatchRenameExecutor()

        let duplicate = BatchRenamePlan(pairs: [
            BatchRenamePair(source: first, destination: fixture.root.appendingPathComponent("same.txt")),
            BatchRenamePair(source: second, destination: fixture.root.appendingPathComponent("same.txt"))
        ])
        let occupied = BatchRenamePlan(pairs: [
            BatchRenamePair(source: first, destination: fixture.root.appendingPathComponent("occupied.txt"))
        ])

        XCTAssertTrue(executor.validate(duplicate).contains { $0.kind == .duplicateTarget })
        XCTAssertTrue(executor.validate(occupied).contains { $0.kind == .existingDestination })
        XCTAssertEqual(try Data(contentsOf: first), Data("first".utf8))
        XCTAssertEqual(try Data(contentsOf: second), Data("second".utf8))
    }
    func testValidationUsesTheActualVolumeCaseSensitivity() throws {
        let fixture = try RenameFixture()
        defer { try? fixture.remove() }
        let source = try fixture.write("source", name: "source.txt")
        _ = try fixture.write("existing", name: "Archive.txt")
        let plan = BatchRenamePlan(pairs: [
            BatchRenamePair(source: source, destination: fixture.root.appendingPathComponent("archive.txt"))
        ])
        let caseSensitive = LocalBatchRenameFileSystem().isCaseSensitive(at: fixture.root)
        let hasConflict = BatchRenameExecutor().validate(plan).contains { $0.kind == .existingDestination }

        XCTAssertEqual(hasConflict, !caseSensitive)
    }
    func testDuplicateTargetsFollowTheVolumeCaseSensitivity() throws {
        let fixture = try RenameFixture()
        defer { try? fixture.remove() }
        let first = try fixture.write("first", name: "first.txt")
        let second = try fixture.write("second", name: "second.txt")
        let plan = BatchRenamePlan(pairs: [
            BatchRenamePair(source: first, destination: fixture.root.appendingPathComponent("Same.txt")),
            BatchRenamePair(source: second, destination: fixture.root.appendingPathComponent("same.txt"))
        ])
        let caseSensitive = LocalBatchRenameFileSystem().isCaseSensitive(at: fixture.root)
        let hasDuplicate = BatchRenameExecutor().validate(plan).contains { $0.kind == .duplicateTarget }

        XCTAssertEqual(hasDuplicate, !caseSensitive)
    }

    func testExecutorStagesAndCompletesThreeItemCycleWithoutOverwriting() throws {
        let fixture = try RenameFixture()
        defer { try? fixture.remove() }
        let first = try fixture.write("one", name: "one.txt")
        let second = try fixture.write("two", name: "two.txt")
        let third = try fixture.write("three", name: "three.txt")
        let plan = BatchRenamePlan(pairs: [
            BatchRenamePair(source: first, destination: second),
            BatchRenamePair(source: second, destination: third),
            BatchRenamePair(source: third, destination: first)
        ])

        let report = BatchRenameExecutor().execute(plan)

        XCTAssertTrue(report.validationIssues.isEmpty)
        XCTAssertTrue(report.items.allSatisfy { $0.outcome == .completed })
        XCTAssertEqual(try Data(contentsOf: second), Data("one".utf8))
        XCTAssertEqual(try Data(contentsOf: third), Data("two".utf8))
        XCTAssertEqual(try Data(contentsOf: first), Data("three".utf8))
    }
    func testExecutorStagesAndCompletesSwapWithoutOverwriting() throws {
        let fixture = try RenameFixture()
        defer { try? fixture.remove() }
        let first = try fixture.write("left", name: "left.txt")
        let second = try fixture.write("right", name: "right.txt")
        let plan = BatchRenamePlan(pairs: [
            BatchRenamePair(source: first, destination: second),
            BatchRenamePair(source: second, destination: first)
        ])

        let report = BatchRenameExecutor().execute(plan)

        XCTAssertTrue(report.validationIssues.isEmpty)
        XCTAssertTrue(report.items.allSatisfy { $0.outcome == .completed })
        XCTAssertEqual(try Data(contentsOf: first), Data("right".utf8))
        XCTAssertEqual(try Data(contentsOf: second), Data("left".utf8))
    }

    func testExecutorSupportsCaseOnlyRenameUsingTheVolumeBehavior() throws {
        let fixture = try RenameFixture()
        defer { try? fixture.remove() }
        let source = try fixture.write("contents", name: "readme.txt")
        let plan = BatchRenamePlanner.makePlan(
            selection: [source],
            rules: BatchRenameRules(basenameTransform: .uppercase)
        )

        let report = BatchRenameExecutor().execute(plan)

        XCTAssertTrue(report.validationIssues.isEmpty)
        XCTAssertEqual(report.items.first?.outcome, .completed)
        let names = try FileManager.default.contentsOfDirectory(atPath: fixture.root.path)
        XCTAssertEqual(names, ["README.txt"])
        XCTAssertEqual(try Data(contentsOf: fixture.root.appendingPathComponent("README.txt")), Data("contents".utf8))
    }

    func testCancellationDuringPreflightPreventsEveryRename() async throws {
        let fixture = try RenameFixture()
        defer { try? fixture.remove() }
        let first = try fixture.write("one", name: "one.txt")
        let second = try fixture.write("two", name: "two.txt")
        let fileSystem = RenameFaultInjector()
        let executor = BatchRenameExecutor(fileSystem: fileSystem)
        let plan = BatchRenamePlan(pairs: [
            BatchRenamePair(source: first, destination: fixture.root.appendingPathComponent("uno.txt")),
            BatchRenamePair(source: second, destination: fixture.root.appendingPathComponent("dos.txt"))
        ])
        let holder = RenameTaskHolder()
        let task = Task {
            executor.execute(plan) { update in
                if update.phase == .validating { holder.cancel() }
            }
        }
        holder.set(task)

        let report = await task.value

        XCTAssertTrue(report.wasCancelled)
        XCTAssertEqual(fileSystem.renameCallCount, 0)
        XCTAssertTrue(report.items.allSatisfy { $0.outcome == .cancelled })
        XCTAssertEqual(try Data(contentsOf: first), Data("one".utf8))
        XCTAssertEqual(try Data(contentsOf: second), Data("two".utf8))
    }

    func testExecutorRestoresOriginalNamesAfterCommitFailure() throws {
        let fixture = try RenameFixture()
        defer { try? fixture.remove() }
        let first = try fixture.write("one", name: "one.txt")
        let second = try fixture.write("two", name: "two.txt")
        let fileSystem = RenameFaultInjector(failingCalls: [4])
        let plan = BatchRenamePlan(pairs: [
            BatchRenamePair(source: first, destination: second),
            BatchRenamePair(source: second, destination: first)
        ])

        let report = BatchRenameExecutor(fileSystem: fileSystem).execute(plan)

        XCTAssertTrue(report.validationIssues.isEmpty)
        XCTAssertTrue(report.items.allSatisfy { if case .failed = $0.outcome { return true }; return false })
        XCTAssertEqual(try Data(contentsOf: first), Data("one".utf8))
        XCTAssertEqual(try Data(contentsOf: second), Data("two".utf8))
    }

    func testExecutorReportsPartialItemsWhenRollbackAlsoFails() throws {
        let fixture = try RenameFixture()
        defer { try? fixture.remove() }
        let first = try fixture.write("one", name: "one.txt")
        let second = try fixture.write("two", name: "two.txt")
        let fileSystem = RenameFaultInjector(failingCalls: [4, 5])
        let plan = BatchRenamePlan(pairs: [
            BatchRenamePair(source: first, destination: second),
            BatchRenamePair(source: second, destination: first)
        ])

        let report = BatchRenameExecutor(fileSystem: fileSystem).execute(plan)

        XCTAssertTrue(report.items.contains { if case .partialOutput = $0.outcome { return true }; return false })
        XCTAssertFalse(report.wasCancelled)
    }
}

private struct RenameFixture {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("WscommanderBatchRename-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func write(_ contents: String, name: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        return url
    }

    func remove() throws { try FileManager.default.removeItem(at: root) }
}

private final class RenameFaultInjector: BatchRenameFileSystem, @unchecked Sendable {
    private let base = LocalBatchRenameFileSystem()
    private let lock = NSLock()
    private let failingCalls: Set<Int>
    private var calls = 0

    init(failingCalls: Set<Int> = []) { self.failingCalls = failingCalls }

    var renameCallCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    func listEntries(in directory: URL) throws -> [URL] { try base.listEntries(in: directory) }
    func identity(of url: URL) throws -> BatchRenameIdentity { try base.identity(of: url) }
    func isCaseSensitive(at directory: URL) -> Bool { base.isCaseSensitive(at: directory) }

    func renameExclusively(_ source: URL, to destination: URL) throws {
        lock.lock()
        calls += 1
        let shouldFail = failingCalls.contains(calls)
        lock.unlock()
        if shouldFail { throw InjectedRenameError() }
        try base.renameExclusively(source, to: destination)
    }
}

private struct InjectedRenameError: Error, LocalizedError {
    var errorDescription: String? { "Injected rename failure." }
}

private final class RenameTaskHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<BatchRenameReport, Never>?
    private var shouldCancel = false

    func set(_ task: Task<BatchRenameReport, Never>) {
        lock.lock()
        self.task = task
        let cancel = shouldCancel
        lock.unlock()
        if cancel { task.cancel() }
    }

    func cancel() {
        lock.lock()
        shouldCancel = true
        let task = self.task
        lock.unlock()
        task?.cancel()
    }
}
