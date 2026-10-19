import Darwin
import Foundation
import XCTest
@testable import WscommanderCore

final class DirectoryTreeTests: XCTestCase {
    func testExpansionIsLazySortedAndCanBeCollapsed() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["dir10", "dir2", ".hidden"] {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(name, isDirectory: true),
                withIntermediateDirectories: true
            )
        }
        var tree = try DirectoryTree(root: root)

        XCTAssertNil(tree.root.children)
        XCTAssertTrue(try tree.expand(at: root))
        XCTAssertEqual(tree.root.children?.map(\.name), ["dir2", "dir10"])
        XCTAssertTrue(tree.root.isExpanded)
        XCTAssertTrue(tree.collapse(at: root))
        XCTAssertFalse(tree.root.isExpanded)
        XCTAssertNotNil(tree.root.children)
    }

    func testHiddenDirectoryOptionAndSymlinkedDirectoryLeaf() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let hidden = root.appendingPathComponent(".hidden", isDirectory: true)
        let visible = root.appendingPathComponent("visible", isDirectory: true)
        try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: visible, withIntermediateDirectories: true)
        let link = root.appendingPathComponent("linked-directory")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: visible)

        var tree = try DirectoryTree(root: root)
        try tree.expand(at: root)
        XCTAssertEqual(tree.root.children?.map(\.name), ["linked-directory", "visible"])
        let linkNode = try XCTUnwrap(tree.node(at: link))
        XCTAssertTrue(linkNode.isSymlink)
        XCTAssertFalse(linkNode.canExpand)
        XCTAssertNil(linkNode.children)
        XCTAssertFalse(try tree.expand(at: link))

        var showHiddenTree = try DirectoryTree(root: root, showsHiddenDirectories: true)
        try showHiddenTree.expand(at: root)
        XCTAssertTrue(showHiddenTree.root.children?.contains { $0.name == ".hidden" } == true)
    }

    func testRevealExpandsAncestorsToTheRequestedNode() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = root.appendingPathComponent("parent", isDirectory: true)
        let child = parent.appendingPathComponent("child", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        var tree = try DirectoryTree(root: root)

        XCTAssertTrue(try tree.reveal(child))
        XCTAssertTrue(tree.root.isExpanded)
        XCTAssertTrue(tree.node(at: parent)?.isExpanded == true)
        XCTAssertFalse(tree.node(at: child)?.isExpanded ?? true)
        XCTAssertFalse(try tree.reveal(URL(fileURLWithPath: "/outside")))
    }

    func testUnreadableDirectoryIsMarkedWithoutFailingExpansion() throws {
        guard geteuid() != 0 else { throw XCTSkip("Root can traverse directories regardless of mode bits.") }
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let blocked = root.appendingPathComponent("blocked", isDirectory: true)
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: blocked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blocked.path) }
        var tree = try DirectoryTree(root: root)
        try tree.expand(at: root)

        XCTAssertTrue(try tree.expand(at: blocked))
        XCTAssertTrue(tree.node(at: blocked)?.isUnreadable == true)
        XCTAssertEqual(tree.node(at: blocked)?.children, [])
    }

    func testExpansionObservesTaskCancellation() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let task = Task {
            var tree = try DirectoryTree(root: root)
            withUnsafeCurrentTask { currentTask in
                currentTask?.cancel()
            }
            try tree.expand(at: root)
        }
        do {
            try await task.value
            XCTFail("Tree expansion should observe cancellation.")
        } catch is CancellationError {}
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
