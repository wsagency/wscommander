import Foundation
import XCTest
@testable import WscommanderCore

final class FileAttributesEditingTests: XCTestCase {
    func testPermissionMasksSetAndClearOnlySelectedBits() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("permissions.txt")
        try Data("permissions".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)

        let change = FileAttributeChanges(permissions: PermissionBitChange(setMask: 0o001, clearMask: 0o040))
        let report = try FileAttributesEditing.apply(to: [file], changes: change)
        let snapshot = try FileAttributesEditing.read(file)

        XCTAssertTrue(report.outcomes[0].succeeded)
        XCTAssertEqual(snapshot.permissions & 0o777, 0o601)
    }

    func testModificationAndCreationDatesRoundTrip() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("dates.txt")
        try Data("dates".utf8).write(to: file)
        let modification = Date(timeIntervalSince1970: 1_700_000_000.25)
        let creation = Date(timeIntervalSince1970: 1_600_000_000.5)

        let report = try FileAttributesEditing.apply(
            to: [file],
            changes: FileAttributeChanges(modificationDate: modification, creationDate: creation)
        )
        let snapshot = try FileAttributesEditing.read(file)

        XCTAssertTrue(report.outcomes[0].errors.isEmpty, report.outcomes[0].errors.joined(separator: ", "))
        XCTAssertEqual(snapshot.modificationDate.timeIntervalSince1970, modification.timeIntervalSince1970, accuracy: 1)
        XCTAssertEqual(snapshot.creationDate.timeIntervalSince1970, creation.timeIntervalSince1970, accuracy: 1)
    }

    func testFinderHiddenAndLockedFlagsCanBeReadAndCleared() throws {
        let directory = try makeTemporaryDirectory()
        defer {
            let children = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for child in children {
                _ = try? FileAttributesEditing.apply(
                    to: [child],
                    changes: FileAttributeChanges(hidden: false, locked: false)
                )
            }
            try? FileManager.default.removeItem(at: directory)
        }
        let file = directory.appendingPathComponent("flags.txt")
        try Data("flags".utf8).write(to: file)

        let report = try FileAttributesEditing.apply(
            to: [file],
            changes: FileAttributeChanges(hidden: true, locked: true)
        )
        XCTAssertTrue(report.outcomes[0].errors.isEmpty, report.outcomes[0].errors.joined(separator: ", "))
        let snapshot = try FileAttributesEditing.read(file)
        XCTAssertTrue(snapshot.isHidden)
        XCTAssertTrue(snapshot.isLocked)
    }

    func testFinderTagsCanBeAddedRemovedAndReplaced() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("tags.txt")
        try Data("tags".utf8).write(to: file)

        _ = try FileAttributesEditing.apply(to: [file], changes: FileAttributeChanges(tags: .replace(["Blue", "Green"])))
        _ = try FileAttributesEditing.apply(to: [file], changes: FileAttributeChanges(tags: .add(["Red", "Blue"])))
        XCTAssertEqual(Set(try FileAttributesEditing.read(file).tags ?? []), Set(["Blue", "Green", "Red"]))

        _ = try FileAttributesEditing.apply(to: [file], changes: FileAttributeChanges(tags: .remove(["Green"])))
        XCTAssertEqual(Set(try FileAttributesEditing.read(file).tags ?? []), Set(["Blue", "Red"]))
    }

    func testRecursiveEditingIncludesDirectoriesAndDoesNotTraverseSymlinks() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let nested = directory.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let file = nested.appendingPathComponent("child.txt")
        try Data("child".utf8).write(to: file)
        let outside = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: outside) }
        let outsideFile = outside.appendingPathComponent("outside.txt")
        try Data("outside".utf8).write(to: outsideFile)
        let link = directory.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)

        let report = try FileAttributesEditing.apply(
            to: [directory],
            changes: FileAttributeChanges(permissions: PermissionBitChange(setMask: 0o004)),
            recursively: true
        )

        XCTAssertEqual(report.outcomes.count, 4)
        XCTAssertFalse(report.outcomes.contains { $0.url == outsideFile })
        XCTAssertTrue(report.outcomes.contains { $0.url == link })
    }
    func testSymlinkTargetIsNotChangedUnlessExplicitlyRequested() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let target = directory.appendingPathComponent("target.txt")
        try Data("target".utf8).write(to: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        let link = directory.appendingPathComponent("target-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        _ = try FileAttributesEditing.apply(
            to: [link],
            changes: FileAttributeChanges(permissions: PermissionBitChange(setMask: 0o004))
        )
        XCTAssertEqual(try FileAttributesEditing.read(target).permissions & 0o777, 0o600)

        _ = try FileAttributesEditing.apply(
            to: [link],
            changes: FileAttributeChanges(permissions: PermissionBitChange(setMask: 0o004)),
            followSymlinkTargets: true
        )
        XCTAssertEqual(try FileAttributesEditing.read(target).permissions & 0o777, 0o604)
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
