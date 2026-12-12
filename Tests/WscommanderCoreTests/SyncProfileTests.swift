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

    func testLegacyProfilesDefaultToVersioningAndPoliciesRoundTrip() throws {
        try store.save(profile)
        let data = try Data(contentsOf: store.url(profile.id))
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let old = try XCTUnwrap(document["profile"] as? [String: Any])
        XCTAssertNil(old["recovery"])
        XCTAssertNil(old["versionFolder"])
        XCTAssertEqual(try store.profiles().first?.recoveryPolicy, .versioning)
        for policy in SyncRecoveryPolicy.allCases {
            profile.recoveryPolicy = policy
            try store.save(profile)
            XCTAssertEqual(try store.profiles().first, profile)
        }
    }

    func testCustomHistoryStoresRelativePathsAndPrunesOnlyReviewedVersions() async throws {
        let history = root.appendingPathComponent("History")
        try write("foreign", "untracked", in: history)
        profile.mode = .mirrorRight
        profile.versionFolder = history
        profile.maximumVersions = 1
        try store.save(profile)
        profile = try XCTUnwrap(store.profiles().first)
        try write("first", "sub/file", in: right)
        try write("extra", "removed", in: right)
        try write("second", "sub/file", in: left)
        try await applyPreview()
        try write("third", "sub/file", in: left)
        try await applyPreview()
        let plan = try preview()
        XCTAssertEqual(plan.state.versions.count, 3)
        let expired = try XCTUnwrap(plan.expired.first)
        XCTAssertEqual(expired.path, "sub/file")
        XCTAssertTrue(expired.folder.contains("T"))
        XCTAssertEqual(try read(expired.folder + "/sub/file", in: history), "first")
        let removed = try XCTUnwrap(plan.state.versions.first { $0.path == "removed" })
        XCTAssertEqual(try read(removed.folder + "/removed", in: history), "extra")
        XCTAssertFalse(FileManager.default.fileExists(atPath: right.appendingPathComponent(DirectorySync.historyName).path))
        let bin = root.appendingPathComponent("mock-trash")
        let pruning = DirectorySync { try FileManager.default.moveItem(at: $0, to: bin) }
        try await pruning.apply(plan, selecting: [], prune: true)
        XCTAssertEqual(try read("mock-trash", in: root), "first")
        XCTAssertEqual(try read("untracked", in: history), "foreign")
        XCTAssertEqual(try preview().expiredVersions, 0)
        XCTAssertEqual(try store.checkpoint(profile).versions.count, 2)
    }

    func testChangingHistoryNeverRedirectsPruningOrTrashesChangedFiles() async throws {
        let first = root.appendingPathComponent("first"), second = root.appendingPathComponent("second")
        for folder in [first, second] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) }
        profile.mode = .mirrorRight
        profile.versionFolder = first
        profile.maximumVersions = 1
        try store.save(profile)
        try write("original", "x", in: right)
        for value in ["second", "third"] {
            try write(value, "x", in: left)
            try await applyPreview()
        }
        let record = try XCTUnwrap(preview().expired.first)
        profile.versionFolder = second
        try store.save(profile)
        XCTAssertEqual(try preview().expiredVersions, 0)
        profile.versionFolder = first
        try store.save(profile)
        let plan = try preview()
        try write("changed", record.folder + "/x", in: first)
        let guarded = DirectorySync { _ in XCTFail("trashed an edited version") }
        do { try await guarded.apply(plan, selecting: [], prune: true); XCTFail("pruned changed history") }
        catch SyncFailure.changed {}
        XCTAssertEqual(try read(record.folder + "/x", in: first), "changed")
        XCTAssertEqual(try store.checkpoint(profile).versions.count, 2)
    }

    func testMissingHistoryDoesNotBlockPruningButSubstitutionsStillDo() async throws {
        for custom in [false, true] {
            let folder = custom ? root.appendingPathComponent("custom") : right.appendingPathComponent(DirectorySync.historyName)
            if custom { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) }
            profile = SyncProfile(name: "Prune", left: left, right: right)
            profile.mode = .mirrorRight
            profile.method = .content
            profile.versionFolder = custom ? folder : nil
            profile.maximumVersions = 1
            try store.save(profile)
            try write("first", "sub/file", in: right)
            for value in ["second", "third", "fourth"] {
                try write(value, "sub/file", in: left)
                try await applyPreview()
            }
            let plan = try preview()
            XCTAssertEqual(plan.expired.count, 2)
            let missing = folder.appendingPathComponent(plan.expired[0].folder)
            let parked = root.appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: missing, to: parked)
            // Even a symlink to the original directory holds the expected file identity.
            // It must never be treated as an already absent record or followed into Trash.
            try FileManager.default.createSymbolicLink(at: missing, withDestinationURL: parked)
            let bin = root.appendingPathComponent(UUID().uuidString)
            let trash = DirectorySync { try FileManager.default.moveItem(at: $0, to: bin) }
            do { try await trash.apply(plan, selecting: [], prune: true); XCTFail("followed a side-loaded history") }
            catch SyncFailure.unsupported {}
            XCTAssertFalse(FileManager.default.fileExists(atPath: bin.path))
            XCTAssertEqual(try read("sub/file", in: parked), "second")
            XCTAssertEqual(try store.checkpoint(profile).versions.count, 3)
            try FileManager.default.removeItem(at: missing)
            try await trash.apply(preview(), selecting: [], prune: true)
            XCTAssertEqual(try String(contentsOf: bin, encoding: .utf8), "first")
            XCTAssertEqual(try read("sub/file", in: parked), "second")
            let remaining = try preview()
            XCTAssertEqual(remaining.expiredVersions, 0)
            XCTAssertEqual(remaining.state.versions.count, 1)
            let kept = try XCTUnwrap(remaining.state.versions.first)
            XCTAssertEqual(try read(kept.folder + "/sub/file", in: folder), "third")
        }
    }

    func testDestructivePoliciesRejectHardLinksAndChangedTargetsBeforeAnyWrite() async throws {
        profile.mode = .mirrorRight
        let guarded = DirectorySync { _ in XCTFail("trashed an unverified target") }
        try write("addition", "added", in: left)
        try write("old", "extra", in: right)
        try FileManager.default.linkItem(at: right.appendingPathComponent("extra"), to: root.appendingPathComponent("alias"))
        for policy in [SyncRecoveryPolicy.trash, .permanent] {
            profile.recoveryPolicy = policy
            do { try await guarded.apply(preview(), selecting: ["extra", "added"]); XCTFail("accepted hard link") }
            catch SyncFailure.hardLinkedTarget {}
            XCTAssertEqual(try read("extra", in: right), "old")
            XCTAssertFalse(FileManager.default.fileExists(atPath: right.appendingPathComponent("added").path))
        }
    }

    func testHistoryCannotOverlapRootsOrStoreOrChangeAfterSaveOrPreview() async throws {
        profile.mode = .mirrorRight
        try write("keep", "remove", in: right)
        try write("addition", "add", in: left)
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: right)
        for url in [root, left, right, right.appendingPathComponent("nested"), store.directory,
                    store.directory.appendingPathComponent("nested"), link, root.appendingPathComponent("missing")] {
            profile.versionFolder = url
            XCTAssertThrowsError(try preview())
            XCTAssertThrowsError(try store.save(profile))
        }
        let history = root.appendingPathComponent("history")
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: false)
        profile.versionFolder = history
        try store.save(profile)
        let stale = try preview()
        try FileManager.default.moveItem(at: history, to: root.appendingPathComponent("original"))
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: false)
        XCTAssertThrowsError(try preview())
        do { try await engine.apply(stale, selecting: ["add", "remove"]); XCTFail("used a new history") }
        catch SyncFailure.unsafeHistory {}
        XCTAssertEqual(try read("remove", in: right), "keep")
        XCTAssertFalse(FileManager.default.fileExists(atPath: right.appendingPathComponent("add").path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: history.path).isEmpty)
    }

    func testResavedPolicyInvalidatesDestructivePreviewAndReplacedRootIsRefused() async throws {
        profile.mode = .mirrorRight
        profile.recoveryPolicy = .permanent
        try store.save(profile)
        try write("keep", "remove", in: right)
        let plan = try preview()
        profile.recoveryPolicy = .versioning
        try store.save(profile)
        do { try await engine.apply(plan, selecting: ["remove"]); XCTFail("applied stale policy") }
        catch SyncFailure.changed {}
        XCTAssertEqual(try read("remove", in: right), "keep")
        try FileManager.default.moveItem(at: right, to: root.appendingPathComponent("prior"))
        try FileManager.default.createDirectory(at: right, withIntermediateDirectories: false)
        XCTAssertThrowsError(try preview()) { XCTAssertEqual($0 as? SyncFailure, .unsafeRoots) }
    }

    func testDefaultHistoryAppearingAfterPreviewIsNotTrusted() async throws {
        profile.mode = .mirrorRight
        try write("keep", "remove", in: right)
        let stale = try preview()
        try FileManager.default.createDirectory(at: right.appendingPathComponent(DirectorySync.historyName),
                                                withIntermediateDirectories: false)
        do { try await engine.apply(stale, selecting: ["remove"]); XCTFail("used unexpected history") }
        catch SyncFailure.unsafeHistory {}
        XCTAssertEqual(try read("remove", in: right), "keep")
    }

    func testTrashPolicyUsesOriginalNamesForReplacementsRemovalsAndEmptyFolders() async throws {
        profile.mode = .mirrorRight
        profile.recoveryPolicy = .trash
        try store.save(profile)
        let bin = root.appendingPathComponent("mock-trash")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: false)
        let trash = DirectorySync { try FileManager.default.moveItem(at: $0, to: bin.appendingPathComponent($0.lastPathComponent)) }
        try write("new", "file", in: left)
        try write("old", "file", in: right)
        try write("extra", "folder/extra", in: right)
        let plan = try preview()
        do { try await trash.apply(plan, selecting: ["folder"]); XCTFail("trashed unchecked child") }
        catch SyncFailure.changed {}
        XCTAssertEqual(try read("folder/extra", in: right), "extra")
        try await trash.apply(plan, selecting: ["file", "folder", "folder/extra"])
        XCTAssertEqual(try read("file", in: right), "new")
        XCTAssertEqual(try read("file", in: bin), "old")
        XCTAssertEqual(try read("extra", in: bin), "extra")
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: bin.appendingPathComponent("folder").path).isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: right.path), ["file"])
        XCTAssertTrue(try store.checkpoint(profile).versions.isEmpty)
    }

    func testTrashFailureRollsBackSwapAndDoesNotAdvanceCheckpoint() async throws {
        profile.recoveryPolicy = .trash
        try twoWay()
        try write("before", "item", in: left)
        try await applyPreview()
        let previous = try store.checkpoint(profile)
        try write("after", "item", in: left)
        let trash = DirectorySync { _ in throw CocoaError(.fileWriteNoPermission) }
        do { try await trash.apply(preview(), selecting: ["item"]); XCTFail("ignored Trash failure") }
        catch CocoaError.fileWriteNoPermission {}
        XCTAssertEqual(try read("item", in: right), "before")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: right.path), ["item"])
        XCTAssertEqual(try store.checkpoint(profile).revision, previous.revision)
        try FileManager.default.removeItem(at: left.appendingPathComponent("item"))
        do { try await trash.apply(preview(), selecting: ["item"]); XCTFail("fell back to permanent deletion") }
        catch CocoaError.fileWriteNoPermission {}
        XCTAssertEqual(try read("item", in: right), "before")
    }

    func testFailedTrashKeepsBothChangedDestinationAndRecovery() async throws {
        profile.recoveryPolicy = .trash
        profile.mode = .mirrorRight
        try write("new", "file", in: left)
        try write("old", "file", in: right)
        let file = right.appendingPathComponent("file")
        let trash = DirectorySync { _ in
            try Data("edited after swap".utf8).write(to: file)
            throw CocoaError(.fileWriteNoPermission)
        }
        do { try await trash.apply(preview(), selecting: ["file"]); XCTFail("lost original") }
        catch SyncFailure.recoveryKept(let path) {
            XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "old")
        }
        XCTAssertEqual(try read("file", in: right), "edited after swap")
        for mode in SyncMode.allCases {
            profile.mode = mode
            try store.save(profile)
            let plan = try preview()
            XCTAssertEqual(plan.rows.map(\.path), ["file"], mode.rawValue)
            XCTAssertTrue(plan.containsStaging)
        }
        profile.mode = .updateLeft
        try store.save(profile)
        try write("ordinary", "addition", in: right)
        let result = await SyncRunner(store: store).run(name: profile.name)
        XCTAssertEqual(result, .failure(.needsReview))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: left.path), ["file"])
        let manual = try preview()
        try await trash.apply(manual, selecting: Set(manual.rows.filter { !$0.replacesOrRemoves }.map(\.path)))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: left.path).sorted(), ["addition", "file"])
    }

    func testStagingProtectsAncestorsOnEitherSideAndLeavesSimilarNamesSelectable() async throws {
        for (index, side) in [left, right].enumerated() {
            let parent = "nested-\(index)"
            let staged = parent + "/sub/.wsc-sync-" + UUID().uuidString
            try write("private", staged + "/recovery", in: side)
            try write("normal", ".wsc-sync-user-\(index).txt", in: side)
            profile.mode = index == 0 ? .mirrorLeft : .mirrorRight
            let plan = try preview()
            XCTAssertTrue(plan.containsStaging)
            XCTAssertFalse(plan.rows.contains { $0.path.hasPrefix(staged) })
            for path in [parent, parent + "/sub"] {
                XCTAssertEqual(plan.rows.first { $0.path == path }?.action, .skip)
            }
            XCTAssertTrue(plan.rows.contains { $0.path == ".wsc-sync-user-\(index).txt" })
            let inside = SyncProfile(name: "Inside", left: side.appendingPathComponent(staged),
                                     right: index == 0 ? right : left)
            XCTAssertThrowsError(try engine.preview(inside, store: store))
        }
    }

    func testPermanentOnlyRemovesConfirmedUnchangedTargets() async throws {
        profile.mode = .mirrorLeft
        profile.recoveryPolicy = .permanent
        try store.save(profile)
        try write("old", "file", in: left)
        try write("new", "file", in: right)
        try write("keep", "folder/child", in: left)
        try write("remove", "extra", in: left)
        let stale = try preview()
        try write("changed", "extra", in: left)
        do { try await engine.apply(stale, selecting: ["file", "extra"]); XCTFail("accepted changed target") }
        catch SyncFailure.changed {}
        XCTAssertEqual(try read("file", in: left), "old")
        try await applyPreview(["file", "extra"])
        XCTAssertEqual(try read("file", in: left), "new")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: left.path).sorted(), ["file", "folder"])
        do { try await applyPreview(["folder"]); XCTFail("removed unchecked child") }
        catch is CorePOSIXError {}
        XCTAssertEqual(try read("folder/child", in: left), "keep")
        XCTAssertTrue(try store.checkpoint(profile).versions.isEmpty)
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
