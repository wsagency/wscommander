import Darwin
import Foundation
import XCTest
@testable import WscommanderCore

final class LinkCreationTests: XCTestCase {
    func testCreatesRelativeAndAbsoluteSymbolicLinks() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let targets = root.appendingPathComponent("targets", isDirectory: true)
        let links = root.appendingPathComponent("links", isDirectory: true)
        try FileManager.default.createDirectory(at: targets, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: links, withIntermediateDirectories: true)
        let target = targets.appendingPathComponent("target.txt")
        try Data("target".utf8).write(to: target)

        let relative = try LinkCreation.symbolicLink(to: target, named: "relative", in: links)
        let absolute = try LinkCreation.symbolicLink(
            to: target,
            named: "absolute",
            in: links,
            targetStyle: .absolute
        )

        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: relative.path), "../targets/target.txt")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: absolute.path), target.path)
        XCTAssertEqual(try String(contentsOf: relative, encoding: .utf8), "target")
        XCTAssertEqual(try String(contentsOf: absolute, encoding: .utf8), "target")
    }

    func testCreatesHardLinkOnSameVolume() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.txt")
        try Data("hard link".utf8).write(to: source)

        let destination = try LinkCreation.hardLink(to: source, named: "linked.txt", in: root)
        var sourceInfo = stat()
        var destinationInfo = stat()
        XCTAssertEqual(lstat(source.path, &sourceInfo), 0)
        XCTAssertEqual(lstat(destination.path, &destinationInfo), 0)
        XCTAssertEqual(sourceInfo.st_ino, destinationInfo.st_ino)
        XCTAssertEqual(try Data(contentsOf: destination), Data("hard link".utf8))
    }

    func testLinkConflictsAndInvalidNamesAreRejectedWithoutOverwrite() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("target.txt")
        try Data("keep".utf8).write(to: target)

        XCTAssertThrowsError(try LinkCreation.symbolicLink(to: target, named: "target.txt", in: root)) { error in
            XCTAssertTrue(error is LinkCreationError)
        }
        XCTAssertThrowsError(try LinkCreation.hardLink(to: target, named: "target.txt", in: root)) { error in
            XCTAssertTrue(error is LinkCreationError)
        }
        XCTAssertThrowsError(try LinkCreation.symbolicLink(to: target, named: "../escape", in: root)) { error in
            XCTAssertTrue(error is LinkCreationError)
        }
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "keep")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("escape").path))
    }

    func testHardLinkRejectsSymbolicLinkSourceAndInvalidParent() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("target.txt")
        try Data("target".utf8).write(to: target)
        let sourceLink = root.appendingPathComponent("source-link")
        try FileManager.default.createSymbolicLink(at: sourceLink, withDestinationURL: target)

        XCTAssertThrowsError(try LinkCreation.hardLink(to: sourceLink, named: "hard-link", in: root)) { error in
            guard let linkError = error as? LinkCreationError,
                  case .sourceIsNotRegularFile = linkError else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertThrowsError(try LinkCreation.symbolicLink(to: target, named: "link", in: target)) { error in
            guard let linkError = error as? LinkCreationError,
                  case .parentIsNotDirectory = linkError else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
