import Foundation
import XCTest
@testable import WscommanderCore

final class SyncProfileTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var left: URL { root.appendingPathComponent("left", isDirectory: true) }
    private var right: URL { root.appendingPathComponent("right", isDirectory: true) }
    private var store: SyncProfileStore { SyncProfileStore(directory: root.appendingPathComponent("profiles")) }
    private let engine = DirectorySync()
    private var profile: SyncProfile!

    override func setUpWithError() throws {
        for folder in [left, right] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        profile = SyncProfile(name: "Fixture", left: left, right: right)
        profile.method = .content
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func write(_ value: String, _ path: String, in folder: URL) throws {
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(value.utf8).write(to: url)
    }

    private func read(_ path: String, in folder: URL) throws -> String {
        try String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8)
    }

    private func preview() throws -> SyncPreview { try engine.preview(profile, store: store) }

    @discardableResult
    private func applyPreview(_ paths: Set<String>? = nil) async throws -> Int {
        let plan = try preview()
        return try await engine.apply(plan, selecting: paths ?? Set(plan.rows.map(\.path)))
    }

    private func twoWay() throws {
        profile.mode = .twoWay
        try store.save(profile)
    }

    func testDryRunAndMethodsDoNotCreateStateOrChangeFiles() throws {
        try write("abc", "file", in: left)
        try write("xyz", "file", in: right)
        for folder in [left, right] {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 123456)],
                                                   ofItemAtPath: folder.appendingPathComponent("file").path)
        }
        XCTAssertEqual(try preview().rows.first?.category, .conflict)
        profile.method = .timeAndSize
        XCTAssertEqual(try preview().rows.first?.category, .equal)
        profile.method = .size
        XCTAssertEqual(try preview().rows.first?.category, .equal)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.directory.path))
        XCTAssertEqual(try read("file", in: right), "xyz")
    }

    func testFiltersApplyToBothSidesAndKeepRequiredParents() throws {
        profile.mode = .mirrorRight
        profile.include = "*.txt;photos/*.jpg"
        profile.maximumBytes = 4
        try write("a", "folder/ok.txt", in: left)
        try write("a", "photos/a.jpg", in: left)
        try write("a", "other/a.jpg", in: left)
        try write("a", "folder/node_modules/s.txt", in: right)
        try write("a", ".git/config.txt", in: right)
        try write("large", "big.txt", in: left)
        try write("a", "big.txt", in: right)
        try write("a", ".DS_Store", in: left)
        XCTAssertEqual(try preview().rows.map(\.path), ["folder", "folder/ok.txt", "photos", "photos/a.jpg"])
    }

    func testUpdateBothDirectionsSkipsExtrasAndCustomRulesControlAllDifferences() throws {
        try write("L", "a", in: left)
        try write("R", "b", in: right)
        try write("left", "c", in: left)
        try write("right", "c", in: right)
        profile.tolerance = 60
        XCTAssertEqual(try preview().rows.map(\.action), [.copyRight, .skip, .skip])
        profile.mode = .updateLeft
        XCTAssertEqual(try preview().rows.map(\.action), [.skip, .copyLeft, .skip])
        profile.mode = .custom
        profile.rules = [.leftOnly: .removeLeft, .rightOnly: .copyLeft, .conflict: .copyRight]
        XCTAssertEqual(try preview().rows.map(\.action), [.removeLeft, .copyLeft, .copyRight])
        profile.rules[.rightOnly] = .copyRight
        XCTAssertEqual(try preview().rows[1].action, .skip)
    }

    func testTwoWayDetectsRenameAndDeletionAcrossRelaunchAndVersionsOldBytes() async throws {
        try twoWay()
        try write("original", "old", in: left)
        try write("remove", "removed", in: right)
        try await applyPreview()
        profile = try XCTUnwrap(store.profiles().first)
        try FileManager.default.moveItem(at: left.appendingPathComponent("old"), to: left.appendingPathComponent("new"))
        try FileManager.default.removeItem(at: right.appendingPathComponent("removed"))
        let plan = try preview()
        XCTAssertEqual(plan.rows.map(\.action), [.copyRight, .removeRight, .removeLeft])
        XCTAssertEqual(plan.rows.first?.renamedFrom, "old")
        XCTAssertEqual(plan.rows.last?.category, .deletedRight)
        try await applyPreview()
        XCTAssertEqual(try read("new", in: right), "original")
        XCTAssertEqual(try preview().rows.map(\.category), [.equal])
        let versions = try store.checkpoint(profile).versions
        XCTAssertEqual(versions.count, 2)
        for record in versions {
            let path = ".wscommander-versions/" + record.folder + "/" + record.path
            XCTAssertEqual(try read(path, in: record.left ? left : right), record.left ? "remove" : "original")
        }
    }

    func testConflictsPersistThroughPartialSelectionAndAreNotSilentlyResolved() async throws {
        try twoWay()
        for path in ["both", "deleteEdit", "partial"] { try write("start", path, in: left) }
        try await applyPreview()
        try write("left", "both", in: left)
        try write("right", "both", in: right)
        try FileManager.default.removeItem(at: left.appendingPathComponent("deleteEdit"))
        try write("other", "deleteEdit", in: right)
        try write("changed", "partial", in: right)
        try await applyPreview([])
        XCTAssertEqual(try preview().rows.map(\.category).prefix(2), [.conflict, .conflict])
        XCTAssertEqual(try preview().rows.map(\.action), [.skip, .skip, .copyLeft])
        try await applyPreview()
        XCTAssertEqual(try read("both", in: left), "left")
        XCTAssertEqual(try read("deleteEdit", in: right), "other")
        XCTAssertEqual(try read("partial", in: left), "changed")
        XCTAssertEqual(try preview().rows.map(\.action), [.skip, .skip, .skip])
    }

    func testConflictResolutionUsesOnlyExistingSourcesAndRetainsDisplacedVersion() async throws {
        try twoWay()
        try write("initial", "deleteEdit", in: left)
        try await applyPreview()
        try FileManager.default.removeItem(at: left.appendingPathComponent("deleteEdit"))
        try write("changed", "deleteEdit", in: right)
        try write("one", "both", in: left)
        try write("two", "both", in: right)
        var plan = try preview()
        plan.resolve("deleteEdit", with: .copyRight)
        XCTAssertEqual(plan.rows.last?.action, .skip)
        plan.resolve("deleteEdit", with: .copyLeft)
        plan.resolve("both", with: .copyRight)
        try await engine.apply(plan, selecting: ["both", "deleteEdit"])
        XCTAssertEqual(try read("both", in: right), "one")
        XCTAssertEqual(try read("deleteEdit", in: left), "changed")
        XCTAssertEqual(try store.checkpoint(profile).versions.count, 1)
        XCTAssertEqual(try preview().rows.map(\.category), [.equal, .equal])
    }

    func testDivergentRenamesStayInConflictAcrossUnrelatedRuns() async throws {
        try twoWay()
        try write("original", "old", in: left)
        try await applyPreview()
        for folder in [left, right] {
            try FileManager.default.moveItem(at: folder.appendingPathComponent("old"),
                                             to: folder.appendingPathComponent(folder.lastPathComponent))
        }
        try await applyPreview()
        XCTAssertEqual(try preview().rows.map(\.category), [.conflict, .conflict])
        XCTAssertEqual(try preview().rows.map(\.action), [.skip, .skip])
    }

    func testIdenticalFirstRunBaselinesAndDoubleDeletionForgetsName() async throws {
        try twoWay()
        for folder in [left, right] { try write("same", "x", in: folder) }
        try await applyPreview()
        for folder in [left, right] { try FileManager.default.removeItem(at: folder.appendingPathComponent("x")) }
        try await applyPreview()
        try write("same", "x", in: right)
        XCTAssertEqual(try preview().rows.first?.action, .copyLeft)
    }

    func testMirrorRetainsUnselectedEntriesAndNeverRecursivelyDeletes() async throws {
        profile.mode = .mirrorRight
        try write("old", "nested/f", in: right)
        try write("foreign", "nested/.DS_Store", in: right)
        try write("new", "nested/g", in: left)
        try write("keep", "extra", in: right)
        try await applyPreview(["nested/g", "nested/f"])
        XCTAssertEqual(try read("extra", in: right), "keep")
        XCTAssertEqual(try read("nested/g", in: right), "new")
        XCTAssertEqual(try read("nested/.DS_Store", in: right), "foreign")
        XCTAssertFalse(FileManager.default.fileExists(atPath: right.appendingPathComponent("nested/f").path))
        profile.mode = .mirrorLeft
        XCTAssertEqual(try preview().rows.first { $0.path == "extra" }?.action, .copyLeft)
    }

    func testOldPlanAndChangedParentCannotCommit() async throws {
        try twoWay()
        try write("source", "tree/file", in: left)
        let stale = try preview()
        try await applyPreview()
        do { try await engine.apply(stale, selecting: []); XCTFail("replayed checkpoint") }
        catch SyncFailure.changed {}
        try write("changed", "tree/file", in: left)
        let plan = try preview()
        try FileManager.default.moveItem(at: right.appendingPathComponent("tree"), to: root.appendingPathComponent("outside"))
        try FileManager.default.createSymbolicLink(at: right.appendingPathComponent("tree"),
                                                   withDestinationURL: root.appendingPathComponent("outside"))
        do { try await engine.apply(plan, selecting: ["tree/file"]); XCTFail("followed link") }
        catch is SyncFailure {}
        XCTAssertEqual(try read("outside/file", in: root), "source")
        XCTAssertTrue(try preview().rows.isEmpty)
    }

    func testVersionDirectoryLinkAndNewDestinationsAreRejected() async throws {
        profile.mode = .mirrorRight
        try write("new", "file", in: left)
        let plan = try preview()
        try write("arrived", "file", in: right)
        do { try await engine.apply(plan, selecting: ["file"]); XCTFail("overwrote new destination") }
        catch SyncFailure.changed {}
        try FileManager.default.createSymbolicLink(at: right.appendingPathComponent(".wscommander-versions"),
                                                   withDestinationURL: left)
        do { try await applyPreview(); XCTFail("accepted symlink as history root") }
        catch is SyncFailure {}
        XCTAssertEqual(try read("file", in: right), "arrived")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: left.path), ["file"])
    }

    func testVersionRetentionIsPerPathAndSideAndOnlyOfferedOnNextPreview() async throws {
        profile.mode = .mirrorRight
        profile.maximumVersions = 1
        try store.save(profile)
        try write("first", "x", in: right)
        try write("second", "x", in: left)
        try await applyPreview()
        try write("third", "x", in: left)
        try await applyPreview()
        let plan = try preview()
        XCTAssertEqual(plan.expiredVersions, 1)
        XCTAssertEqual(try read(".wscommander-versions/" + plan.expired[0].folder + "/x", in: right), "first")
        let record = plan.expired[0]
        let otherSide = SyncVersion(folder: "left", path: "x", left: true, date: record.date, stamp: record.stamp)
        let otherPath = SyncVersion(folder: "other", path: "y", left: false, date: record.date, stamp: record.stamp)
        XCTAssertTrue(SyncVersion.expired([record, otherSide, otherPath], profile: profile, now: Date()).isEmpty)
        var ageLimit = try XCTUnwrap(profile)
        ageLimit.maximumDays = 1
        XCTAssertEqual(SyncVersion.expired([record], profile: ageLimit,
                                           now: record.date.addingTimeInterval(86401)).count, 1)
        try await applyPreview()
        XCTAssertEqual(try preview().expiredVersions, 1, "Pruning requires explicit opt-in")
    }

    func testCancelledRunDoesNotAdvanceStateOrWriteFiles() async throws {
        try twoWay()
        try write("source", "a", in: left)
        let plan = try preview()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await self.engine.apply(plan, selecting: ["a"])
        }
        do { _ = try await task.value; XCTFail("applied cancelled plan") }
        catch is CancellationError {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.checkpointURL(profile).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: right.appendingPathComponent("a").path))
    }

    func testChildOfDeletedFolderIsNotResurrectedByDefault() async throws {
        try twoWay()
        try write("original", "folder/item", in: left)
        try await applyPreview()
        try FileManager.default.removeItem(at: left.appendingPathComponent("folder"))
        try write("added", "folder/other", in: right)
        let rows = try preview().rows
        XCTAssertEqual(rows.map(\.action), [.skip, .removeRight, .skip])
        XCTAssertEqual(rows.last?.category, .conflict)
    }

    func testNoWritesWhenParentUncheckedAndNoRecursiveTypeReplacement() async throws {
        try write("one", "folder/item", in: left)
        try write("file", "clash", in: left)
        try write("keep", "clash/child", in: right)
        profile.mode = .mirrorRight
        let plan = try preview()
        XCTAssertEqual(plan.rows.map(\.path), ["clash", "folder", "folder/item"])
        XCTAssertEqual(plan.rows.first?.category, .incompatible)
        do { try await engine.apply(plan, selecting: ["folder/item", "clash"]); XCTFail("created hidden parent") }
        catch SyncFailure.missingParent {}
        XCTAssertEqual(try read("clash/child", in: right), "keep")
        XCTAssertFalse(FileManager.default.fileExists(atPath: right.appendingPathComponent("folder").path))
    }

    func testRightNewerAndTimeTolerance() throws {
        try write("larger", "file", in: left)
        try write("small", "file", in: right)
        for (index, folder) in [left, right].enumerated() {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 123000 + Double(index))],
                                                   ofItemAtPath: folder.appendingPathComponent("file").path)
        }
        profile.mode = .updateLeft
        XCTAssertEqual(try preview().rows.first?.action, .copyLeft)
        profile.tolerance = 1
        XCTAssertEqual(try preview().rows.first?.action, .skip)
        profile.mode = .mirrorRight
        XCTAssertTrue(try XCTUnwrap(preview().rows.first).replacesOrRemoves)
    }

    func testHardLinkedTargetsAreNeverMovedIntoRecoveryHistory() async throws {
        profile.mode = .mirrorRight
        try store.save(profile)
        try write("new", "replace", in: left)
        for path in ["replace", "remove"] {
            try write("old", path, in: right)
            let alias = root.appendingPathComponent("alias-" + path)
            try FileManager.default.linkItem(at: right.appendingPathComponent(path), to: alias)
            do { try await applyPreview([path]); XCTFail("versioned a live hard link") }
            catch is SyncFailure {}
            XCTAssertEqual(try read(path, in: right), "old")
            XCTAssertTrue(try store.checkpoint(profile).versions.isEmpty)
        }
    }

    func testFileGlobDoesNotOptMatchingDirectoryIntoRecursiveRemoval() async throws {
        profile.mode = .mirrorRight
        profile.include = "*.txt"
        try write("keep", "folder.txt/unrelated.bin", in: right)
        try write("selected", "folder.txt/nested/file.txt", in: right)
        try write("also keep", "folder.txt/nested/other.bin", in: right)
        let plan = try preview()
        XCTAssertEqual(plan.rows.map(\.path), ["folder.txt", "folder.txt/nested", "folder.txt/nested/file.txt"])
        XCTAssertEqual(plan.rows.map(\.action), [.skip, .skip, .removeRight])
        try await applyPreview()
        XCTAssertEqual(try read("folder.txt/unrelated.bin", in: right), "keep")
        XCTAssertEqual(try read("folder.txt/nested/other.bin", in: right), "also keep")
        profile.include = "folder.txt/"
        XCTAssertEqual(try preview().rows.filter { $0.action == .removeRight }.count, 4)
    }

    func testPartialRunRetainsVersionWithoutCommittingTwoWayChanges() async throws {
        profile.maximumVersions = 1
        try twoWay()
        try write("first", "a", in: left)
        try write("keep", "z/item", in: left)
        try await applyPreview()
        let previous = try store.checkpoint(profile)
        try write("second", "a", in: left)
        try FileManager.default.removeItem(at: left.appendingPathComponent("z"))
        // Removing the nonempty folder without its child fails after the earlier replacement.
        let interrupted = try preview()
        do { try await engine.apply(interrupted, selecting: ["a", "z"]); XCTFail("removed an unselected child") }
        catch is CorePOSIXError {}
        XCTAssertEqual(try read("a", in: right), "second")
        let recovered = try store.checkpoint(profile)
        XCTAssertEqual(recovered.common, previous.common)
        XCTAssertEqual(recovered.versions.count, 1)
        XCTAssertNotEqual(recovered.revision, previous.revision)
        profile.mode = .mirrorRight
        try store.save(profile)
        try write("third", "a", in: left)
        try await applyPreview(["a"])
        let next = try preview()
        XCTAssertEqual(next.state.versions.count, 2)
        let expired = try XCTUnwrap(next.expired.first)
        XCTAssertEqual(try read(".wscommander-versions/" + expired.folder + "/a", in: right), "first")
    }

    func testResolvingDeleteEditRestoresNecessaryParentsInBothDirections() async throws {
        try twoWay()
        for folder in ["leftGone", "rightGone"] {
            try write("initial", folder + "/nested/a", in: left)
            try write("unchanged", folder + "/b", in: left)
        }
        try await applyPreview()
        for (missing, survivor, folder) in [(left, right, "leftGone"), (right, left, "rightGone")] {
            try FileManager.default.removeItem(at: missing.appendingPathComponent(folder))
            try write("edited", folder + "/nested/a", in: survivor)
        }
        var plan = try preview()
        for (folder, direction) in [("leftGone", SyncRule.copyLeft), ("rightGone", .copyRight)] {
            let path = folder + "/nested/a"
            plan.resolve(path, with: direction)
            XCTAssertEqual(plan.rows.first { $0.path == folder }?.action, direction)
            XCTAssertEqual(plan.rows.first { $0.path == folder + "/nested" }?.action, direction)
            plan.resolve(path, with: .skip)
            XCTAssertEqual(plan.rows.first { $0.path == folder }?.action, .skip)
            plan.resolve(path, with: direction)
        }
        try await engine.apply(plan, selecting: ["leftGone/nested/a", "rightGone/nested/a"])
        XCTAssertEqual(try read("leftGone/nested/a", in: left), "edited")
        XCTAssertEqual(try read("rightGone/nested/a", in: right), "edited")
        XCTAssertFalse(FileManager.default.fileExists(atPath: left.appendingPathComponent("leftGone/b").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: right.appendingPathComponent("rightGone/b").path))
    }

    func testMalformedCheckpointAndUnsafeRootsFailClosed() throws {
        try twoWay()
        try Data("bad".utf8).write(to: store.checkpointURL(profile))
        XCTAssertThrowsError(try preview())
        profile = SyncProfile(name: "Nested", left: left, right: left.appendingPathComponent("child"))
        XCTAssertThrowsError(try preview())
        profile = SyncProfile(name: "Same", left: left, right: left)
        XCTAssertThrowsError(try preview())
        profile = SyncProfile(name: "Missing", left: left, right: right)
        profile.mode = .twoWay
        XCTAssertThrowsError(try preview()) { XCTAssertEqual($0 as? SyncFailure, .missingProfile) }
    }
}
