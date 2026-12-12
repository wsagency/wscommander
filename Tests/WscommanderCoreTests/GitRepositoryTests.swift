import Foundation
import XCTest
@testable import WscommanderCore

final class GitRepositoryTests: XCTestCase {
    private let repo = GitRepository()
    private let admission = OperationAdmissionOrder()
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func git(_ args: String...) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.environment = ["HOME": root.path, "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1",
                               "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CEILING_DIRECTORIES": root.deletingLastPathComponent().path]
        process.arguments = ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                             "-c", "core.hooksPath=/dev/null"] + args
        process.currentDirectoryURL = root
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw GitError.unavailable }
        return String(decoding: output, as: UTF8.self)
    }

    private func write(_ file: String, _ contents: String) throws {
        try Data(contents.utf8).write(to: root.appendingPathComponent(file))
    }

    private func setupRepository() throws {
        try git("init", "-q", "-b", "main")
        try write("tracked", "original")
        try write(".gitignore", "excluded/\nignored\n")
        try git("add", ".")
        try git("commit", "-qm", "initial")
        try git("branch", "feature/test")
    }

    private func snapshot() async throws -> GitSnapshot {
        let value = try await repo.inspect(root)
        return try XCTUnwrap(value)
    }

    func testPorcelainV2WithRenameConflictWhitespaceAndDetachedHead() throws {
        let data = Data(("# branch.oid abc1234\0# branch.head (detached)\0# branch.ab +4 -3\0"
                         + "2 R. N... a b c d e R100 new name\0? old name\0"
                         + "u UU N... a b c d e f g conflict\0?  führend\nend\0! cache/\0").utf8)
        let result = try GitSnapshot.parse(data, root: root, directory: root, info: stat(), writable: true)
        XCTAssertNil(result.branch)
        XCTAssertEqual(result.ahead, 4)
        XCTAssertEqual(result.behind, 3)
        XCTAssertEqual(result.changes, 3)
        XCTAssertEqual(result.badges, ["new name": .staged, "conflict": .conflict, " führend\nend": .untracked, "cache": .ignored])
        XCTAssertFalse(result.canSwitch)
        XCTAssertThrowsError(try GitSnapshot.parse(data.dropLast(), root: root, directory: root, info: stat(), writable: true))
    }

    func testNestedDiscoveryAndIgnoredDirectory() async throws {
        let outside = try await repo.inspect(root)
        XCTAssertNil(outside)
        try setupRepository()
        try write("tracked", "changed")
        try write("ignored", "ignore")
        try write("new", "stage")
        try git("add", "new")
        for dir in ["sub", "excluded"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(dir), withIntermediateDirectories: false)
            try write("\(dir)/test", "example")
        }
        let status = try await snapshot()
        XCTAssertEqual(status.changes, 3)
        XCTAssertEqual(status.badges, ["tracked": .modified, "ignored": .ignored, "new": .staged, "sub": .untracked, "excluded": .ignored])
        let nested = try await repo.inspect(root.appendingPathComponent("sub"))
        XCTAssertEqual(nested?.root.path, root.path)
        XCTAssertEqual(nested?.badges, ["test": .untracked])
        let excluded = try await repo.inspect(root.appendingPathComponent("excluded"))
        XCTAssertEqual(excluded?.badge(for: "test"), .ignored)
        XCTAssertNil(excluded?.badge(for: ".."))
    }

    func testLinkedWorktreeIsReadOnlyAndAutomationExposesOnlySummary() async throws {
        try setupRepository()
        try git("worktree", "add", "-q", "--detach", "secondary", "HEAD")
        let linked = try await repo.inspect(root.appendingPathComponent("secondary"))
        let state = try XCTUnwrap(linked)
        XCTAssertNil(state.branch)
        XCTAssertFalse(state.canSwitch)
        var pane = try await FakeAutomationHost().workspaceState().left
        XCTAssertNil(pane.json["git"])
        pane.git = state
        XCTAssertEqual(pane.json["git"], ["oid": .string(state.oid), "changes": .int(0)])
    }

    func testStaleAndDirtySwitchRefusedUntilExplicitStash() async throws {
        try setupRepository()
        let clean = try await snapshot()
        let branches = try await repo.branches(in: clean)
        let target = try XCTUnwrap(branches.first { $0.name == "feature/test" })
        try write("tracked", "my edits")
        try write("untracked", "my new file")
        try write("ignored", "unrelated ignored file")
        let dirty = try await snapshot()
        for state in [clean, dirty] {
            do {
                try await repo.switchBranch(target, in: state, stash: nil, admission: admission)
                XCTFail("Unconfirmed switch")
            } catch GitError.unsafeSwitch {}
        }
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("tracked")), "my edits")
        try await repo.switchBranch(target, in: dirty, stash: repo.prepareStash(in: dirty), admission: admission)
        let after = try await snapshot()
        XCTAssertEqual(after.branch, "feature/test")
        XCTAssertEqual(after.changes, 0)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("ignored")), "unrelated ignored file")
        XCTAssertEqual(try git("show", "stash:tracked"), "my edits")
        XCTAssertEqual(try git("show", "stash^3:untracked"), "my new file")
    }

    func testOverlappingRenamePreventsCheckout() async throws {
        try setupRepository()
        let current = try await snapshot()
        let targets = try await repo.branches(in: current)
        let id = UUID()
        try admission.beginInteractiveRename(id, source: .local(root.appendingPathComponent("tracked")), name: "target")
        defer { admission.release(id) }
        do {
            try await repo.switchBranch(XCTUnwrap(targets.first), in: current, stash: nil, admission: admission)
            XCTFail("Should not switch over a rename")
        } catch GitError.unsafeSwitch {}
        XCTAssertEqual(try git("branch", "--show-current"), "main\n")
    }

    func testBranchAlreadyCheckedOutDoesNotStashChanges() async throws {
        try setupRepository()
        try git("worktree", "add", "-q", "excluded/secondary", "feature/test")
        try write("tracked", "unsaved work")
        let dirty = try await snapshot()
        let branches = try await repo.branches(in: dirty)
        let target = try XCTUnwrap(branches.first { $0.name == "feature/test" })
        XCTAssertTrue(target.checkedOut)
        let confirmation = try await repo.prepareStash(in: dirty)
        do {
            try await repo.switchBranch(target, in: dirty, stash: confirmation, admission: admission)
            XCTFail("Should not stash for a branch in another worktree")
        } catch GitError.unsafeSwitch {}
        XCTAssertEqual(try git("stash", "list"), "")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("tracked")), "unsaved work")
    }

    func testRemoteTrackingAndHooksDisabled() async throws {
        try setupRepository()
        try git("remote", "add", "upstream", "https://example.invalid/repo")
        try git("update-ref", "refs/remotes/upstream/topic", "HEAD")
        try git("symbolic-ref", "refs/remotes/upstream/HEAD", "refs/remotes/upstream/topic")
        try write(".git/hooks/post-checkout", "#!/bin/sh\ntouch post-checkout-ran\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent(".git/hooks/post-checkout").path)
        let state = try await snapshot()
        let remotes = try await repo.branches(in: state).filter(\.remote)
        XCTAssertEqual(remotes.map(\.name), ["upstream/topic"])
        try await repo.switchBranch(XCTUnwrap(remotes.first), in: state, stash: nil, admission: admission)
        XCTAssertEqual(try git("branch", "--show-current"), "topic\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("post-checkout-ran").path))
    }

    func testUntrustedFilterAndMonitorNeverRun() async throws {
        try setupRepository()
        try write(".gitattributes", "tracked filter=unsafe\n")
        try write("tracked", "changed")
        try git("config", "core.fsmonitor", "touch monitor-ran")
        try git("config", "filter.unsafe.clean", "touch filter-ran; cat")
        let index = root.appendingPathComponent(".git/index")
        let before = try Data(contentsOf: index)
        let state = try await snapshot()
        let branches = try await repo.branches(in: state)
        let confirmation = try await repo.prepareStash(in: state)
        do {
            try await repo.switchBranch(XCTUnwrap(branches.first), in: state, stash: confirmation, admission: admission)
            XCTFail("Repository filter should prevent switching")
        } catch GitError.unsafeSwitch {}
        XCTAssertEqual(before, try Data(contentsOf: index))
        for marker in ["monitor-ran", "filter-ran"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(marker).path))
        }
    }

    private func assertStashRefused(_ state: GitSnapshot, confirmation: GitStashConfirmation) async throws {
        let branches = try await repo.branches(in: state)
        let target = try XCTUnwrap(branches.first { $0.name == "feature/test" })
        let index = root.appendingPathComponent(".git/index")
        let indexBefore = try Data(contentsOf: index)
        do {
            try await repo.switchBranch(target, in: state, stash: confirmation, admission: admission)
            XCTFail("Unsafe stash was accepted")
        } catch GitError.unsafeSwitch {}
        XCTAssertEqual(try Data(contentsOf: index), indexBefore)
        XCTAssertEqual(try git("branch", "--show-current"), "main\n")
        XCTAssertEqual(try git("stash", "list"), "")
    }

    func testStashRefusesIgnoredDescendantOfUnstagedOrStagedDeletion() async throws {
        try setupRepository()
        let tracked = root.appendingPathComponent("tracked")
        try FileManager.default.removeItem(at: tracked)
        try FileManager.default.createDirectory(at: tracked, withIntermediateDirectories: false)
        try write("tracked/ignored", "precious")
        try write("tracked/new", "visible")
        for staged in [false, true] {
            if staged { try git("add", "-u") }
            let state = try await snapshot()
            XCTAssertGreaterThan(state.changes, 0)
            try await assertStashRefused(state, confirmation: repo.prepareStash(in: state))
            XCTAssertEqual(try String(contentsOf: tracked.appendingPathComponent("ignored")), "precious")
            XCTAssertEqual(try String(contentsOf: tracked.appendingPathComponent("new")), "visible")
        }
    }

    func testStashRefusesIgnoredFileAtDeletedTrackedPath() async throws {
        try setupRepository()
        try write("ignored", "committed")
        try git("add", "-f", "ignored")
        try git("commit", "-qm", "track ignored path")
        try git("rm", "-q", "--cached", "ignored")
        try write("ignored", "keep me")
        let state = try await snapshot()
        try await assertStashRefused(state, confirmation: repo.prepareStash(in: state))
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("ignored")), "keep me")
    }

    func testStashRejectsChangedPathsOutsideDisplayedFolderEvenWithSameCount() async throws {
        try setupRepository()
        let sub = root.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: false)
        try write("before", "before")
        let initial = try await repo.inspect(sub)
        let confirmed = try XCTUnwrap(initial)
        let confirmation = try await repo.prepareStash(in: confirmed)
        try FileManager.default.moveItem(at: root.appendingPathComponent("before"), to: root.appendingPathComponent("after"))
        let updated = try await repo.inspect(sub)
        XCTAssertEqual(updated?.changes, confirmed.changes)
        XCTAssertEqual(updated?.badges, confirmed.badges)
        XCTAssertNotEqual(updated, confirmed)
        try await assertStashRefused(confirmed, confirmation: confirmation)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("after")), "before")
    }

    func testStashRejectsSameLengthTrackedEditOutsidePaneAfterConfirmation() async throws {
        try await checkEditAfterConfirmation("tracked")
    }

    func testStashRejectsSameLengthUntrackedEditOutsidePaneAfterConfirmation() async throws {
        try await checkEditAfterConfirmation("untracked")
    }

    private func checkEditAfterConfirmation(_ path: String) async throws {
        try setupRepository()
        let view = root.appendingPathComponent("view")
        try FileManager.default.createDirectory(at: view, withIntermediateDirectories: false)
        try write(path, "before")
        let initial = try await repo.inspect(view)
        let state = try XCTUnwrap(initial)
        XCTAssertTrue(state.badges.isEmpty)
        let confirmation = try await repo.prepareStash(in: state)
        let file = root.appendingPathComponent(path)
        let date = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date)
        try write(path, "after!")
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        let current = try await repo.inspect(view)
        XCTAssertEqual(current, state, "Porcelain alone cannot detect this edit")
        try await assertStashRefused(state, confirmation: confirmation)
        XCTAssertEqual(try String(contentsOf: file), "after!")
    }

    func testConfirmationHashesLinkTextWithoutReadingIgnoredTarget() async throws {
        try setupRepository()
        let folder = root.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try write("ignored", "before")
        let link = folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "../ignored")
        let state = try await snapshot()
        let confirmation = try await repo.prepareStash(in: state)
        try write("ignored", "after!")
        let sameLink = try await repo.prepareStash(in: state)
        XCTAssertEqual(sameLink, confirmation)
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "../missing")
        let danglingLink = try await repo.prepareStash(in: state)
        XCTAssertNotEqual(danglingLink, confirmation)
        try await assertStashRefused(state, confirmation: confirmation)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), "../missing")
    }

    func testStagedRenameMarksBothParentsAndCountsOnce() async throws {
        try setupRepository()
        for folder in ["old", "new"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: false)
        }
        try write("old/moved", "unique contents")
        try write("old/stays", "keep old folder visible")
        try git("add", "old")
        try git("commit", "-qm", "old folder")
        try git("mv", "old/moved", "new/moved")
        let state = try await snapshot()
        XCTAssertEqual(state.changes, 1)
        XCTAssertEqual(state.badges, ["old": .staged, "new": .staged])
    }

    func testLeadingCombiningMarkIsPartOfPathInsteadOfPorcelainSeparator() async throws {
        try setupRepository()
        let name = "\u{301}name"
        try write(name, "untracked")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("sub"), withIntermediateDirectories: false)
        try write("sub/" + name, "staged")
        try git("add", "sub")
        let state = try await snapshot()
        XCTAssertEqual(state.badges, [name: .untracked, "sub": .staged])
        let nested = try await repo.inspect(root.appendingPathComponent("sub"))
        XCTAssertEqual(nested?.badges, [name: .staged])
    }

    func testIgnoredCollisionDoesNotReplaceFile() async throws {
        try setupRepository()
        try git("switch", "-q", "feature/test")
        try write("ignored", "committed")
        try git("add", "-f", "ignored")
        try git("commit", "-qm", "track ignored file")
        try git("switch", "-q", "main")
        try write("ignored", "precious")
        let state = try await snapshot()
        let branches = try await repo.branches(in: state)
        do {
            try await repo.switchBranch(XCTUnwrap(branches.first), in: state, stash: nil, admission: admission)
            XCTFail("Overwriting an ignored file was allowed")
        } catch GitError.switchFailed {}
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("ignored")), "precious")
    }
}

extension GitRepositoryTests {
    func testReviewDistinguishesIndexWorkingTreeAndUntrackedLiteralPaths() async throws {
        try setupRepository()
        try write("tracked", "staged\n")
        try git("add", "tracked")
        try write("tracked", "working\n")
        let name = "-:[a] \nfile"
        try write(name, "new\n")
        try write("ignored", "ignored")
        let state = try await snapshot()
        let index = try Data(contentsOf: root.appendingPathComponent(".git/index"))
        let changes = try await repo.reviewChanges(in: state)
        XCTAssertEqual(changes.count, 3)
        let staged = try XCTUnwrap(changes.first { $0.scope == .staged })
        let working = try XCTUnwrap(changes.first { $0.scope == .unstaged })
        let untracked = try XCTUnwrap(changes.first { $0.scope == .untracked })
        XCTAssertEqual(untracked.path, name)
        let a = try await repo.reviewDiff(staged, in: state)
        let b = try await repo.reviewDiff(working, in: state)
        let c = try await repo.reviewDiff(untracked, in: state)
        XCTAssertEqual(a, [.init(kind: .changed, left: "original ␄", right: "staged")])
        XCTAssertEqual(b, [.init(kind: .changed, left: "staged", right: "working")])
        XCTAssertEqual(c, [.init(kind: .inserted, left: nil, right: "new")])
        let files = try await repo.repositoryFiles(in: state)
        XCTAssertEqual(files.map(\.path), [".gitignore", "tracked"])
        let d = try await repo.reviewDiff(XCTUnwrap(files.last), in: state)
        XCTAssertEqual(d, b)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(".git/index")), index)
    }

    func testReviewHistoryBlameAndStashIncludingUntracked() async throws {
        try setupRepository()
        try write("tracked", "next\n")
        try git("commit", "-qam", "second")
        try write("tracked", "stashed\n")
        try write("new", "extra\n")
        try git("stash", "push", "-qu")
        let state = try await snapshot()
        let revisions = try await repo.revisions(in: state, stashes: false)
        XCTAssertEqual(revisions.map(\.subject), ["second", "initial"])
        let initial = try await repo.revisionFiles(XCTUnwrap(revisions.last), in: state)
        let original = try XCTUnwrap(initial.first { $0.path == "tracked" })
        let blame = try await repo.blame(original, in: state)
        XCTAssertEqual(blame.first?.oid, revisions.last?.oid)
        XCTAssertEqual(blame.first?.text, "original")
        XCTAssertEqual(blame.first?.author, "Fixture")
        let latest = try await repo.revisionFiles(XCTUnwrap(revisions.first), in: state)
        let diff = try await repo.reviewDiff(XCTUnwrap(latest.first), in: state)
        XCTAssertEqual(diff.first?.right, "next")
        let stashes = try await repo.revisions(in: state, stashes: true)
        let stash = try await repo.revisionFiles(XCTUnwrap(stashes.first), in: state)
        XCTAssertEqual(Set(stash.map(\.path)), ["tracked", "new"])
        let saved = try await repo.reviewDiff(XCTUnwrap(stash.first { $0.path == "tracked" }), in: state)
        XCTAssertEqual(saved.first?.right, "stashed")
        XCTAssertEqual(try git("rev-parse", "refs/stash").trimmingCharacters(in: .newlines), stashes.first?.oid)
        XCTAssertEqual(try git("status", "--porcelain"), "")
        do {
            _ = try await repo.workingURL(original, in: state)
            XCTFail("Historical rows must not open the current working copy")
        } catch GitError.unavailable {}
    }

    func testReviewAlignsConflictStagesWithoutResolving() async throws {
        try setupRepository()
        try write("tracked", "ours\n")
        try git("commit", "-qam", "ours")
        try git("switch", "-q", "feature/test")
        try write("tracked", "theirs\n")
        try git("commit", "-qam", "theirs")
        try git("switch", "-q", "main")
        XCTAssertThrowsError(try git("merge", "--no-edit", "feature/test"))
        let state = try await snapshot()
        let changes = try await repo.reviewChanges(in: state)
        let conflict = try XCTUnwrap(changes.first { $0.scope == .conflict })
        let rows = try await repo.reviewConflict(conflict, in: state)
        XCTAssertEqual(rows.first?.base, "original ␄")
        XCTAssertEqual(rows.first?.ours, "ours")
        XCTAssertEqual(rows.first?.theirs, "theirs")
        XCTAssertEqual(try git("ls-files", "-u").split(separator: "\n").count, 3)
    }

    func testReviewRefusesSymlinksBinaryAndOversizedContent() async throws {
        try setupRepository()
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("link").path,
                                                  withDestinationPath: "tracked")
        try write("binary", "a\0b")
        try write("large", String(repeating: "a", count: 2 * 1024 * 1024 + 1))
        let state = try await snapshot()
        let changes = try await repo.reviewChanges(in: state)
        XCTAssertEqual(changes.count, 3)
        for file in changes {
            do {
                _ = try await repo.reviewDiff(file, in: state)
                XCTFail("Unexpected content")
            } catch GitError.unavailable { XCTAssertEqual(file.path, "link") }
            catch FileComparisonError.invalidText { XCTAssertEqual(file.path, "binary") }
            catch FileComparisonError.textTooLarge { XCTAssertEqual(file.path, "large") }
        }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await self.repo.reviewChanges(in: state)
        }
        do { _ = try await cancelled.value; XCTFail("Cancelled read succeeded") } catch is CancellationError {}
    }

    func testReviewUnbornHeadDeletionAndAbsentStash() async throws {
        try git("init", "-q", "-b", "main")
        try write("note", "first\n")
        try git("add", "note")
        let initial = try await snapshot()
        let commits = try await repo.revisions(in: initial, stashes: false)
        let stashes = try await repo.revisions(in: initial, stashes: true)
        XCTAssertTrue(commits.isEmpty)
        XCTAssertTrue(stashes.isEmpty)
        let staged = try await repo.reviewChanges(in: initial)
        let added = try await repo.reviewDiff(XCTUnwrap(staged.first), in: initial)
        XCTAssertEqual(added, [.init(kind: .inserted, left: nil, right: "first")])
        try git("commit", "-qm", "initial")
        try FileManager.default.removeItem(at: root.appendingPathComponent("note"))
        let state = try await snapshot()
        let changes = try await repo.reviewChanges(in: state)
        let deleted = try await repo.reviewDiff(XCTUnwrap(changes.first), in: state)
        XCTAssertEqual(deleted, [.init(kind: .deleted, left: "first", right: nil)])
        let tracked = try await repo.repositoryFiles(in: state)
        XCTAssertEqual(tracked, changes)
        let repositoryDiff = try await repo.reviewDiff(XCTUnwrap(tracked.first), in: state)
        XCTAssertEqual(repositoryDiff, deleted)
    }

    func testReviewRepositoryFilesPreserveAllConflictSides() async throws {
        try git("init", "-q", "-b", "main")
        for path in ["both", "ours", "theirs"] { try write(path, "base\n") }
        try git("add", ".")
        try git("commit", "-qm", "base")
        try git("branch", "topic")
        for (branch, deleted, modified, text) in [("main", "theirs", "ours", "left"), ("topic", "ours", "theirs", "right")] {
            try git("switch", "-q", branch)
            try FileManager.default.removeItem(at: root.appendingPathComponent(deleted))
            for path in ["both", "added", modified] { try write(path, text + "\n") }
            try git("add", "-A")
            try git("commit", "-qm", text)
        }
        try git("switch", "-q", "main")
        XCTAssertThrowsError(try git("merge", "--no-edit", "topic"))
        let state = try await snapshot()
        let index = try Data(contentsOf: root.appendingPathComponent(".git/index"))
        let tracked = try await repo.repositoryFiles(in: state)
        let changed = try await repo.reviewChanges(in: state)
        XCTAssertEqual(tracked, changed)
        XCTAssertEqual(tracked.map(\.path), ["added", "both", "ours", "theirs"])
        for file in tracked {
            XCTAssertEqual(file.scope, .conflict)
            let rows = try await repo.reviewConflict(file, in: state)
            XCTAssertEqual(rows.count, 1)
            XCTAssertEqual(rows.first?.base, file.path == "added" ? nil : "base")
            XCTAssertEqual(rows.first?.ours, file.path == "theirs" ? nil : "left")
            XCTAssertEqual(rows.first?.theirs, file.path == "ours" ? nil : "right")
        }
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(".git/index")), index)
    }

    func testReviewCaseOnlyRenameDoesNotOpenDeletedOrStaleSpelling() async throws {
        try setupRepository()
        let original = try await snapshot()
        let files = try await repo.repositoryFiles(in: original)
        let stale = try XCTUnwrap(files.first { $0.path == "tracked" })
        try git("mv", "tracked", "intermediate")
        try git("mv", "intermediate", "Tracked")
        let current = try await snapshot()
        let changes = try await repo.reviewChanges(in: current)
        let deleted = try XCTUnwrap(changes.first { $0.path == "tracked" && $0.status == "D" })
        let added = try XCTUnwrap(changes.first { $0.path == "Tracked" && $0.status == "A" })
        let actual = try await repo.workingURL(added, in: current)
        XCTAssertEqual(actual.lastPathComponent, "Tracked")
        for file in [deleted, stale] {
            do {
                _ = try await repo.workingURL(file, in: current)
                XCTFail("Opened the renamed file using its old spelling")
            } catch GitError.unavailable {}
        }
        let deletion = try await repo.reviewDiff(deleted, in: current)
        XCTAssertEqual(deletion.first?.kind, .deleted)
    }

    func testReviewRejectsReplacedParentBeforeReadingWorkingFile() async throws {
        try setupRepository()
        let parent = root.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        try write("sub/tracked", "nested")
        let state = try await snapshot()
        let files = try await repo.reviewChanges(in: state)
        let file = try XCTUnwrap(files.first)
        try FileManager.default.removeItem(at: parent)
        try FileManager.default.createSymbolicLink(atPath: parent.path, withDestinationPath: ".")
        do {
            _ = try await repo.workingURL(file, in: state)
            XCTFail("Opened a file through a substituted directory")
        } catch GitError.unavailable {}
        do {
            _ = try await repo.reviewDiff(file, in: state)
            XCTFail("Read a file through a substituted directory")
        } catch GitError.unavailable {}
    }

    func testReviewPreservesFinalLFAndCRLF() throws {
        let changes = try FileComparison.gitDiff(Data("a\r\nb".utf8), Data("a\nb\n".utf8))
        XCTAssertEqual(changes.map(\.kind), [.changed, .changed])
        XCTAssertEqual(changes.map(\.left), ["a␍", "b ␄"])
        XCTAssertTrue(try FileComparison.gitDiff(Data(), Data()).isEmpty)
    }
}
