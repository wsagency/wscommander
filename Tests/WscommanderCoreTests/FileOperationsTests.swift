import Darwin
import Foundation
import XCTest
@testable import WscommanderCore

final class FileOperationsTests: XCTestCase {
    func testUbiquitousTransferPolicyCoordinatesOnlyUbiquitousSources() {
        XCTAssertFalse(UbiquitousTransferPolicy.requiresCoordination(isUbiquitous: false))
        XCTAssertTrue(UbiquitousTransferPolicy.requiresCoordination(isUbiquitous: true))
    }
    func testCopyReportsCompletedAndProducesByteIdenticalFile() async throws {
        let fixture = try Fixture()
        let source = fixture.root.appendingPathComponent("source.bin")
        let destination = fixture.root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let contents = Data((0..<4096).map { UInt8($0 % 251) })
        try contents.write(to: source)

        let report = await LocalFileOperations().perform(
            .copy(sources: [source], destinationDirectory: destination),
            resolveConflict: { _ in .cancelRemaining },
            progress: { _ in }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("source.bin")), contents)
    }
    func testPaneCopySnapshotsCloneAndChecksumSettingsWhenEnqueued() async throws {
        let fixture = try Fixture()
        let source = fixture.root.appendingPathComponent("source.bin")
        let destination = fixture.root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let contents = Data("checksum verified copy".utf8)
        try contents.write(to: source)
        let cloneCapabilities = CloneRecordingCapabilities()
        let remote = RemotePaneLocationProvider(profiles: [])
        let queue = FileOperationQueue(paneOperations: PaneFileOperations(
            local: LocalFileOperations(capabilities: cloneCapabilities), remote: remote
        ))
        var settings = OperationSettings(verifyCopiesWithChecksum: true, cloneEnabled: false)
        let operation = PaneOperation.copy([.local(source)], to: .local(destination)).withSettings(settings)
        settings.cloneEnabled = true

        let id = await queue.enqueue(operation)
        await queue.waitUntilFinished(id)
        let snapshot = await queue.paneSnapshot()
        let queued = try XCTUnwrap(snapshot?.operations.first { $0.id == id })
        XCTAssertEqual(queued.report?.items.first?.outcome, .completed)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent(source.lastPathComponent)), contents)
        XCTAssertEqual(cloneCapabilities.cloneAttempts, 0)
    }

    func testDiscardingOnePaneCompletedEntryKeepsOtherTerminalReports() async throws {
        let fixture = try Fixture()
        let destination = fixture.root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let sources = try ["first.txt", "second.txt"].map { name -> URL in
            let url = fixture.root.appendingPathComponent(name)
            try Data(name.utf8).write(to: url)
            return url
        }
        let queue = FileOperationQueue(paneOperations: PaneFileOperations(
            local: LocalFileOperations(capabilities: NoCloneCapabilities()),
            remote: RemotePaneLocationProvider(profiles: [])
        ))
        let first = await queue.enqueue(PaneOperation.copy([.local(sources[0])], to: .local(destination)))
        let second = await queue.enqueue(PaneOperation.copy([.local(sources[1])], to: .local(destination)))
        await queue.waitUntilFinished(first)
        await queue.waitUntilFinished(second)

        await queue.discardPaneCompletedEntry(first)

        let snapshot = await queue.paneSnapshot()
        let operations = try XCTUnwrap(snapshot).operations
        XCTAssertNil(operations.first { $0.id == first })
        XCTAssertEqual(operations.first { $0.id == second }?.report?.items.first?.outcome, .completed)
    }

    func testChecksumVerificationRejectsCorruptCloneOutputAndKeepsSource() async throws {
        let fixture = try Fixture()
        let source = fixture.root.appendingPathComponent("source.bin")
        let destination = fixture.root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try Data("original bytes".utf8).write(to: source)
        let remote = RemotePaneLocationProvider(profiles: [])
        let queue = FileOperationQueue(paneOperations: PaneFileOperations(
            local: LocalFileOperations(capabilities: CorruptCloneCapabilities()), remote: remote
        ))
        let operation = PaneOperation.copy([.local(source)], to: .local(destination))
            .withSettings(OperationSettings(verifyCopiesWithChecksum: true))

        let id = await queue.enqueue(operation)
        await queue.waitUntilFinished(id)
        let snapshot = await queue.paneSnapshot()
        let queued = try XCTUnwrap(snapshot?.operations.first { $0.id == id })
        guard case .failed(let message) = try XCTUnwrap(queued.report?.items.first).outcome else {
            return XCTFail("A corrupted clone output was not rejected.")
        }
        XCTAssertTrue(message.contains("SHA-256 verification failed"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent(source.lastPathComponent).path))
    }
    func testChecksumVerificationCoversDirectoryTreesAndSymlinks() async throws {
        let fixture = try Fixture()
        let source = fixture.root.appendingPathComponent("source-tree", isDirectory: true)
        let nested = source.appendingPathComponent("nested", isDirectory: true)
        let destination = fixture.root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let payload = Data("nested checksum payload".utf8)
        try payload.write(to: nested.appendingPathComponent("payload.txt"))
        try FileManager.default.createSymbolicLink(atPath: source.appendingPathComponent("alias").path,
                                                   withDestinationPath: "nested/payload.txt")
        let queue = FileOperationQueue(paneOperations: PaneFileOperations(
            local: LocalFileOperations(capabilities: NoCloneCapabilities()),
            remote: RemotePaneLocationProvider(profiles: [])
        ))
        let operation = PaneOperation.copy([.local(source)], to: .local(destination))
            .withSettings(OperationSettings(verifyCopiesWithChecksum: true, cloneEnabled: false))

        let id = await queue.enqueue(operation)
        await queue.waitUntilFinished(id)
        let snapshot = await queue.paneSnapshot()
        let queued = try XCTUnwrap(snapshot?.operations.first { $0.id == id })
        XCTAssertEqual(queued.report?.items.first?.outcome, .completed)
        let copied = destination.appendingPathComponent("source-tree", isDirectory: true)
        XCTAssertEqual(try Data(contentsOf: copied.appendingPathComponent("nested/payload.txt")), payload)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: copied.appendingPathComponent("alias").path),
                       "nested/payload.txt")
    }

    func testCopyTransfersEverySelectedItemIndependently() async throws {
        let fixture = try Fixture()
        let first = fixture.root.appendingPathComponent("first.txt")
        let second = fixture.root.appendingPathComponent("second.txt")
        let destination = fixture.root.appendingPathComponent("multi-destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try Data("one".utf8).write(to: first)
        try Data("two".utf8).write(to: second)

        let report = await LocalFileOperations().perform(
            .copy(sources: [first, second], destinationDirectory: destination),
            resolveConflict: { _ in .cancelRemaining },
            progress: { _ in }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.completed, .completed])
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("first.txt"), encoding: .utf8), "one")
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("second.txt"), encoding: .utf8), "two")
    }

    func testExistingDestinationIsNotOverwrittenWithoutExplicitChoice() async throws {
        let fixture = try Fixture()
        let source = fixture.root.appendingPathComponent("source.txt")
        let destination = fixture.root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try Data("new bytes".utf8).write(to: source)
        let target = destination.appendingPathComponent("source.txt")
        try Data("keep existing".utf8).write(to: target)

        let report = await LocalFileOperations().perform(
            .copy(sources: [source], destinationDirectory: destination),
            resolveConflict: { conflict in
                XCTAssertEqual(conflict.destination, target)
                return .skip
            },
            progress: { _ in }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.skipped])
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "keep existing")
    }

    func testExplicitReplaceReplacesConflictingDestination() async throws {
        let fixture = try Fixture()
        let source = fixture.root.appendingPathComponent("source.txt")
        let destination = fixture.root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try Data("new value".utf8).write(to: source)
        let target = destination.appendingPathComponent("source.txt")
        try Data("old value".utf8).write(to: target)

        let report = await LocalFileOperations().perform(
            .copy(sources: [source], destinationDirectory: destination),
            resolveConflict: { _ in .replace },
            progress: { _ in }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "new value")
    }

    func testCaseOnlyRenameDoesNotTreatTheSourceAsAConflict() async throws {
        let fixture = try Fixture()
        let source = fixture.root.appendingPathComponent("Report.txt")
        let destination = fixture.root.appendingPathComponent("report.txt")
        try Data("case rename".utf8).write(to: source)
        var sourceInfo = stat()
        var destinationInfo = stat()
        XCTAssertEqual(lstat(source.path, &sourceInfo), 0)
        guard lstat(destination.path, &destinationInfo) == 0,
              sourceInfo.st_dev == destinationInfo.st_dev,
              sourceInfo.st_ino == destinationInfo.st_ino else {
            throw XCTSkip("The fixture volume does not resolve case-only names to the same entry.")
        }
        let conflicts = ResolutionRecorder()

        let report = await LocalFileOperations().perform(
            .rename(source: source, destination: destination),
            resolveConflict: { _ in conflicts.record(); return .replace },
            progress: { _ in }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(conflicts.count, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path), ["report.txt"])
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "case rename")
    }

    func testExactPathCopyFailsWithoutRemovingItsSource() async throws {
        let fixture = try Fixture()
        let source = fixture.root.appendingPathComponent("same.txt")
        try Data("keep me".utf8).write(to: source)

        let report = await LocalFileOperations().perform(
            .copy(sources: [source], destinationDirectory: fixture.root),
            resolveConflict: { _ in .replace },
            progress: { _ in }
        )

        guard case .failed = report.items.first?.outcome else {
            return XCTFail("Copying an item onto itself must fail safely.")
        }
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "keep me")
    }

    func testHardlinkWithDifferentNameStillUsesConflictDecision() async throws {
        let fixture = try Fixture()
        let source = fixture.root.appendingPathComponent("Report.txt")
        let hardlink = fixture.root.appendingPathComponent("different-name.txt")
        try Data("hardlinked".utf8).write(to: source)
        try FileManager.default.linkItem(at: source, to: hardlink)
        let conflicts = ResolutionRecorder()

        let report = await LocalFileOperations().perform(
            .rename(source: source, destination: hardlink),
            resolveConflict: { _ in conflicts.record(); return .skip },
            progress: { _ in }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.skipped])
        XCTAssertEqual(conflicts.count, 1)
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "hardlinked")
        XCTAssertEqual(try String(contentsOf: hardlink, encoding: .utf8), "hardlinked")
    }

    func testCopyMoveAndRenameIntoDirectoryDescendantAreRejectedBeforeConflictPrompt() async throws {
        let fixture = try Fixture()
        let source = fixture.root.appendingPathComponent("tree", isDirectory: true)
        let descendant = source.appendingPathComponent("inside", isDirectory: true)
        try FileManager.default.createDirectory(at: descendant, withIntermediateDirectories: true)
        let copyTarget = descendant.appendingPathComponent("tree", isDirectory: true)
        let renameTarget = descendant.appendingPathComponent("renamed", isDirectory: true)
        try FileManager.default.createDirectory(at: copyTarget, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: renameTarget, withIntermediateDirectories: true)
        try Data("preserve".utf8).write(to: copyTarget.appendingPathComponent("marker.txt"))
        try Data("preserve".utf8).write(to: renameTarget.appendingPathComponent("marker.txt"))
        let conflicts = ResolutionRecorder()
        let service = LocalFileOperations()
        let requests: [FileOperation] = [
            .copy(sources: [source], destinationDirectory: descendant),
            .move(sources: [source], destinationDirectory: descendant),
            .rename(source: source, destination: renameTarget)
        ]

        let reports = await withTaskGroup(of: FileOperationReport.self) { group in
            for request in requests {
                group.addTask {
                    await service.perform(
                        request,
                        resolveConflict: { _ in conflicts.record(); return .skip },
                        progress: { _ in }
                    )
                }
            }
            var results: [FileOperationReport] = []
            for await result in group { results.append(result) }
            return results
        }

        XCTAssertEqual(reports.flatMap(\.items).count, 3)
        XCTAssertTrue(reports.flatMap(\.items).allSatisfy { if case .failed = $0.outcome { return true }; return false })
        XCTAssertEqual(conflicts.count, 0)
        XCTAssertEqual(try String(contentsOf: copyTarget.appendingPathComponent("marker.txt"), encoding: .utf8), "preserve")
        XCTAssertEqual(try String(contentsOf: renameTarget.appendingPathComponent("marker.txt"), encoding: .utf8), "preserve")
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testDescendantThroughSymlinkedDestinationParentIsRejected() async throws {
        let fixture = try Fixture()
        let source = fixture.root.appendingPathComponent("source", isDirectory: true)
        let descendant = source.appendingPathComponent("inside", isDirectory: true)
        let alias = fixture.root.appendingPathComponent("inside-alias", isDirectory: true)
        try FileManager.default.createDirectory(at: descendant, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: alias.path, withDestinationPath: "source/inside")
        let target = descendant.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try Data("still here".utf8).write(to: target.appendingPathComponent("marker.txt"))
        let conflicts = ResolutionRecorder()

        let report = await LocalFileOperations().perform(
            .copy(sources: [source], destinationDirectory: alias),
            resolveConflict: { _ in conflicts.record(); return .skip },
            progress: { _ in }
        )

        guard case .failed = report.items.first?.outcome else {
            return XCTFail("Destination paths resolving inside the source must be rejected.")
        }
        XCTAssertEqual(conflicts.count, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("marker.txt"), encoding: .utf8), "still here")
    }

    func testRecursiveCopyPreservesSymlinksWithoutCopyingTheirTargets() async throws {
        let fixture = try Fixture()
        let source = fixture.root.appendingPathComponent("source", isDirectory: true)
        let destination = fixture.root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let outside = fixture.root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("outside content".utf8).write(to: outside.appendingPathComponent("secret.txt"))
        try FileManager.default.createSymbolicLink(atPath: source.appendingPathComponent("shortcut").path, withDestinationPath: "../outside")

        let report = await LocalFileOperations(capabilities: NoCloneCapabilities()).perform(
            .copy(sources: [source], destinationDirectory: destination),
            resolveConflict: { _ in .cancelRemaining },
            progress: { _ in }
        )
        let copied = destination.appendingPathComponent("source", isDirectory: true)
        var info = stat()
        XCTAssertEqual(lstat(copied.appendingPathComponent("shortcut").path, &info), 0)

        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertTrue((info.st_mode & S_IFMT) == S_IFLNK)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copied.appendingPathComponent("shortcut/secret.txt").path))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: copied.appendingPathComponent("shortcut").path), "../outside")
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("outside/secret.txt").path))
    }

    func testCloneFastPathProducesIdenticalContents() async throws {
        let fixture = try Fixture()
        let source = fixture.root.appendingPathComponent("clone-source.bin")
        let destination = fixture.root.appendingPathComponent("clone-destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let contents = Data(repeating: 0xA7, count: 256 * 1024)
        try contents.write(to: source)

        let capabilities = CloneRecordingCapabilities()
        let samples = ByteProgressSamples()
        let report = await LocalFileOperations(capabilities: capabilities).perform(
            .copy(sources: [source], destinationDirectory: destination),
            resolveConflict: { _ in .cancelRemaining },
            progress: { samples.record($0) }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(capabilities.cloneAttempts, 1)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("clone-source.bin")), contents)
        let progress = try XCTUnwrap(samples.values.last)
        XCTAssertEqual(progress.totalBytes, Int64(contents.count))
        XCTAssertEqual(progress.completedBytes, Int64(contents.count))
        XCTAssertEqual(progress.bytesCopied, capabilities.didClone ? 0 : Int64(contents.count))
    }

    func testSmallStreamingCopyPreservesStatMetadataWithoutExtendedAttributes() async throws {
        let fixture = try Fixture()
        let source = fixture.root.appendingPathComponent("plain.bin")
        let destinationDirectory = fixture.root.appendingPathComponent("plain-destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        try Data(repeating: 0x5a, count: 4096).write(to: source)
        let oldBirthDate = Date(timeIntervalSince1970: 946_684_800)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o640, .creationDate: oldBirthDate],
            ofItemAtPath: source.path
        )
        var sourceInfo = stat()
        let sourceStat = source.withUnsafeFileSystemRepresentation { path in path.map { Darwin.lstat($0, &sourceInfo) } ?? -1 }
        XCTAssertEqual(sourceStat, 0)
        let sourceFlags = source.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return Darwin.chflags(path, sourceInfo.st_flags | UInt32(UF_NODUMP))
        }
        XCTAssertEqual(sourceFlags, 0)
        let timestampResult = source.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            var attrs = attrlist()
            attrs.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
            attrs.commonattr = attrgroup_t(ATTR_CMN_MODTIME | ATTR_CMN_ACCTIME)
            var times = (modification: timespec(tv_sec: 1_650_000_123, tv_nsec: 987_654_321),
                         access: timespec(tv_sec: 1_650_000_124, tv_nsec: 876_543_210))
            return Darwin.setattrlist(path, &attrs, &times, MemoryLayout.size(ofValue: times), 0)
        }
        XCTAssertEqual(timestampResult, 0)
        var sourceDescriptor: Int32 = -1
        source.withUnsafeFileSystemRepresentation { path in
            if let path { sourceDescriptor = Darwin.open(path, O_RDONLY | O_NOFOLLOW) }
        }
        XCTAssertGreaterThanOrEqual(sourceDescriptor, 0)
        let xattrNameSize = Darwin.flistxattr(sourceDescriptor, nil, 0, 0)
        XCTAssertGreaterThanOrEqual(xattrNameSize, 0)
        var xattrNames = [CChar](repeating: 0, count: Int(xattrNameSize) + 1)
        let actualXattrNameSize = xattrNames.withUnsafeMutableBufferPointer { buffer in
            Darwin.flistxattr(sourceDescriptor, buffer.baseAddress, buffer.count, 0)
        }
        XCTAssertEqual(actualXattrNameSize, xattrNameSize)
        XCTAssertTrue(xattrNameSize == 0 || String(cString: xattrNames) == "com.apple.provenance")
        XCTAssertNil(Darwin.acl_get_fd_np(sourceDescriptor, ACL_TYPE_EXTENDED))
        _ = Darwin.close(sourceDescriptor)
        let finalSourceStat = source.withUnsafeFileSystemRepresentation { path in path.map { Darwin.lstat($0, &sourceInfo) } ?? -1 }
        XCTAssertEqual(finalSourceStat, 0)
        XCTAssertEqual(sourceInfo.st_birthtimespec.tv_sec, Int(oldBirthDate.timeIntervalSince1970))

        let report = await LocalFileOperations(capabilities: NoCloneCapabilities()).perform(
            .copy(sources: [source], destinationDirectory: destinationDirectory),
            resolveConflict: { _ in .cancelRemaining },
            progress: { _ in }
        )
        let copied = destinationDirectory.appendingPathComponent("plain.bin")
        var copiedInfo = stat()
        let copiedStat = copied.withUnsafeFileSystemRepresentation { path in path.map { Darwin.lstat($0, &copiedInfo) } ?? -1 }
        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(copiedStat, 0)
        XCTAssertEqual(copiedInfo.st_mode & 0o7777, sourceInfo.st_mode & 0o7777)
        XCTAssertEqual(copiedInfo.st_flags & UInt32(UF_NODUMP), sourceInfo.st_flags & UInt32(UF_NODUMP))
        XCTAssertEqual(copiedInfo.st_mtimespec.tv_sec, sourceInfo.st_mtimespec.tv_sec)
        XCTAssertEqual(copiedInfo.st_mtimespec.tv_nsec, sourceInfo.st_mtimespec.tv_nsec)
        XCTAssertNotEqual(copiedInfo.st_birthtimespec.tv_sec, sourceInfo.st_birthtimespec.tv_sec)
    }

    func testSmallStreamingCopyPreservesExtendedACL() async throws {
        let fixture = try Fixture()
        let source = fixture.root.appendingPathComponent("acl-source.bin")
        let destinationDirectory = fixture.root.appendingPathComponent("acl-destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        try Data("ACL payload".utf8).write(to: source)
        let sourceDescriptor = source.withUnsafeFileSystemRepresentation { path in path.map { Darwin.open($0, O_RDONLY | O_NOFOLLOW) } ?? -1 }
        XCTAssertGreaterThanOrEqual(sourceDescriptor, 0)
        guard let sourceACL = Darwin.acl_init(1) else {
            _ = Darwin.close(sourceDescriptor)
            throw XCTSkip("The host could not allocate an ACL.")
        }
        var mutableACL: acl_t? = sourceACL
        var sourceEntry: acl_entry_t?
        XCTAssertEqual(Darwin.acl_create_entry(&mutableACL, &sourceEntry), 0)
        guard let preparedACL = mutableACL else {
            _ = Darwin.close(sourceDescriptor)
            throw XCTSkip("The host could not allocate an ACL entry.")
        }
        defer { Darwin.acl_free(UnsafeMutableRawPointer(preparedACL)) }
        guard let sourceEntry else {
            _ = Darwin.close(sourceDescriptor)
            throw XCTSkip("The host could not allocate an ACL entry.")
        }
        XCTAssertEqual(Darwin.acl_set_tag_type(sourceEntry, ACL_EXTENDED_ALLOW), 0)
        var sourcePermissions: acl_permset_t?
        XCTAssertEqual(Darwin.acl_get_permset(sourceEntry, &sourcePermissions), 0)
        if let sourcePermissions {
            XCTAssertEqual(Darwin.acl_add_perm(sourcePermissions, ACL_READ_DATA), 0)
            XCTAssertEqual(Darwin.acl_add_perm(sourcePermissions, ACL_READ_ATTRIBUTES), 0)
            XCTAssertEqual(Darwin.acl_add_perm(sourcePermissions, ACL_READ_EXTATTRIBUTES), 0)
            XCTAssertEqual(Darwin.acl_add_perm(sourcePermissions, ACL_READ_SECURITY), 0)
            XCTAssertEqual(Darwin.acl_set_permset(sourceEntry, sourcePermissions), 0)
        } else {
            _ = Darwin.close(sourceDescriptor)
            throw XCTSkip("The host did not expose an ACL permission set.")
        }
        XCTAssertEqual(Darwin.acl_set_fd_np(sourceDescriptor, preparedACL, ACL_TYPE_EXTENDED), 0)
        let sourceACLText = aclDescription(sourceDescriptor)
        _ = Darwin.close(sourceDescriptor)

        let report = await LocalFileOperations(capabilities: NoCloneCapabilities()).perform(
            .copy(sources: [source], destinationDirectory: destinationDirectory),
            resolveConflict: { _ in .cancelRemaining },
            progress: { _ in }
        )
        let copied = destinationDirectory.appendingPathComponent(source.lastPathComponent)
        let copiedDescriptor = copied.withUnsafeFileSystemRepresentation { path in path.map { Darwin.open($0, O_RDONLY | O_NOFOLLOW) } ?? -1 }
        XCTAssertGreaterThanOrEqual(copiedDescriptor, 0)
        let copiedACLText = aclDescription(copiedDescriptor)
        _ = Darwin.close(copiedDescriptor)

        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertNotNil(sourceACLText)
        XCTAssertEqual(copiedACLText, sourceACLText)
    }

    func testOrdinaryCopyFallbackProducesIdenticalContentsWhenCloningIsUnavailable() async throws {
        let fixture = try Fixture()
        let source = fixture.root.appendingPathComponent("fallback-source.bin")
        let destination = fixture.root.appendingPathComponent("fallback-destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let contents = Data((0..<100_000).map { UInt8(($0 * 7) % 253) })
        try contents.write(to: source)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_650_000_123), .posixPermissions: 0o640], ofItemAtPath: source.path)

        let report = await LocalFileOperations(capabilities: NoCloneCapabilities()).perform(
            .copy(sources: [source], destinationDirectory: destination),
            resolveConflict: { _ in .cancelRemaining },
            progress: { _ in }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("fallback-source.bin")), contents)
        let copied = destination.appendingPathComponent("fallback-source.bin")
        let attributes = try FileManager.default.attributesOfItem(atPath: copied.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o640)
        XCTAssertEqual((attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0, 1_650_000_123, accuracy: 0.002)
    }

    func testStreamingFallbackPreservesFileAndDirectoryExtendedAttributes() async throws {
        let fixture = try Fixture()
        let source = fixture.root.appendingPathComponent("with-metadata", isDirectory: true)
        let destination = fixture.root.appendingPathComponent("metadata-destination", isDirectory: true)
        let sourceFile = source.appendingPathComponent("contents.bin")
        let emptyFile = source.appendingPathComponent("empty.bin")
        let link = source.appendingPathComponent("contents-link")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try Data("metadata payload".utf8).write(to: sourceFile)
        try Data().write(to: emptyFile)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "contents.bin")
        try FileManager.default.setAttributes([.posixPermissions: 0o640, .modificationDate: Date(timeIntervalSince1970: 1_650_000_123)], ofItemAtPath: sourceFile.path)
        let fileAttributeName = "com.wscommander.file-metadata"
        let directoryAttributeName = "com.wscommander.directory-metadata"
        let fileAttribute = Data("file-xattr".utf8)
        let directoryAttribute = Data("directory-xattr".utf8)
        let fileSet = fileAttribute.withUnsafeBytes { value in
            sourceFile.withUnsafeFileSystemRepresentation { path -> Int32 in
                guard let path else { return -1 }
                return Darwin.setxattr(path, fileAttributeName, value.baseAddress, value.count, 0, 0)
            }
        }
        let directorySet = directoryAttribute.withUnsafeBytes { value in
            source.withUnsafeFileSystemRepresentation { path -> Int32 in
                guard let path else { return -1 }
                return Darwin.setxattr(path, directoryAttributeName, value.baseAddress, value.count, 0, 0)
            }
        }
        let emptyAttributeName = "com.wscommander.empty-metadata"
        let emptyAttributeSet = emptyFile.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return emptyAttributeName.withCString { Darwin.setxattr(path, $0, nil, 0, 0, 0) }
        }
        XCTAssertEqual(emptyAttributeSet, 0)
        let sourceAttributes = try FileManager.default.attributesOfItem(atPath: sourceFile.path)
        XCTAssertEqual((sourceAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o640)
        XCTAssertEqual((sourceAttributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0, 1_650_000_123, accuracy: 0.002)
        XCTAssertEqual(fileSet, 0)
        XCTAssertEqual(directorySet, 0)

        let report = await LocalFileOperations(capabilities: NoCloneCapabilities()).perform(
            .copy(sources: [source], destinationDirectory: destination),
            resolveConflict: { _ in .cancelRemaining },
            progress: { _ in }
        )
        let copiedDirectory = destination.appendingPathComponent("with-metadata", isDirectory: true)
        let copiedFile = copiedDirectory.appendingPathComponent("contents.bin")
        var fileXattr = Data(count: fileAttribute.count)
        var directoryXattr = Data(count: directoryAttribute.count)
        let fileXattrSize = fileXattr.withUnsafeMutableBytes { buffer in
            copiedFile.withUnsafeFileSystemRepresentation { path in
                guard let path else { return -1 }
                return fileAttributeName.withCString { name in Darwin.getxattr(path, name, buffer.baseAddress, buffer.count, 0, 0) }
            }
        }
        let directoryXattrSize = directoryXattr.withUnsafeMutableBytes { buffer in
            copiedDirectory.withUnsafeFileSystemRepresentation { path in
                guard let path else { return -1 }
                return directoryAttributeName.withCString { name in Darwin.getxattr(path, name, buffer.baseAddress, buffer.count, 0, 0) }
            }
        }
        let copiedEmpty = copiedDirectory.appendingPathComponent("empty.bin")
        let copiedLink = copiedDirectory.appendingPathComponent("contents-link")
        let emptyXattrSize = copiedEmpty.withUnsafeFileSystemRepresentation { path -> Int in
            guard let path else { return -1 }
            return emptyAttributeName.withCString { Darwin.getxattr(path, $0, nil, 0, 0, 0) }
        }
        let copiedAttributes = try FileManager.default.attributesOfItem(atPath: copiedFile.path)
        let copiedEmptySize = try FileManager.default.attributesOfItem(atPath: copiedEmpty.path)[.size] as? NSNumber
        XCTAssertEqual(emptyXattrSize, 0)
        XCTAssertEqual(copiedEmptySize?.intValue, 0)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: copiedLink.path), "contents.bin")
        XCTAssertEqual((copiedAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o640)
        XCTAssertEqual((copiedAttributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0, 1_650_000_123, accuracy: 0.002)

        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(fileXattrSize, fileAttribute.count)
        XCTAssertEqual(directoryXattrSize, directoryAttribute.count)
        XCTAssertEqual(fileXattr, fileAttribute)
        XCTAssertEqual(directoryXattr, directoryAttribute)
    }

    func testCancelledReplacementPreservesExistingDestinationAndRemovesStagingOutput() async throws {
        let fixture = try Fixture()
        let source = fixture.root.appendingPathComponent("source.bin")
        let destinationDirectory = fixture.root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        try Data(repeating: 0x45, count: 24 * 1024 * 1024).write(to: source)
        let destination = destinationDirectory.appendingPathComponent(source.lastPathComponent)
        let original = Data("original destination".utf8)
        try original.write(to: destination)
        let progressStream = AsyncStream<FileOperationProgress>.makeStream(bufferingPolicy: .unbounded)
        let task = Task {
            await LocalFileOperations(capabilities: NoCloneCapabilities()).perform(
                .copy(sources: [source], destinationDirectory: destinationDirectory),
                resolveConflict: { _ in .replace },
                progress: { progressStream.continuation.yield($0) }
            )
        }

        for await progress in progressStream.stream {
            if progress.bytesCopied >= 1024 * 1024 {
                task.cancel()
                break
            }
        }
        let report = await task.value

        XCTAssertEqual(try Data(contentsOf: destination), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destinationDirectory.path), [destination.lastPathComponent])
        XCTAssertTrue(report.wasCancelled)
        XCTAssertFalse(report.items.isEmpty)
        if case .partialOutput = report.items[0].outcome {
            XCTFail("A failed replacement must not report partial output at the destination")
        }
    }

    func testCancellationReportsPartialDirectoryOutputAndRetainsCompletedBytes() async throws {
        let fixture = try Fixture()
        let source = fixture.root.appendingPathComponent("large-source", isDirectory: true)
        let destination = fixture.root.appendingPathComponent("large-destination", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let chunk = Data(repeating: 0x45, count: 1024 * 1024)
        for index in 0..<24 {
            try chunk.write(to: source.appendingPathComponent("part-\(index).bin"))
        }
        let progressStream = AsyncStream<FileOperationProgress>.makeStream(bufferingPolicy: .unbounded)
        let task = Task {
            await LocalFileOperations(capabilities: NoCloneCapabilities()).perform(
                .copy(sources: [source], destinationDirectory: destination),
                resolveConflict: { _ in .cancelRemaining },
                progress: { progressStream.continuation.yield($0) }
            )
        }

        for await progress in progressStream.stream {
            if progress.bytesCopied >= 1024 * 1024 {
                task.cancel()
                break
            }
        }
        let report = await task.value
        let partialDirectory = destination.appendingPathComponent("large-source", isDirectory: true)

        XCTAssertEqual(report.items.count, 1)
        guard case .partialOutput(let path, _) = report.items[0].outcome else {
            return XCTFail("Cancellation during recursive copy must report partial output")
        }
        XCTAssertEqual(path?.standardizedFileURL, partialDirectory.standardizedFileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: partialDirectory.path))
        XCTAssertTrue(report.wasCancelled)
    }
    func testCancelledCrossVolumeMoveReplacementPreservesSourceAndDestination() async throws {
        let fixture = try Fixture()
        let sourceVolume = fixture.root.appendingPathComponent("volume-a", isDirectory: true)
        let destinationDirectory = fixture.root.appendingPathComponent("volume-b", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceVolume, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let source = sourceVolume.appendingPathComponent("moving.bin")
        try Data(repeating: 0x42, count: 24 * 1024 * 1024).write(to: source)
        let destination = destinationDirectory.appendingPathComponent(source.lastPathComponent)
        let original = Data("existing destination".utf8)
        try original.write(to: destination)
        let progressStream = AsyncStream<FileOperationProgress>.makeStream(bufferingPolicy: .unbounded)
        let task = Task {
            await LocalFileOperations(capabilities: CrossVolumeCapabilities(sourcePrefix: sourceVolume.path)).perform(
                .move(sources: [source], destinationDirectory: destinationDirectory),
                resolveConflict: { _ in .replace },
                progress: { progressStream.continuation.yield($0) }
            )
        }
        for await progress in progressStream.stream {
            if progress.bytesCopied >= 1024 * 1024 {
                task.cancel()
                break
            }
        }
        let report = await task.value

        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try Data(contentsOf: destination), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destinationDirectory.path), [destination.lastPathComponent])
        XCTAssertTrue(report.wasCancelled)
        XCTAssertNotEqual(report.items.first?.outcome, .completed)
    }


    func testSameVolumeMoveUsesAtomicRename() async throws {
        let fixture = try Fixture()
        let source = fixture.root.appendingPathComponent("same-volume.txt")
        let destination = fixture.root.appendingPathComponent("same-volume-destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try Data("move without recopy".utf8).write(to: source)
        var sourceStat = stat()
        XCTAssertEqual(lstat(source.path, &sourceStat), 0)

        let report = await LocalFileOperations(capabilities: NoCloneCapabilities()).perform(
            .move(sources: [source], destinationDirectory: destination),
            resolveConflict: { _ in .cancelRemaining },
            progress: { _ in }
        )
        let moved = destination.appendingPathComponent(source.lastPathComponent)
        var movedStat = stat()
        XCTAssertEqual(lstat(moved.path, &movedStat), 0)

        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(sourceStat.st_ino, movedStat.st_ino)
    }
    func testRenameOntoAnExistingFolderIsRefusedAndKeepsBothFolders() async throws {
        let fixture = try Fixture()
        let source = fixture.root.appendingPathComponent("tree", isDirectory: true)
        let destinationDirectory = fixture.root.appendingPathComponent("destination", isDirectory: true)
        let destination = destinationDirectory.appendingPathComponent(source.lastPathComponent, isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try Data("replacement".utf8).write(to: source.appendingPathComponent("new.txt"))
        try Data("previous".utf8).write(to: destination.appendingPathComponent("kept.txt"))
        let conflicts = ResolutionRecorder()

        // Copy and move merge directories; a rename neither merges nor replaces one.
        let report = await LocalFileOperations(capabilities: NoCloneCapabilities()).perform(
            .rename(source: source, destination: destination),
            resolveConflict: { conflict in
                XCTAssertFalse(conflict.canOverwrite)
                conflicts.record()
                return .replace
            },
            progress: { _ in }
        )
        guard case .failed = report.items.first?.outcome else {
            return XCTFail("Expected the rename onto a folder to be refused, got \(report.items.map(\.outcome)).")
        }
        XCTAssertEqual(conflicts.count, 1)
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("new.txt")), Data("replacement".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), ["kept.txt"])
    }

    func testCrossVolumeMoveCopiesCompletelyBeforeRemovingSource() async throws {
        let fixture = try Fixture()
        let sourceVolume = fixture.root.appendingPathComponent("volume-a", isDirectory: true)
        let destination = fixture.root.appendingPathComponent("volume-b", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceVolume, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let source = sourceVolume.appendingPathComponent("cross-volume.txt")
        let contents = Data("copy then delete".utf8)
        try contents.write(to: source)

        let report = await LocalFileOperations(capabilities: CrossVolumeCapabilities(sourcePrefix: sourceVolume.path)).perform(
            .move(sources: [source], destinationDirectory: destination),
            resolveConflict: { _ in .cancelRemaining },
            progress: { _ in }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("cross-volume.txt")), contents)
    }

    func testCrossVolumeMoveFailureKeepsOriginalSource() async throws {
        let fixture = try Fixture()
        let sourceVolume = fixture.root.appendingPathComponent("failure-volume-a", isDirectory: true)
        let destination = fixture.root.appendingPathComponent("failure-volume-b", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceVolume, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let source = sourceVolume.appendingPathComponent("unsupported-tree", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let fifo = source.appendingPathComponent("unsupported.pipe")
        let fifoCreated = fifo.withUnsafeFileSystemRepresentation { path in path.map { Darwin.mkfifo($0, mode_t(0o600)) } ?? -1 }
        XCTAssertEqual(fifoCreated, 0)

        let report = await LocalFileOperations(capabilities: CrossVolumeCapabilities(sourcePrefix: sourceVolume.path)).perform(
            .move(sources: [source], destinationDirectory: destination),
            resolveConflict: { _ in .cancelRemaining },
            progress: { _ in }
        )

        XCTAssertFalse(report.items.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        guard case .partialOutput = report.items[0].outcome else {
            return XCTFail("Failed cross-volume copy must report its partial destination")
        }
    }

    func testCreateDirectoryAndRenameUseRequestedPaths() async throws {
        let fixture = try Fixture()
        let service = LocalFileOperations()
        let folder = fixture.root.appendingPathComponent("created", isDirectory: true)
        let create = await service.perform(.createDirectory(at: folder), resolveConflict: { _ in .cancelRemaining }, progress: { _ in })
        let source = fixture.root.appendingPathComponent("before.txt")
        try Data("rename me".utf8).write(to: source)
        let renamed = fixture.root.appendingPathComponent("after.txt")
        let rename = await service.perform(.rename(source: source, destination: renamed), resolveConflict: { _ in .cancelRemaining }, progress: { _ in })

        XCTAssertEqual(create.items.map(\.outcome), [.completed])
        XCTAssertEqual(rename.items.map(\.outcome), [.completed])
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try String(contentsOf: renamed, encoding: .utf8), "rename me")
    }

    func testTrashOperationReturnsRestorableFixtureLocation() async throws {
        let fixture = try Fixture()
        let source = fixture.root.appendingPathComponent("temporary-to-trash.txt")
        var trashLocation: URL?
        defer {
            if let trashLocation, FileManager.default.fileExists(atPath: trashLocation.path) {
                try? FileManager.default.moveItem(at: trashLocation, to: source)
            }
        }
        try Data("reversible".utf8).write(to: source)

        let report = await LocalFileOperations().perform(
            .trash(sources: [source]),
            resolveConflict: { _ in .cancelRemaining },
            progress: { _ in }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        let trashed = try XCTUnwrap(report.items[0].destination)
        trashLocation = trashed
        XCTAssertTrue(FileManager.default.fileExists(atPath: trashed.path))
        let restored = fixture.root.appendingPathComponent("restored.txt")
        try FileManager.default.moveItem(at: trashed, to: restored)
        trashLocation = nil
        XCTAssertEqual(try String(contentsOf: restored, encoding: .utf8), "reversible")
}
    func testConcurrentConflictRequestsAreSerializedAndResolvedOnce() async throws {
        let fixture = try Fixture()
        let destination = fixture.root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let sources = try (0..<6).map { index -> URL in
            let source = fixture.root.appendingPathComponent("source-\(index).txt")
            try Data("source \(index)".utf8).write(to: source)
            try Data("existing \(index)".utf8).write(to: destination.appendingPathComponent(source.lastPathComponent))
            return source
        }
        let recorder = ConflictConcurrencyRecorder()
        let service = LocalFileOperations(capabilities: NoCloneCapabilities())
        let reports = await withTaskGroup(of: FileOperationReport.self, returning: [FileOperationReport].self) { group in
            for source in sources {
                group.addTask {
                    await service.perform(
                        .copy(sources: [source], destinationDirectory: destination),
                        resolveConflict: { conflict in
                            recorder.enter(conflict.destination.lastPathComponent)
                            try? await Task.sleep(nanoseconds: 15_000_000)
                            recorder.leave(conflict.destination.lastPathComponent)
                            return .skip
                        },
                        progress: { _ in }
                    )
                }
            }
            var reports: [FileOperationReport] = []
            for await report in group { reports.append(report) }
            return reports
        }

        XCTAssertEqual(reports.count, sources.count)
        XCTAssertTrue(reports.allSatisfy { $0.items.map(\.outcome) == [.skipped] })
        XCTAssertEqual(recorder.maximumConcurrent, 1)
        XCTAssertEqual(recorder.totalCalls, sources.count)
        XCTAssertEqual(recorder.perDestinationCalls, Dictionary(uniqueKeysWithValues: sources.map { ($0.lastPathComponent, 1) }))
    }

    func testCancelRemainingConflictStopsFurtherItems() async throws {
        let fixture = try Fixture()
        let destination = fixture.root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let sources = try (0..<4).map { index -> URL in
            let source = fixture.root.appendingPathComponent("conflict-\(index).txt")
            try Data("source".utf8).write(to: source)
            try Data("destination".utf8).write(to: destination.appendingPathComponent(source.lastPathComponent))
            return source
        }
        let recorder = ResolutionRecorder()
        let report = await LocalFileOperations().perform(
            .copy(sources: sources, destinationDirectory: destination),
            resolveConflict: { _ in recorder.record(); return .cancelRemaining },
            progress: { _ in }
        )

        XCTAssertEqual(recorder.count, 1)
        XCTAssertEqual(report.items.map(\.outcome), [.cancelled, .cancelled, .cancelled, .cancelled])
        XCTAssertTrue(report.wasCancelled)
    }

    func testLocalCopyWorkerCountUsesMultipleBoundedWorkers() throws {
        let fixture = try Fixture()
        let count = LocalFileOperations().copyWorkerCount(source: fixture.root, destination: fixture.root)
        XCTAssertEqual(count, min(ProcessInfo.processInfo.activeProcessorCount, 8))
        XCTAssertGreaterThan(count, 1)
    }

    func testParallelDirectoryCopyPreservesDirectoryModificationTime() async throws {
        let fixture = try Fixture()
        let source = fixture.root.appendingPathComponent("tree", isDirectory: true)
        let destination = fixture.root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        for index in 0..<64 {
            try Data("file \(index)".utf8).write(to: source.appendingPathComponent("file-\(index).txt"))
        }
        let expected = Date(timeIntervalSince1970: 1_650_000_123)
        try FileManager.default.setAttributes([.modificationDate: expected], ofItemAtPath: source.path)

        let report = await LocalFileOperations(capabilities: NoCloneCapabilities()).perform(
            .copy(sources: [source], destinationDirectory: destination),
            resolveConflict: { _ in .cancelRemaining }, progress: { _ in }
        )
        let copied = destination.appendingPathComponent(source.lastPathComponent, isDirectory: true)
        let attributes = try FileManager.default.attributesOfItem(atPath: copied.path)
        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual((attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0,
                       expected.timeIntervalSince1970, accuracy: 0.002)
    }

    func testOneFailingTreeChildDoesNotPreventOtherChildrenFromCopying() async throws {
        let fixture = try Fixture()
        let source = fixture.root.appendingPathComponent("tree", isDirectory: true)
        let destination = fixture.root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try Data("copied".utf8).write(to: source.appendingPathComponent("good.txt"))
        let fifoResult = source.appendingPathComponent("unsupported-fifo").withUnsafeFileSystemRepresentation {
            path in path.map { Darwin.mkfifo($0, 0o600) } ?? -1
        }
        XCTAssertEqual(fifoResult, 0)

        let report = await LocalFileOperations(capabilities: NoCloneCapabilities()).perform(
            .copy(sources: [source], destinationDirectory: destination),
            resolveConflict: { _ in .cancelRemaining }, progress: { _ in }
        )
        let copied = destination.appendingPathComponent(source.lastPathComponent, isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: copied.appendingPathComponent("good.txt").path))
        guard case .partialOutput(_, let message)? = report.items.first?.outcome else {
            return XCTFail("A child failure should retain and report the partial directory output")
        }
        XCTAssertTrue(message.contains("Unsupported filesystem object"))
    }

    func testProgressTotalsRemainExactDuringParallelTreeCopy() async throws {
        let fixture = try Fixture()
        let source = fixture.root.appendingPathComponent("tree", isDirectory: true)
        let destination = fixture.root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        for index in 0..<128 {
            try Data("file \(index)".utf8).write(to: source.appendingPathComponent("file-\(index).txt"))
        }
        let reports = ProgressRecorder()
        let report = await LocalFileOperations(capabilities: NoCloneCapabilities()).perform(
            .copy(sources: [source], destinationDirectory: destination),
            resolveConflict: { _ in .cancelRemaining }, progress: { reports.record($0) }
        )

        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertFalse(reports.values.isEmpty)
        XCTAssertTrue(reports.values.allSatisfy { $0.totalItems == 1 && (0...1).contains($0.completedItems) })
        XCTAssertEqual(reports.values.map(\.completedItems).max(), 1)
        let expectedBytes = (0..<128).reduce(Int64(0)) { $0 + Int64("file \($1)".utf8.count) }
        XCTAssertEqual(reports.values.map(\.bytesCopied).max(), expectedBytes)
    }

    func testCancelledStreamingCopyRemovesInFlightPartialFile() async throws {
        let fixture = try Fixture()
        let source = fixture.root.appendingPathComponent("large.bin")
        let destination = fixture.root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try Data(repeating: 0x5a, count: 64 * 1024 * 1024).write(to: source)
        let stream = AsyncStream<FileOperationProgress>.makeStream(bufferingPolicy: .unbounded)
        let task = Task {
            await LocalFileOperations(capabilities: NoCloneCapabilities()).perform(
                .copy(sources: [source], destinationDirectory: destination),
                resolveConflict: { _ in .cancelRemaining }, progress: { stream.continuation.yield($0) }
            )
        }
        for await progress in stream.stream {
            if progress.bytesCopied >= 1024 * 1024 {
                task.cancel()
                break
            }
        }
        let report = await task.value
        stream.continuation.finish()
        XCTAssertTrue(report.wasCancelled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent(source.lastPathComponent).path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
    }

    func testOnlyUnsupportedTrashFailureGroupsForImmediateDeletion() throws {
        let fixture = try Fixture()
        let source = { fixture.root.appendingPathComponent($0) }
        let supported = source("supported.txt")
        let noTrash = source("no-trash.txt")
        let cocoaPermission = source("cocoa-permission.txt")
        let posixPermission = source("posix-permission.txt")
        let missing = source("missing.txt")
        let generic = source("generic-error.txt")
        let remote = PaneEntryReference.remote(profileID: "remote", path: "folder/remote.txt")
        let provider = FixtureTrashCapabilityProvider(failures: [
            "no-trash.txt": .cocoa(NSFeatureUnsupportedError),
            "cocoa-permission.txt": .cocoa(NSFileReadNoPermissionError),
            "posix-permission.txt": .posix(EACCES),
            "missing.txt": .cocoa(NSFileNoSuchFileError),
            "generic-error.txt": .custom
        ])

        let groups = DeleteSelectionGrouping.group(
            [.local(supported), .local(noTrash), .local(cocoaPermission), .local(posixPermission),
             .local(missing), .local(generic), remote],
            using: provider
        )

        XCTAssertEqual(groups.trash, [
            .local(supported), .local(cocoaPermission), .local(posixPermission), .local(missing), .local(generic)
        ])
        XCTAssertEqual(groups.immediate, [.local(noTrash), remote])
        XCTAssertEqual(groups.immediateVolumeNames.count, 1)
        XCTAssertFalse(groups.immediateVolumeNames[0].isEmpty)
    }

    func testOperationResultLineFormatsNameOnceBeforeStatusAndReason() {
        XCTAssertEqual(
            OperationResultLineFormatter.format(
                name: "movie.mkv", status: "Failed", reason: "“movie.mkv” couldn't be moved to the Trash."
            ),
            "movie.mkv — Failed: this item couldn't be moved to the Trash."
        )
    }
    func testTrashUnsupportedFailureExplainsPermanentDeleteWithoutRepeatingFilename() throws {
        let fixture = try Fixture()
        let source = fixture.root.appendingPathComponent("fixture.mkv")
        let unsupported = NSError(domain: NSCocoaErrorDomain, code: NSFeatureUnsupportedError)

        let message = try XCTUnwrap(TrashOperationFailure.noTrashMessage(for: unsupported, itemURL: source))

        XCTAssertTrue(message.contains("doesn't have a Trash"))
        XCTAssertTrue(message.contains("Delete Permanently"))
        XCTAssertFalse(message.contains(source.lastPathComponent))
        XCTAssertNil(TrashOperationFailure.noTrashMessage(
            for: NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError),
            itemURL: source
        ))
    }

    func testPermanentPaneDeletionReportsTheDeletedItem() async throws {
        let fixture = try Fixture()
        let source = fixture.root.appendingPathComponent("deleted-once.txt")
        try Data("delete fixture".utf8).write(to: source)
        let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: []))

        let report = await operations.perform(.delete([.local(source)]))

        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(report.items.count, 1)
        XCTAssertEqual(report.items.first?.source, .local(source))
        XCTAssertEqual(report.items.first?.outcome, .completed)
    }
}
private struct FixtureTrashCapabilityProvider: TrashCapabilityProviding {
    enum Failure: Sendable {
        case cocoa(Int)
        case posix(Int32)
        case custom
    }

    let failures: [String: Failure]

    func trashDirectory(for itemURL: URL) throws -> URL {
        switch failures[itemURL.lastPathComponent] {
        case .cocoa(let code):
            throw NSError(domain: NSCocoaErrorDomain, code: code)
        case .posix(let code):
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        case .custom:
            throw FixtureTrashCapabilityError()
        case nil:
            return URL(fileURLWithPath: "/fixture-trash")
        }
    }
}

private struct FixtureTrashCapabilityError: Error {}

private func aclDescription(_ descriptor: Int32) -> String? {
    guard let acl = Darwin.acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) else { return nil }
    defer { Darwin.acl_free(UnsafeMutableRawPointer(acl)) }
    var length: ssize_t = 0
    guard let text = Darwin.acl_to_text(acl, &length) else { return nil }
    defer { Darwin.free(UnsafeMutableRawPointer(text)) }
    return String(cString: text)
}

private final class Fixture {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("Wscommander-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }
}

private struct NoCloneCapabilities: FileSystemCapabilities {
    func volumeIdentifier(for url: URL) throws -> UInt64 { 1 }
    func cloneFile(from source: URL, to destination: URL) throws -> Bool { false }
}

private struct CrossVolumeCapabilities: FileSystemCapabilities {
    let sourcePrefix: String
    func volumeIdentifier(for url: URL) throws -> UInt64 { url.path.hasPrefix(sourcePrefix + "/") ? 1 : 2 }
    func cloneFile(from source: URL, to destination: URL) throws -> Bool { false }
}
private final class CloneRecordingCapabilities: FileSystemCapabilities, @unchecked Sendable {
    private let lock = NSLock()
    private var attempts = 0
    private var cloned = false
    private let platform = DarwinFileSystemCapabilities()

    var cloneAttempts: Int {
        lock.lock()
        defer { lock.unlock() }
        return attempts
    }

    var didClone: Bool { lock.withLock { cloned } }

    func volumeIdentifier(for url: URL) throws -> UInt64 { try platform.volumeIdentifier(for: url) }

    func cloneFile(from source: URL, to destination: URL) throws -> Bool {
        let cloned = try platform.cloneFile(from: source, to: destination)
        lock.lock()
        attempts += 1
        self.cloned = cloned
        lock.unlock()
        return cloned
    }
}
private struct CorruptCloneCapabilities: FileSystemCapabilities {
    func volumeIdentifier(for url: URL) throws -> UInt64 { 1 }
    func cloneFile(from source: URL, to destination: URL) throws -> Bool {
        try Data("corrupt clone output".utf8).write(to: destination)
        return true
    }
}


private final class ConflictConcurrencyRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var active = 0
    private var maximum = 0
    private var calls: [String: Int] = [:]

    var maximumConcurrent: Int { lock.lock(); defer { lock.unlock() }; return maximum }
    var totalCalls: Int { lock.lock(); defer { lock.unlock() }; return calls.values.reduce(0, +) }
    var perDestinationCalls: [String: Int] { lock.lock(); defer { lock.unlock() }; return calls }

    func enter(_ name: String) {
        lock.lock()
        active += 1
        maximum = max(maximum, active)
        calls[name, default: 0] += 1
        lock.unlock()
    }

    func leave(_ name: String) {
        lock.lock()
        active -= 1
        lock.unlock()
    }
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [FileOperationProgress] = []
    var values: [FileOperationProgress] { lock.lock(); defer { lock.unlock() }; return entries }
    func record(_ progress: FileOperationProgress) { lock.lock(); entries.append(progress); lock.unlock() }
}

private final class ResolutionRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var resolutions = 0

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return resolutions
    }

    func record() {
        lock.lock()
        resolutions += 1
        lock.unlock()
    }
}
