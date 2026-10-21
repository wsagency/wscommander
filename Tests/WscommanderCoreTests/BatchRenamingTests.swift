import Darwin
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

final class BatchRenameMaskTests: XCTestCase {
    func testMaskExpandsRangesAndRejectsUnknownTokens() throws {
        XCTAssertEqual(try BatchRenameMask.expand("[N]_[N2-5]_[N2,2]_[N-2-]_[N02-5]", name: "abcdef", fileExtension: "txt", parent: "", grandparent: "", counter: "001"), "abcdef_bcde_bc_ef_bcde")
        XCTAssertThrowsError(try BatchRenameMask.expand("[BOGUS]", name: "a", fileExtension: "", parent: "", grandparent: "", counter: ""))
    }
}
final class BatchRenameMaskExtendedTests: XCTestCase {
    func testMaskSupportsTCNegativeRangesFillAndCaseMarkers() throws {
        let params = (name: "abcdef", fileExtension: "", parent: "", grandparent: "", counter: "")
        for (mask, expected) in [
            ("[N1]", "a"), ("[N2-5]", "bcde"), ("[N2,5]", "bcdef"),
            ("[N2-]", "bcdef"), ("[N02-9]", "000bcdef"), ("[N 2-9]", "   bcdef"),
            ("[N-8,5]", "abcde"), ("[N-8-5]", "ab"), ("[N2--5]", "b"), ("[N-5-]", "bcdef")
        ] {
            XCTAssertEqual(try BatchRenameMask.expand(mask, name: params.name, fileExtension: params.fileExtension, parent: params.parent, grandparent: params.grandparent, counter: params.counter), expected, mask)
        }
        let longName = "abcdefghij"
        for (mask, expected) in [
            ("[N-8,5]", "cdefg"), ("[N-8-5]", "cdef"), ("[N2--5]", "bcdef"), ("[N-5-]", "fghij")
        ] {
            XCTAssertEqual(try BatchRenameMask.expand(mask, name: longName, fileExtension: "", parent: "", grandparent: "", counter: ""), expected, mask)
        }
        XCTAssertEqual(try BatchRenameMask.expand("[U]aBc[F] hello wORLD[O]z", name: "", fileExtension: "", parent: "", grandparent: "", counter: ""), "ABC Hello Worldz")
    }

    func testMaskRejectsMalformedAndUnknownPlaceholders() {
        for mask in ["[Q]", "[N", "[Nfoo]", "[C1+]", "[]"] {
            XCTAssertThrowsError(try BatchRenameMask.expand(mask, name: "name", fileExtension: "", parent: "", grandparent: "", counter: ""))
        }
    }

    func testMaskExpandsDateFieldsWithFixedCalendarAndTimeZone() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = ISO8601DateFormatter().date(from: "2024-03-07T05:06:09Z")!
        XCTAssertEqual(try BatchRenameMask.expand("[Y]-[y]-[M]-[D]-[h]-[n]-[s]", name: "", fileExtension: "", parent: "", grandparent: "", counter: "", date: date, calendar: calendar, timeZone: calendar.timeZone), "2024-24-03-07-05-06-09")
    }
    func testLiteralBracketTokensExpandToSingleBrackets() throws {
        XCTAssertEqual(try BatchRenameMask.expand("[[][N][]]", name: "file", fileExtension: "", parent: "", grandparent: "", counter: ""), "[file]")
    }

    func testBasicNameParentAndLocalizedDatePlaceholders() throws {
        let date = ISO8601DateFormatter().date(from: "2024-03-07T05:06:09Z")!
        let output = try BatchRenameMask.expand("[N]|[A]|[E]|[P]|[G]|[d]|[t]", name: "report", fileExtension: "txt", parent: "Folder", grandparent: "Root", counter: "", date: date, timeZone: TimeZone(secondsFromGMT: 0)!)
        XCTAssertTrue(output.hasPrefix("report|report.txt|txt|Folder|Root|"))
        let localized = output.split(separator: "|").suffix(2).joined(separator: "-")
        XCTAssertFalse(localized.contains("/"))
        XCTAssertFalse(localized.contains(":"))
    }
}
final class BatchRenameCaseConversionTests: XCTestCase {
    func testCaseConversionModes() {
        let source = [URL(fileURLWithPath: "/fixtures/hELLO wORLD")]
        XCTAssertEqual(BatchRenamePlanner.makePlan(selection: source, rules: BatchRenameRules()).pairs.first?.newName, "hELLO wORLD")
        XCTAssertEqual(BatchRenamePlanner.makePlan(selection: source, rules: BatchRenameRules(basenameTransform: .lowercase)).pairs.first?.newName, "hello world")
        XCTAssertEqual(BatchRenamePlanner.makePlan(selection: source, rules: BatchRenameRules(basenameTransform: .uppercase)).pairs.first?.newName, "HELLO WORLD")
        XCTAssertEqual(BatchRenamePlanner.makePlan(selection: source, rules: BatchRenameRules(basenameTransform: .firstLetter)).pairs.first?.newName, "Hello world")
        XCTAssertEqual(BatchRenamePlanner.makePlan(selection: source, rules: BatchRenameRules(basenameTransform: .firstWords)).pairs.first?.newName, "Hello World")
    }
}
final class BatchRenameSearchReplaceTests: XCTestCase {
    func testRegexCapturesAndMultipleSearchReplacePairs() {
        let selection = [URL(fileURLWithPath: "/fixtures/Report-old.TXT")]
        let rules = BatchRenameRules(
            replacementPairs: [
                BatchRenameReplacementPair(search: #"([A-Za-z]+)-([A-Za-z]+)"#, replacement: "$2_$1"),
                BatchRenameReplacementPair(search: "_", replacement: "-")
            ],
            usesRegularExpressions: true
        )
        XCTAssertEqual(BatchRenamePlanner.makePlan(selection: selection, rules: rules).pairs.first?.newName, "old-Report.TXT")
    }

    func testFirstOnlyCaseSensitivityAndExtensionScope() {
        let selection = [URL(fileURLWithPath: "/fixtures/Alpha-alpha.TXT")]
        let firstOnly = BatchRenameRules(find: "a", replace: "X", replacesFirstOnly: true)
        XCTAssertEqual(BatchRenamePlanner.makePlan(selection: selection, rules: firstOnly).pairs.first?.newName, "AlphX-alpha.TXT")
        let regexFirstOnly = BatchRenameRules(find: "a", replace: "X", usesRegularExpressions: true, replacesFirstOnly: true)
        XCTAssertEqual(BatchRenamePlanner.makePlan(selection: selection, rules: regexFirstOnly).pairs.first?.newName, "AlphX-alpha.TXT")
        let includeExtension = BatchRenameRules(find: "t", replace: "x", isCaseSensitive: false, includesExtension: true)
        XCTAssertEqual(BatchRenamePlanner.makePlan(selection: selection, rules: includeExtension).pairs.first?.newName, "Alpha-alpha.xXx")
    }

    func testMalformedRegexBecomesPlanValidationIssue() {
        let selection = [URL(fileURLWithPath: "/fixtures/file.txt")]
        let plan = BatchRenamePlanner.makePlan(selection: selection, rules: BatchRenameRules(find: "(", usesRegularExpressions: true))
        XCTAssertTrue(plan.issues.contains { $0.kind == .invalidRules && $0.pairIndices == [0] })
    }
}
final class BatchRenameEditedNamesTests: XCTestCase {
    func testEditedNamesRequireMatchingLinesAndValidComponents() throws {
        XCTAssertEqual(try BatchRenameEditedNames.parse("first.txt\r\nsecond.txt\r\n", expectedCount: 2), ["first.txt", "second.txt"])
        XCTAssertThrowsError(try BatchRenameEditedNames.parse("one.txt", expectedCount: 2))
        XCTAssertThrowsError(try BatchRenameEditedNames.parse("bad/name\nsecond", expectedCount: 2))
        let source = [URL(fileURLWithPath: "/fixtures/original.txt")]
        let plan = BatchRenamePlanner.makePlan(selection: source, rules: BatchRenameRules())
        XCTAssertEqual(BatchRenameEditedNames.applying(["edited.txt"], to: plan).pairs.first?.newName, "edited.txt")
        let invalidComputed = BatchRenamePlanner.makePlan(selection: source, rules: BatchRenameRules(prefix: "bad/"))
        XCTAssertFalse(BatchRenameEditedNames.applying(["replacement.txt"], to: invalidComputed).issues.contains { $0.kind == .invalidName })
    }
}
final class BatchRenameCounterMaskTests: XCTestCase {
    func testMaskCounterFormsUseIndexAndPadding() throws {
        func expand(_ mask: String, _ counter: String, _ index: Int) throws -> String {
            try BatchRenameMask.expand(mask, name: "", fileExtension: "", parent: "", grandparent: "", counter: counter, counterIndex: index)
        }
        XCTAssertEqual(try expand("[C10+5:3]", "", 0), "010")
        XCTAssertEqual(try expand("[C10+5:3]", "", 2), "020")
        XCTAssertEqual(try expand("[C+2]", "10", 1), "12")
        XCTAssertEqual(try expand("[C:4]", "7", 0), "0007")
        XCTAssertEqual(try expand("[Caa+1]", "", 0), "aa")
        XCTAssertEqual(try expand("[Caa+1]", "", 1), "ab")
    }
}
final class BatchRenameFolderCounterTests: XCTestCase {
    func testCounterCanResetForEachFolder() {
        let selection = [
            URL(fileURLWithPath: "/fixtures/one/a"),
            URL(fileURLWithPath: "/fixtures/two/b"),
            URL(fileURLWithPath: "/fixtures/one/c")
        ]
        let rules = BatchRenameRules(counter: BatchRenameCounter(start: 1, step: 1, zeroPaddingWidth: 0, resetForEachFolder: true), nameMask: "[C]")
        XCTAssertEqual(BatchRenamePlanner.makePlan(selection: selection, rules: rules).pairs.map(\.newName), ["1", "1", "2"])
    }
    func testInlineCountersUseSelectionOrderWithoutDialogCounter() {
        let selection = (1...3).map { URL(fileURLWithPath: "/fixtures/\($0).txt") }
        let plan = BatchRenamePlanner.makePlan(selection: selection, rules: BatchRenameRules(nameMask: "[C10+5:3]"))
        XCTAssertEqual(plan.pairs.map(\.newName), ["010.txt", "015.txt", "020.txt"])
    }
    func testCounterMaskUsesDialogDefaultWhenAppendCounterIsOff() {
        let selection = [URL(fileURLWithPath: "/fixtures/a.txt"), URL(fileURLWithPath: "/fixtures/b.txt")]
        let plan = BatchRenamePlanner.makePlan(selection: selection, rules: BatchRenameRules(nameMask: "[C]"))
        XCTAssertEqual(plan.pairs.map(\.newName), ["1.txt", "2.txt"])
    }
    func testExtensionMaskCounterDoesNotAppendToBasename() {
        let selection = [URL(fileURLWithPath: "/fixtures/a.txt")]
        let rules = BatchRenameRules(counter: BatchRenameCounter(), appendsCounter: false, extensionMask: "[C]")
        XCTAssertEqual(BatchRenamePlanner.makePlan(selection: selection, rules: rules).pairs.first?.newName, "a.1")
    }
}
final class RenamePersistenceTests: XCTestCase {
    func testUndoRestoresUnchangedFileAndRefusesChangedFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("before.txt")
        try Data("original".utf8).write(to: source)
        let destination = root.appendingPathComponent("after.txt")
        XCTAssertTrue(BatchRenameExecutor().execute(BatchRenamePlan(pairs: [BatchRenamePair(source: source, destination: destination)])).items.allSatisfy { $0.outcome == .completed })
        let entry = try undoEntry(for: destination, oldName: source.lastPathComponent)
        let store = RenameUndoStore(directoryURL: root.appendingPathComponent("undo", isDirectory: true))
        try store.save(RenameUndoLog(entries: [entry]))
        let report = try store.undo()
        XCTAssertTrue(report.conflicts.isEmpty)
        XCTAssertEqual(report.execution?.items.first?.outcome, .completed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))

        let second = root.appendingPathComponent("before-again.txt")
        try Data("second".utf8).write(to: second)
        let renamed = root.appendingPathComponent("after-again.txt")
        _ = BatchRenameExecutor().execute(BatchRenamePlan(pairs: [BatchRenamePair(source: second, destination: renamed)]))
        let expected = try undoEntry(for: renamed, oldName: second.lastPathComponent)
        try store.save(RenameUndoLog(entries: [expected]))
        try Data("changed".utf8).write(to: renamed)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: renamed.path)
        let refused = try store.undo()
        XCTAssertEqual(refused.conflicts.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: renamed.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))
    }

    func testPresetStorePersistsAndDeletesNamedRules() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = BatchRenamePresetStore(fileURL: root.appendingPathComponent("presets.json"))
        let preset = BatchRenamePreset(name: "Sequential", rules: BatchRenameRules(nameMask: "[N]_[C]"))
        try store.save(preset)
        XCTAssertEqual(try store.load(), [preset])
        try store.delete(named: preset.name)
        XCTAssertTrue(try store.load().isEmpty)
    }
    func testLastSettingsStorePersistsRules() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = BatchRenameSettingsStore(fileURL: root.appendingPathComponent("last.json"))
        let rules = BatchRenameRules(nameMask: "[N]", replacementPairs: [BatchRenameReplacementPair(search: "x", replacement: "y")], usesRegularExpressions: true, previewOrder: .size)
        try store.save(rules)
        XCTAssertEqual(try store.load(), rules)
    }

    private func undoEntry(for url: URL, oldName: String) throws -> RenameUndoEntry {
        var info = stat()
        let result = url.withUnsafeFileSystemRepresentation { path in path.map { lstat($0, &info) } ?? -1 }
        XCTAssertEqual(result, 0)
        let mtime = TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000
        return RenameUndoEntry(device: UInt64(info.st_dev), inode: UInt64(info.st_ino), modificationTime: mtime, oldName: oldName, newName: url.lastPathComponent, directory: url.deletingLastPathComponent())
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
