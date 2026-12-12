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
        let dirty = try await snapshot()
        for state in [clean, dirty] {
            do {
                try await repo.switchBranch(target, in: state, stash: false, admission: admission)
                XCTFail("Unconfirmed switch")
            } catch GitError.unsafeSwitch {}
        }
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("tracked")), "my edits")
        try await repo.switchBranch(target, in: dirty, stash: true, admission: admission)
        let after = try await snapshot()
        XCTAssertEqual(after.branch, "feature/test")
        XCTAssertEqual(after.changes, 0)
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
            try await repo.switchBranch(XCTUnwrap(targets.first), in: current, stash: false, admission: admission)
            XCTFail("Should not switch over a rename")
        } catch GitError.unsafeSwitch {}
        XCTAssertEqual(try git("branch", "--show-current"), "main\n")
    }

    func testBranchAlreadyCheckedOutDoesNotStashChanges() async throws {
        try setupRepository()
        try git("worktree", "add", "-q", "secondary", "feature/test")
        try write("tracked", "unsaved work")
        let dirty = try await snapshot()
        let branches = try await repo.branches(in: dirty)
        let target = try XCTUnwrap(branches.first { $0.name == "feature/test" })
        XCTAssertTrue(target.checkedOut)
        do {
            try await repo.switchBranch(target, in: dirty, stash: true, admission: admission)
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
        try await repo.switchBranch(XCTUnwrap(remotes.first), in: state, stash: false, admission: admission)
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
        do {
            try await repo.switchBranch(XCTUnwrap(branches.first), in: state, stash: true, admission: admission)
            XCTFail("Repository filter should prevent switching")
        } catch GitError.unsafeSwitch {}
        XCTAssertEqual(before, try Data(contentsOf: index))
        for marker in ["monitor-ran", "filter-ran"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(marker).path))
        }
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
            try await repo.switchBranch(XCTUnwrap(branches.first), in: state, stash: false, admission: admission)
            XCTFail("Overwriting an ignored file was allowed")
        } catch GitError.switchFailed {}
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("ignored")), "precious")
    }
}
