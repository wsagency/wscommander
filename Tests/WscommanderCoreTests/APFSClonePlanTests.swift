import Darwin
import Foundation
import XCTest
@testable import WscommanderCore

final class APFSClonePlanTests: XCTestCase {
    private struct FixtureTrash: TrashCapabilityProviding {
        let directory: URL
        func trashDirectory(for itemURL: URL) throws -> URL { directory }
    }

    private var fixture: URL!
    private var root: URL { fixture.appendingPathComponent("files", isDirectory: true) }
    private var trash: FixtureTrash { FixtureTrash(directory: fixture.appendingPathComponent("Trash", isDirectory: true)) }

    private func recoveredFile() throws -> URL {
        let folders = try FileManager.default.contentsOfDirectory(at: trash.directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(folders.count, 1)
        let folder = try XCTUnwrap(folders.first)
        XCTAssertTrue(folder.lastPathComponent.hasPrefix("WS Commander "))
        return folder.appendingPathComponent(second.lastPathComponent)
    }

    private var first: URL { root.appendingPathComponent("a") }
    private var second: URL { root.appendingPathComponent("b") }
    private let bytes = Data(repeating: 0x32, count: 512 * 1024)

    override func setUpWithError() throws {
        fixture = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        for directory in [fixture!, root, trash.directory] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        }
        try bytes.write(to: first)
        try bytes.write(to: second)
        var mount = statfs()
        XCTAssertEqual(statfs(root.path, &mount), 0)
        let type = withUnsafeBytes(of: &mount.f_fstypename) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        try XCTSkipUnless(type == "apfs", "These fixtures require APFS")
    }

    override func tearDownWithError() throws {
        if let fixture { try FileManager.default.removeItem(at: fixture) }
    }

    private func plan() throws -> APFSClonePlan {
        try APFSClonePlan(groups: DuplicateFinder.find(in: [root]).groups, selected: [first, second])
    }

    private func info(_ url: URL) throws -> stat {
        var value = stat()
        guard lstat(url.path, &value) == 0 else { throw CorePOSIXError(errno) }
        return value
    }

    private func storage(_ url: URL) throws -> APFSClonePlan.Storage {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        defer { close(fd) }
        return try APFSClonePlan.Storage(fd)
    }

    private func assertNoStaging() throws {
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted(), ["a", "b"])
    }

    func testQueuedReplacementSharesBlocksPreservesTargetMetadataAndWritesIndependently() async throws {
        XCTAssertEqual(chmod(second.path, 0o600), 0)
        XCTAssertEqual(setxattr(first.path, "wsc.keeper", "source", 6, 0, 0), 0)
        XCTAssertEqual(setxattr(second.path, "wsc.target", "target", 6, 0, 0), 0)
        let old = try info(second)
        let source = try info(first)
        let request = try plan()
        XCTAssertEqual(request.pairs.count, 1)
        XCTAssertEqual(request.estimatedBytes, UInt64(bytes.count))
        let queue = FileOperationQueue(operations: LocalFileOperations())
        let id = await queue.enqueue(.deduplicate(request, trash: trash))
        await queue.waitUntilFinished(id)
        let snapshot = await queue.snapshot()
        let report = try XCTUnwrap(snapshot.operations.first?.report)
        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(try info(first).st_ino, source.st_ino)
        let new = try info(second)
        XCTAssertNotEqual(new.st_ino, old.st_ino)
        let recovery = try recoveredFile()
        XCTAssertEqual(try info(recovery).st_ino, old.st_ino)
        XCTAssertEqual(try info(recovery).st_dev, old.st_dev)
        XCTAssertEqual(try Data(contentsOf: recovery), bytes)
        XCTAssertNotEqual(new.st_ino, source.st_ino)
        XCTAssertTrue(DuplicateVersion(new).sameMetadata(as: DuplicateVersion(old)))
        XCTAssertEqual(getxattr(second.path, "wsc.keeper", nil, 0, 0, 0), -1)
        var value = [UInt8](repeating: 0, count: 6)
        XCTAssertEqual(getxattr(second.path, "wsc.target", &value, value.count, 0, 0), 6)
        XCTAssertEqual(Data(value), Data("target".utf8))
        XCTAssertEqual(try storage(first).cloneID, try storage(second).cloneID)
        XCTAssertEqual(try storage(second).privateBytes, 0)
        XCTAssertEqual(try Data(contentsOf: second), bytes)
        XCTAssertTrue(try plan().pairs.isEmpty)
        let writer = try FileHandle(forWritingTo: second)
        try writer.write(contentsOf: Data([0x42]))
        try writer.close()
        XCTAssertEqual(try Data(contentsOf: first), bytes)
        XCTAssertEqual(try Data(contentsOf: second).first, 0x42)
        XCTAssertEqual(try info(second).st_ino, new.st_ino)
        try assertNoStaging()
    }

    func testPreservesTargetAccessControlList() throws {
        // The well-known macOS "everyone" group. Denying execute leaves the fixture readable.
        let text = "!#acl 1\ngroup:ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C:everyone:12:deny:execute\n"
        let list = try XCTUnwrap(acl_from_text(text))
        defer { acl_free(UnsafeMutableRawPointer(list)) }
        XCTAssertEqual(acl_set_file(second.path, ACL_TYPE_EXTENDED, list), 0)
        let pair = try XCTUnwrap(plan().pairs.first)
        try APFSClonePlan.replace(pair, trash: trash)
        let copied = try XCTUnwrap(acl_get_file(second.path, ACL_TYPE_EXTENDED))
        defer { acl_free(UnsafeMutableRawPointer(copied)) }
        let description = try XCTUnwrap(acl_to_text(copied, nil))
        defer { acl_free(UnsafeMutableRawPointer(description)) }
        XCTAssertTrue(String(cString: description).contains(":deny:execute"))
        XCTAssertEqual(try storage(first).cloneID, try storage(second).cloneID)
    }

    func testCrossDeviceGateAndSelection() throws {
        let device = try info(first).st_dev
        XCTAssertThrowsError(try APFSClonePlan.requireSameVolume(device, device &+ 1)) {
            XCTAssertEqual(($0 as? CorePOSIXError)?.code, EXDEV)
        }
        let groups = try DuplicateFinder.find(in: [root]).groups
        XCTAssertTrue(try APFSClonePlan(groups: groups, selected: [second]).pairs.isEmpty)
        let other = root.appendingPathComponent("other")
        try bytes.write(to: other)
        let all = try DuplicateFinder.find(in: [root]).groups
        XCTAssertEqual(try APFSClonePlan(groups: all, selected: [first, other]).pairs.map(\.target.url), [other])
    }

    func testRejectsHardLinksBundlesAndSymlinkedParents() throws {
        let link = root.appendingPathComponent("link")
        try FileManager.default.linkItem(at: second, to: link)
        XCTAssertTrue(try plan().pairs.isEmpty)
        let bundle = root.appendingPathComponent("Tool.APP", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: false)
        let inner = bundle.appendingPathComponent("binary")
        try bytes.write(to: inner)
        let alias = root.appendingPathComponent("alias", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: bundle)
        for file in [inner, alias.appendingPathComponent("binary")] {
            let groups = try DuplicateFinder.find(in: [first, file]).groups
            XCTAssertEqual(groups.count, 1)
            XCTAssertTrue(try APFSClonePlan(groups: groups, selected: [first, file]).pairs.isEmpty)
        }
    }

    func testSameBytesAtNewInodeAndChangedCanonicalAreNotApproved() throws {
        let stale = try XCTUnwrap(plan().pairs.first)
        try bytes.write(to: second, options: .atomic)
        let now = try info(second)
        XCTAssertThrowsError(try APFSClonePlan.replace(stale, trash: trash))
        let pair = try XCTUnwrap(plan().pairs.first)
        var changed = bytes
        changed[changed.endIndex - 1] = 0xff
        try changed.write(to: first)
        XCTAssertThrowsError(try APFSClonePlan.replace(pair, trash: trash))
        XCTAssertEqual(try Data(contentsOf: first), changed)
        XCTAssertEqual(try Data(contentsOf: second), bytes)
        XCTAssertEqual(try info(second).st_ino, now.st_ino)
        try assertNoStaging()
    }

    func testExistingClonesBecomeKeepersForAnEarlierPrivateCopy() throws {
        let third = root.appendingPathComponent("c")
        XCTAssertEqual(clonefile(second.path, third.path, 0), 0)
        let request = try APFSClonePlan(groups: DuplicateFinder.find(in: [root]).groups, selected: [first, second, third])
        XCTAssertEqual(request.pairs.map(\.target.url), [first])
        XCTAssertEqual(request.pairs.map(\.keeper.url), [second])
        try APFSClonePlan.replace(XCTUnwrap(request.pairs.first), trash: trash)
        XCTAssertEqual(try storage(first).cloneID, try storage(third).cloneID)
    }

    func testLinkSubstitutionAfterScanAndTargetMetadataChangesAreRejected() throws {
        let request = try XCTUnwrap(plan().pairs.first)
        XCTAssertEqual(chmod(second.path, 0o400), 0)
        XCTAssertThrowsError(try APFSClonePlan.replace(request, trash: trash))
        let afterChange = try XCTUnwrap(plan().pairs.first)
        try FileManager.default.removeItem(at: second)
        try FileManager.default.createSymbolicLink(at: second, withDestinationURL: first)
        XCTAssertThrowsError(try APFSClonePlan.replace(afterChange, trash: trash))
        XCTAssertEqual(try info(second).st_mode & S_IFMT, S_IFLNK)
        XCTAssertEqual(try Data(contentsOf: first), bytes)
        try assertNoStaging()
    }

    func testStagingNameTakeoverNeverDeletesAnUnrelatedFile() throws {
        let pair = try XCTUnwrap(plan().pairs.first)
        let other = Data("another file".utf8)
        let before = try info(second)
        XCTAssertThrowsError(try APFSClonePlan.replace(pair, trash: trash, inspect: { step, staged in
            if step == .beforeSwap { try other.write(to: staged, options: .atomic) }
        })) { error in
            guard let retained = (error as? APFSClonePlan.Retained)?.url else { return XCTFail("Expected recovery path") }
            XCTAssertEqual(try? Data(contentsOf: retained), other)
        }
        XCTAssertEqual(try info(second).st_ino, before.st_ino)
    }

    /// Keep a writable mapping open before the scan. No msync or unmap
    /// occurs until after the replacement has been accepted or refused.
    private func mappedWrite(to url: URL, body: (UnsafeMutableRawPointer) throws -> Void) throws {
        let fd = open(url.path, O_RDWR | O_CLOEXEC)
        guard fd >= 0 else { throw CorePOSIXError(errno) }
        let page = mmap(nil, bytes.count, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0)
        let code = errno
        close(fd) // Only the mapping survives the scan.
        guard let page, page != MAP_FAILED else { throw CorePOSIXError(code) }
        defer { munmap(page, bytes.count) }
        try body(page)
    }

    func testUnsyncedMappedTargetEditAfterHashSurvivesRollback() throws {
        try mappedWrite(to: second) { page in
            let pair = try XCTUnwrap(plan().pairs.first)
            let original = try info(second)
            var injected = false
            XCTAssertThrowsError(try APFSClonePlan.replace(pair, trash: trash, inspect: { step, _ in
                guard step == .beforeSwap else { return }
                page.storeBytes(of: UInt8(0x71), as: UInt8.self)
                injected = true
                XCTAssertEqual(try Data(contentsOf: self.second).first, 0x71)
            }))
            XCTAssertTrue(injected)
            XCTAssertEqual(try info(second).st_ino, original.st_ino)
            XCTAssertEqual(try Data(contentsOf: second).first, 0x71)
            XCTAssertEqual(try Data(contentsOf: first), bytes)
            try assertNoStaging()
        }
    }

    func testUnsyncedMappedKeeperEditDuringTargetHashDoesNotPropagate() throws {
        try mappedWrite(to: first) { page in
            let pair = try XCTUnwrap(plan().pairs.first)
            let original = try info(second)
            var reads = 0
            XCTAssertThrowsError(try APFSClonePlan.replace(pair, trash: trash, checkpoint: {
                reads += 1
                // Two 256 KiB chunks and EOF have completed for the keeper.
                if reads == 4 { page.storeBytes(of: UInt8(0x72), as: UInt8.self) }
            }))
            XCTAssertGreaterThanOrEqual(reads, 4)
            XCTAssertEqual(try info(second).st_ino, original.st_ino)
            XCTAssertEqual(try Data(contentsOf: second), bytes)
            XCTAssertEqual(try Data(contentsOf: first).first, 0x72)
            try assertNoStaging()
        }
    }

    func testMappedEditToDisplacedFileAfterSwapIsRestored() throws {
        try mappedWrite(to: second) { page in
            let pair = try XCTUnwrap(plan().pairs.first)
            let original = try info(second)
            XCTAssertThrowsError(try APFSClonePlan.replace(pair, trash: trash, inspect: { step, _ in
                if step == .afterSwap { page.storeBytes(of: UInt8(0x73), as: UInt8.self) }
            }))
            XCTAssertEqual(try info(second).st_ino, original.st_ino)
            XCTAssertEqual(try Data(contentsOf: second).first, 0x73)
            try assertNoStaging()
        }
    }

    func testMappedWriteBehindFinalReadAndAfterReturnKeepsTheOriginalInode() throws {
        // Match the 64 MiB reproduction without keeping two large buffers.
        for url in [first, second] {
            let writer = try FileHandle(forWritingTo: url)
            defer { try? writer.close() }
            for _ in 0..<128 { try writer.write(contentsOf: bytes) }
        }
        func prefix(_ url: URL) throws -> Data {
            let reader = try FileHandle(forReadingFrom: url)
            defer { try? reader.close() }
            return try XCTUnwrap(reader.read(upToCount: 2))
        }
        try mappedWrite(to: second) { page in
            let original = try info(second)
            var chunks = 0
            let report = try plan().perform(trash: trash, finalReadCheckpoint: {
                chunks += 1
                // The first page has already been consumed by the last hash.
                if chunks == 2 { page.storeBytes(of: UInt8(0x74), as: UInt8.self) }
            }, progress: { _ in })
            XCTAssertGreaterThanOrEqual(chunks, 2)
            // Some hosts update ctime in time for safe rollback.
            let restored = try info(second).st_ino == original.st_ino
            let recovered = try restored ? second : recoveredFile()
            XCTAssertEqual(report.items.first?.outcome == .completed, !restored)
            XCTAssertEqual(try info(recovered).st_ino, original.st_ino)
            XCTAssertEqual(try info(recovered).st_dev, original.st_dev)
            XCTAssertEqual(try prefix(recovered).first, 0x74)
            page.storeBytes(of: UInt8(0x75), toByteOffset: 1, as: UInt8.self)
            XCTAssertEqual(try prefix(recovered), Data([0x74, 0x75]))
            XCTAssertEqual(try prefix(first), bytes.prefix(2))
            if !restored { XCTAssertEqual(try prefix(second), bytes.prefix(2)) }
            try assertNoStaging()
        }
    }

    func testRetainedOriginalHasRecoveryPathAndNeutralInstructions() throws {
        let original = try info(second)
        let plan = try APFSClonePlan(groups: DuplicateFinder.find(in: [root]).groups, selected: [first, second],
                                     recoveryMessage: "Inspect both versions")
        var changed = false
        let report = plan.perform(trash: trash, finalReadCheckpoint: {
            guard !changed else { return }
            changed = true
            do { try Data("edited clone".utf8).write(to: self.second) }
            catch { XCTFail("Could not edit the clone") }
        }, progress: { _ in })
        guard case .partialOutput(let url?, let message) = report.items.first?.outcome else {
            return XCTFail("Missing retained original")
        }
        XCTAssertEqual(message, "Inspect both versions")
        XCTAssertEqual(try info(url).st_ino, original.st_ino)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertEqual(try Data(contentsOf: second), Data("edited clone".utf8))
    }

    func testUnavailableTrashFailsWithoutReplacingTheOriginal() throws {
        let original = try info(second)
        try FileManager.default.removeItem(at: trash.directory)
        let report = try plan().perform(trash: trash, progress: { _ in })
        guard case .failed = report.items.first?.outcome else { return XCTFail("Expected failure") }
        XCTAssertEqual(try info(second).st_ino, original.st_ino)
        XCTAssertEqual(try Data(contentsOf: second), bytes)
        try assertNoStaging()
    }

    func testTrashReplacedAfterSwapRestoresOriginalAndKeepsPublishedClone() throws {
        let pair = try XCTUnwrap(plan().pairs.first)
        let original = try info(second)
        var published: ino_t?
        XCTAssertThrowsError(try APFSClonePlan.replace(pair, trash: trash, inspect: { step, _ in
            guard step == .afterSwap else { return }
            published = try self.info(self.second).st_ino
            try FileManager.default.removeItem(at: self.trash.directory)
            try FileManager.default.createDirectory(at: self.trash.directory, withIntermediateDirectories: false)
        })) { error in
            guard let retained = (error as? APFSClonePlan.Retained)?.url else { return XCTFail("Expected recovery path") }
            XCTAssertEqual(try? self.info(retained).st_ino, published)
        }
        XCTAssertNotNil(published)
        XCTAssertEqual(try info(second).st_ino, original.st_ino)
        XCTAssertEqual(try Data(contentsOf: second), bytes)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: trash.directory.path).isEmpty)
    }

    func testPreSwapEditIsKept() throws {
        let pair = try XCTUnwrap(plan().pairs.first)
        let edit = Data("edited after verification".utf8)
        XCTAssertThrowsError(try APFSClonePlan.replace(pair, trash: trash, inspect: { step, _ in
            if step == .beforeSwap { try edit.write(to: self.second) }
        }))
        XCTAssertEqual(try Data(contentsOf: second), edit)
        try assertNoStaging()
    }

    func testFailureAfterSwapRollsBackOriginalInode() throws {
        let pair = try XCTUnwrap(plan().pairs.first)
        let before = try info(second)
        var observedSwap = false
        XCTAssertThrowsError(try APFSClonePlan.replace(pair, trash: trash, inspect: { step, backup in
            if step == .afterSwap {
                observedSwap = true
                XCTAssertEqual(try self.info(backup).st_ino, before.st_ino)
                XCTAssertNotEqual(try self.info(self.second).st_ino, before.st_ino)
                throw CorePOSIXError(EIO)
            }
        }))
        XCTAssertTrue(observedSwap)
        XCTAssertEqual(try info(second).st_ino, before.st_ino)
        XCTAssertEqual(try Data(contentsOf: second), bytes)
        try assertNoStaging()
    }

    func testAutomationCannotSubmitEvenWithPermission() async throws {
        XCTAssertEqual(AutomationCommandPolicy.policy(for: "utility.findDuplicates"), .denied)
        let request = try plan()
        let before = try info(second)
        let queue = FileOperationQueue(operations: LocalFileOperations())
        let id = await queue.enqueue(.deduplicate(request, trash: trash), id: UUID(), authority: OperationAuthority(holds: { true }))
        await queue.waitUntilFinished(id)
        let snapshot = await queue.snapshot()
        guard case .failed = snapshot.operations.first?.state else { return XCTFail("Expected denied API operation") }
        XCTAssertEqual(try info(second).st_ino, before.st_ino)
        try assertNoStaging()
    }

    func testCancellationBeforeSwapCleansCloneAndKeepsOriginal() throws {
        let pair = try XCTUnwrap(plan().pairs.first)
        let before = try info(second)
        XCTAssertThrowsError(try APFSClonePlan.replace(pair, trash: trash, inspect: { step, _ in
            if step == .beforeSwap { throw CancellationError() }
        })) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(try info(second).st_ino, before.st_ino)
        try assertNoStaging()
    }

    func testRollbackKeepsInPlaceEditToPublishedClone() throws {
        let pair = try XCTUnwrap(plan().pairs.first)
        let edit = Data("editing the clone".utf8)
        XCTAssertThrowsError(try APFSClonePlan.replace(pair, trash: trash, inspect: { step, _ in
            if step == .afterSwap { try edit.write(to: self.second) }
        })) { error in
            guard let backup = (error as? APFSClonePlan.Retained)?.url else { return XCTFail("Expected recovery path") }
            XCTAssertEqual(try? Data(contentsOf: backup), self.bytes)
        }
        XCTAssertEqual(try Data(contentsOf: second), edit)
        XCTAssertEqual(try Data(contentsOf: first), bytes)
    }

    func testRollbackDoesNotOverwriteNewArrival() throws {
        let pair = try XCTUnwrap(plan().pairs.first)
        let original = try info(second)
        let arrival = Data("new arrival".utf8)
        XCTAssertThrowsError(try APFSClonePlan.replace(pair, trash: trash, inspect: { step, _ in
            if step == .afterSwap { try arrival.write(to: self.second, options: .atomic) }
        })) { error in
            guard let backup = (error as? APFSClonePlan.Retained)?.url else { return XCTFail("Expected recovery path, got \(error)") }
            XCTAssertEqual(try? self.info(backup).st_ino, original.st_ino)
            XCTAssertEqual(try? Data(contentsOf: backup), self.bytes)
        }
        XCTAssertEqual(try Data(contentsOf: second), arrival)
    }
}
