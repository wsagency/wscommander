import Darwin
import Foundation
import os
import XCTest
@testable import WscommanderCore

/// A rename onto a name that is taken never merges folders and never destroys data before it
/// succeeds: Keep Both, Skip and Cancel everywhere, and Overwrite only for a file onto a file
/// where the provider replaces it in one atomic step.
final class RenameRulesTests: XCTestCase {
    private var fixture: AutomationFixture!

    override func setUpWithError() throws {
        fixture = try AutomationFixture(self)
    }

    private enum Shape: String, CaseIterable {
        case fileOntoFile, fileOntoFolder, folderOntoFile, folderOntoFolder
        var sourceIsFolder: Bool { self == .folderOntoFile || self == .folderOntoFolder }
        var targetIsFolder: Bool { self == .fileOntoFolder || self == .folderOntoFolder }
        var sourceName: String { sourceIsFolder ? "src" : "src.txt" }
        var targetName: String { targetIsFolder ? "dst" : "dst.txt" }
        var keptBothName: String { targetIsFolder ? "dst (2)" : (sourceIsFolder ? "dst.txt (2)" : "dst (2).txt") }
    }

    private func resolver(_ log: ConflictLog, _ answer: ConflictResolution) -> PaneFileOperations.ConflictResolver {
        { conflict in log.add(conflict); return answer }
    }

    // MARK: Local

    private var localOperations: PaneFileOperations { PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [])) }

    func testMountedSMBInteractiveRenameToFreeNameKeepsTheFileIdentity() async throws {
        let folder = try makeLocalCase(.fileOntoFile, "smb-free")
        let source = folder.appendingPathComponent("src.txt")
        let target = folder.appendingPathComponent("renamed.srt")
        let before = try XCTUnwrap(StagedEntry.identity(at: source))
        let questions = ConflictLog()
        let report = try await renameOnSimulatedSMB(folder, to: target.lastPathComponent, resolve: resolver(questions, .cancelRemaining))
        XCTAssertTrue(report.succeeded, "\(report.items)")
        XCTAssertTrue(questions.conflicts.isEmpty)
        XCTAssertNil(StagedEntry.identity(at: source))
        XCTAssertEqual(StagedEntry.identity(at: target), before)
        XCTAssertEqual(try tree(folder), ["renamed.srt": "source", "dst.txt": "target"])
    }

    func testMountedSMBReservationUsesSeparateMetadataViewsForPublicationAndCleanup() async throws {
        let longName = "Synthetic.Episode.2026.1080p.WEBRip.x264.AAC5.1-[YTS.GG - YTS.BZ].srt"
        for (target, shouldFail) in [(longName, false), (longName, true), ("dst.txt", false), ("dst.txt", true)] {
            let folder = try makeLocalCase(.fileOntoFile, "smb-reservation-times-\(target)-\(shouldFail)")
            let original = try XCTUnwrap(StagedEntry.identity(at: folder.appendingPathComponent("src.txt")))
            let previous = try XCTUnwrap(StagedEntry.identity(at: folder.appendingPathComponent("dst.txt")))
            let system = LocalFileOperations.InteractiveRenameSystem(isSMB: { _ in true }, rename: { directory, from, to, flags in
                if shouldFail && flags == 0 && from == "src.txt" { return EACCES }
                return Self.simulatedSMBRename(directory, from, to, flags)
            }, readReservation: { descriptor, info in
                let result = Darwin.fstat(descriptor, &info)
                if result == 0 {
                    info.st_birthtimespec.tv_nsec ^= 1
                    info.st_mtimespec.tv_nsec ^= 1
                    info.st_ctimespec.tv_sec -= 1
                    info.st_mode ^= mode_t(S_IWUSR)
                }
                return result
            })
            let questions = ConflictLog()
            let report = try await renameOnSimulatedSMB(folder, to: target, system: system, resolve: resolver(questions, .replace))
            XCTAssertEqual(questions.conflicts.count, target == "dst.txt" ? 1 : 0)
            if shouldFail {
                guard case .failed(let message)? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
                XCTAssertTrue(message.contains(CorePOSIXError(EACCES).localizedDescription), message)
                XCTAssertEqual(try tree(folder), ["src.txt": "source", "dst.txt": "target"])
                XCTAssertEqual(StagedEntry.identity(at: folder.appendingPathComponent("dst.txt")), previous)
            } else {
                XCTAssertTrue(report.succeeded, "\(report.items)")
                XCTAssertEqual(StagedEntry.identity(at: folder.appendingPathComponent(target)), original)
                XCTAssertEqual(try tree(folder), target == "dst.txt" ? [target: "source"] : [target: "source", "dst.txt": "target"])
            }
        }
    }

    func testMountedSMBReservationRefusesADifferentEmptyFileAtItsName() async throws {
        let folder = try makeLocalCase(.fileOntoFile, "smb-reservation-swapped")
        let target = folder.appendingPathComponent("new.srt")
        let moved = folder.appendingPathComponent("moved-reservation.srt")
        let system = LocalFileOperations.InteractiveRenameSystem(isSMB: { _ in true }, rename: { _, _, _, flags in
            if flags == UInt32(RENAME_EXCL) { return ENOTSUP }
            XCTFail("A competing file must prevent the native rename.")
            return EIO
        }, readReservation: { descriptor, info in
            let result = Darwin.fstat(descriptor, &info)
            guard result == 0 else { return result }
            do {
                try FileManager.default.moveItem(at: target, to: moved)
                try Data().write(to: target, options: .withoutOverwriting)
            } catch { XCTFail("Could not replace the reservation fixture: \(error)") }
            return result
        })
        let report = try await renameOnSimulatedSMB(folder, to: target.lastPathComponent, system: system)
        guard case .failed(let message)? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
        XCTAssertTrue(message.contains(target.path), message)
        XCTAssertNotEqual(StagedEntry.identity(at: target), StagedEntry.identity(at: moved))
        XCTAssertEqual(try tree(folder), ["src.txt": "source", "dst.txt": "target", "new.srt": "", "moved-reservation.srt": ""])
    }

    func testMountedSMBReservationRefusesAChangedMarkerBeforeItsFirstSnapshot() async throws {
        let folder = try makeLocalCase(.fileOntoFile, "smb-reservation-marker-changed")
        let target = folder.appendingPathComponent("new.srt")
        let system = LocalFileOperations.InteractiveRenameSystem(isSMB: { _ in true }, rename: { _, _, _, flags in
            if flags == UInt32(RENAME_EXCL) { return ENOTSUP }
            XCTFail("A changed reservation marker must prevent the native rename.")
            return EIO
        }, readReservation: { descriptor, info in
            // Change the contents in place before either metadata baseline is recorded.
            let result = Darwin.fstat(descriptor, &info)
            guard result == 0, info.st_size > 0 else { return result }
            let writer = Darwin.open(target.path, O_WRONLY | O_NOFOLLOW | O_CLOEXEC)
            guard writer >= 0 else { XCTFail("Could not open reservation fixture"); return -1 }
            defer { _ = Darwin.close(writer) }
            var byte: UInt8 = 0x58
            XCTAssertEqual(Darwin.pwrite(writer, &byte, 1, 0), 1)
            return Darwin.fstat(descriptor, &info)
        })
        let report = try await renameOnSimulatedSMB(folder, to: target.lastPathComponent, system: system)
        guard case .failed(let message)? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
        XCTAssertTrue(message.contains(target.path), message)
        var contents = try tree(folder)
        XCTAssertTrue(try XCTUnwrap(contents.removeValue(forKey: target.lastPathComponent)).hasPrefix("XS Commander rename reservation "))
        XCTAssertEqual(contents, ["src.txt": "source", "dst.txt": "target"])
    }

    func testMountedSMBReservationKeepsFileModifiedBeforePathSnapshot() async throws {
        let folder = try makeLocalCase(.fileOntoFile, "smb-reservation-early-metadata")
        let target = folder.appendingPathComponent("new.srt")
        let attribute = "com.wsagency.rename-fixture"
        let system = LocalFileOperations.InteractiveRenameSystem(isSMB: { _ in true }, rename: { _, _, _, flags in
            if flags == UInt32(RENAME_EXCL) { return ENOTSUP }
            XCTFail("An edited reservation must prevent the native rename.")
            return EACCES
        }, readReservation: { descriptor, info in
            let result = Darwin.fstat(descriptor, &info)
            guard result == 0, info.st_size > 0 else { return result }
            // Add an attribute after marker preparation but before it has a ctime baseline.
            if Darwin.getxattr(target.path, attribute, nil, 0, 0, XATTR_NOFOLLOW) < 0 {
                let value: UInt8 = 1
                XCTAssertEqual(withUnsafePointer(to: value) {
                    Darwin.setxattr(target.path, attribute, $0, 1, 0, XATTR_NOFOLLOW)
                }, 0)
            }
            return Darwin.fstat(descriptor, &info)
        })
        let report = try await renameOnSimulatedSMB(folder, to: target.lastPathComponent, system: system)
        guard case .failed(let message)? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
        XCTAssertTrue(message.contains(target.path), message)
        var contents = try tree(folder)
        XCTAssertTrue(try XCTUnwrap(contents.removeValue(forKey: target.lastPathComponent)).hasPrefix("WS Commander rename reservation "))
        XCTAssertEqual(contents, ["src.txt": "source", "dst.txt": "target"])
        XCTAssertEqual(Darwin.getxattr(target.path, attribute, nil, 0, 0, XATTR_NOFOLLOW), 1)
    }

    func testMountedSMBReservationKeepsFileModifiedAfterPathSnapshot() async throws {
        let folder = try makeLocalCase(.fileOntoFile, "smb-reservation-metadata")
        let target = folder.appendingPathComponent("new.srt")
        let report = try await renameOnSimulatedSMB(folder, to: target.lastPathComponent, system: smbSystem { directory, _, name, flags in
            if flags == UInt32(RENAME_EXCL) { return ENOTSUP }
            // Changes ctime while keeping the same inode, length and modification time.
            let value: UInt8 = 1
            XCTAssertEqual(withUnsafePointer(to: value) {
                Darwin.setxattr(target.path, "com.wsagency.rename-fixture", $0, 1, 0, XATTR_NOFOLLOW)
            }, 0)
            XCTAssertNotNil(StagedEntry.identity(named: name, in: directory))
            return EACCES
        })
        guard case .failed(let message)? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
        XCTAssertTrue(message.contains(target.path), message)
        var contents = try tree(folder)
        XCTAssertTrue(try XCTUnwrap(contents.removeValue(forKey: target.lastPathComponent)).hasPrefix("WS Commander rename reservation "))
        XCTAssertEqual(contents, ["src.txt": "source", "dst.txt": "target"])
        XCTAssertEqual(Darwin.getxattr(target.path, "com.wsagency.rename-fixture", nil, 0, 0, XATTR_NOFOLLOW), 1)
    }

    func testMountedSMBReservationRequiresACompatiblePrivateModeBeforeFirstSnapshot() async throws {
        for (mode, shouldSucceed) in [(mode_t(0o640), false), (mode_t(0o604), false), (mode_t(0o1600), false),
                                      (mode_t(0o400), true), (mode_t(0o700), true)] {
            let folder = try makeLocalCase(.fileOntoFile, "smb-reservation-initial-mode-\(mode)")
            let target = folder.appendingPathComponent("new.srt")
            let needsChange = OSAllocatedUnfairLock(initialState: true)
            let system = LocalFileOperations.InteractiveRenameSystem(isSMB: { _ in true }, rename: { directory, from, to, flags in
                if flags == 0 && !shouldSucceed { XCTFail("A broader reservation mode must prevent native rename.") }
                return Self.simulatedSMBRename(directory, from, to, flags)
            }, readReservation: { descriptor, info in
                needsChange.withLock { needsChange in
                    if needsChange { XCTAssertEqual(Darwin.fchmod(descriptor, mode), 0) }
                    needsChange = false
                }
                return Darwin.fstat(descriptor, &info)
            })
            let report = try await renameOnSimulatedSMB(folder, to: target.lastPathComponent, system: system)
            if shouldSucceed {
                XCTAssertTrue(report.succeeded, "\(report.items)")
                XCTAssertEqual(try tree(folder), ["dst.txt": "target", "new.srt": "source"])
            } else {
                guard case .failed(let message)? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
                XCTAssertTrue(message.contains(target.path), message)
                XCTAssertEqual(try tree(folder), ["src.txt": "source", "dst.txt": "target", "new.srt": ""])
                var info = stat()
                XCTAssertEqual(Darwin.lstat(target.path, &info), 0)
                XCTAssertEqual(info.st_mode & 0o7777, mode)
            }
        }
    }

    func testMountedSMBReservationAllowsSystemManagedXattrsAndOverwritesEmptyMACLFile() async throws {
        let maclValue = Data(repeating: 0xAB, count: 72)
        let provenanceValue = Data(repeating: 0xCD, count: 11)
        let userAttr = "com.wsagency.rename-fixture"

        for (label, attrs, shouldSucceed) in [
            ("macl-only", [("com.apple.macl", maclValue)], true),
            ("provenance-and-macl", [("com.apple.provenance", provenanceValue), ("com.apple.macl", maclValue)], true),
            ("macl-plus-user", [("com.apple.macl", maclValue), (userAttr, Data([1]))], false)
        ] {
            for overwriteEmpty in [false, true] {
                let folder = try makeLocalCase(.fileOntoFile, "smb-xattr-\(label)-\(overwriteEmpty)")
                let targetName = overwriteEmpty ? "dst.txt" : "new.srt"
                let target = folder.appendingPathComponent(targetName)
                if overwriteEmpty {
                    // Reproduce a 0-byte 0600 file carrying com.apple.macl in the same folder.
                    try FileManager.default.removeItem(at: target)
                    let fd = Darwin.open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
                    XCTAssertGreaterThanOrEqual(fd, 0)
                    maclValue.withUnsafeBytes {
                        XCTAssertEqual(Darwin.fsetxattr(fd, "com.apple.macl", $0.baseAddress, $0.count, 0, 0), 0)
                    }
                    _ = Darwin.close(fd)
                }
                let attached = OSAllocatedUnfairLock(initialState: Set<StagedEntry.Identity>())
                let system = LocalFileOperations.InteractiveRenameSystem(isSMB: { _ in true }, rename: { directory, from, to, flags in
                    if flags == 0 && !shouldSucceed { XCTFail("A user extended attribute must prevent native rename.") }
                    return Self.simulatedSMBRename(directory, from, to, flags)
                }, readReservation: { descriptor, info in
                    if let identity = StagedEntry.identity(of: descriptor) {
                        let firstVisit = attached.withLock { seen in seen.insert(identity).inserted }
                        if firstVisit {
                            for (name, value) in attrs {
                                value.withUnsafeBytes {
                                    XCTAssertEqual(Darwin.fsetxattr(descriptor, name, $0.baseAddress, $0.count, 0, 0), 0)
                                }
                            }
                        }
                    }
                    return Darwin.fstat(descriptor, &info)
                })
                let questions = ConflictLog()
                let report = try await renameOnSimulatedSMB(folder, to: targetName, system: system,
                                                            resolve: resolver(questions, .replace))
                XCTAssertEqual(questions.conflicts.count, overwriteEmpty ? 1 : 0, "\(label) overwrite=\(overwriteEmpty)")
                if shouldSucceed {
                    XCTAssertTrue(report.succeeded, "\(label) overwrite=\(overwriteEmpty): \(report.items)")
                    XCTAssertEqual(try tree(folder), overwriteEmpty ? ["dst.txt": "source"] : ["dst.txt": "target", "new.srt": "source"])
                } else {
                    guard case .failed? = report.items.first?.outcome else {
                        XCTFail("\(label) overwrite=\(overwriteEmpty): \(report.items)")
                        continue
                    }
                    let contents = try tree(folder)
                    XCTAssertEqual(contents["src.txt"], "source")
                    if overwriteEmpty {
                        XCTAssertEqual(contents["dst.txt"], "")
                        let backup = try XCTUnwrap(contents.keys.first { $0.hasPrefix(InteractiveRenameSource.smbBackupNamePrefix) })
                        XCTAssertEqual(Darwin.getxattr(folder.appendingPathComponent(backup).path, userAttr, nil, 0, 0, XATTR_NOFOLLOW), 1)
                    } else {
                        XCTAssertEqual(contents["dst.txt"], "target")
                        XCTAssertEqual(Darwin.getxattr(target.path, userAttr, nil, 0, 0, XATTR_NOFOLLOW), 1)
                    }
                }
            }
        }
    }

    func testMountedSMBReservationToleratesStalePreWriteTimestampsBeforeFreshReaderOpen() async throws {
        for overwrite in [false, true] {
            let folder = try makeLocalCase(.fileOntoFile, "smb-stale-write-times-\(overwrite)")
            let targetName = overwrite ? "dst.txt" : "new.srt"
            let emptyReads = OSAllocatedUnfairLock(initialState: [StagedEntry.Identity: Int]())
            let refreshed = OSAllocatedUnfairLock(initialState: Set<StagedEntry.Identity>())
            let system = LocalFileOperations.InteractiveRenameSystem(isSMB: { _ in true }, rename: Self.simulatedSMBRename,
                                                                     readReservation: { descriptor, info in
                let result = Darwin.fstat(descriptor, &info)
                guard result == 0, let identity = StagedEntry.identity(of: descriptor) else { return result }
                if info.st_size == 0 {
                    // Model smbfs advancing ctime slightly between the first empty handle stat
                    // and the post-fstatat stat when macOS attaches com.apple.macl on create.
                    let visit = emptyReads.withLock { counts in
                        let next = (counts[identity] ?? 0) + 1
                        counts[identity] = next
                        return next
                    }
                    if visit == 1 {
                        info.st_ctimespec.tv_sec -= 1
                    }
                    return result
                }
                // Model smbfs returning stale pre-write mtime/ctime on the creating handle
                // after fsync until the write handle closes and a fresh reader opens.
                if !refreshed.withLock({ $0.contains(identity) }) {
                    info.st_mtimespec.tv_sec -= 2
                    info.st_ctimespec.tv_sec -= 2
                }
                return result
            }, closeReservationReader: { descriptor in
                if let identity = StagedEntry.identity(of: descriptor) {
                    refreshed.withLock { _ = $0.insert(identity) }
                }
                return Darwin.close(descriptor)
            })
            let report = try await renameOnSimulatedSMB(folder, to: targetName, system: system, resolve: { _ in .replace })
            XCTAssertTrue(report.succeeded, "overwrite=\(overwrite): \(report.items)")
            XCTAssertEqual(try tree(folder), overwrite ? ["dst.txt": "source"] : ["dst.txt": "target", "new.srt": "source"])
        }
    }

    func testMountedSMBReservationPreservesAnACLPresentBeforeFirstSnapshot() async throws {
        for inherited in [false, true] {
            let folder = try makeLocalCase(.fileOntoFile, "smb-reservation-initial-acl-\(inherited)")
            let target = folder.appendingPathComponent("new.srt")
            if inherited {
                _ = try ProcessGroupRunner.run(executable: "/bin/chmod",
                                               arguments: ["+a", "everyone allow read,file_inherit", folder.path])
            }
            let needsChange = OSAllocatedUnfairLock(initialState: !inherited)
            let system = LocalFileOperations.InteractiveRenameSystem(isSMB: { _ in true }, rename: { _, _, _, flags in
                if flags == 0 { XCTFail("An ACL present on the reservation must prevent native rename.") }
                return ENOTSUP
            }, readReservation: { descriptor, info in
                needsChange.withLock { needsChange in
                    if needsChange {
                        do {
                            _ = try ProcessGroupRunner.run(executable: "/bin/chmod",
                                                           arguments: ["+a", "everyone allow read", target.path])
                        } catch { XCTFail("Could not add the fixture ACL: \(error)") }
                    }
                    needsChange = false
                }
                return Darwin.fstat(descriptor, &info)
            })
            let report = try await renameOnSimulatedSMB(folder, to: target.lastPathComponent, system: system)
            guard case .failed(let message)? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
            XCTAssertTrue(message.contains(target.path), message)
            XCTAssertEqual(try tree(folder), ["src.txt": "source", "dst.txt": "target", "new.srt": ""])
            let acl = try XCTUnwrap(Darwin.acl_get_file(target.path, ACL_TYPE_EXTENDED))
            defer { Darwin.acl_free(UnsafeMutableRawPointer(acl)) }
            var first: acl_entry_t?
            XCTAssertEqual(Darwin.acl_get_entry(acl, ACL_FIRST_ENTRY.rawValue, &first), 0)
            var flags: acl_flagset_t?
            XCTAssertEqual(Darwin.acl_get_flagset_np(UnsafeMutableRawPointer(try XCTUnwrap(first)), &flags), 0)
            XCTAssertEqual(Darwin.acl_get_flag_np(try XCTUnwrap(flags), ACL_ENTRY_INHERITED), inherited ? 1 : 0)
        }
    }

    func testMountedSMBReservationProtectsReplacementAfterMarkerReaderCloses() async throws {
        for rollback in [false, true] {
            let folder = try makeLocalCase(.fileOntoFile, "smb-reservation-reader-close-\(rollback)")
            let target = folder.appendingPathComponent(rollback ? "dst.txt" : "new.srt")
            let moved = folder.appendingPathComponent("moved-reservation.srt")
            let targetCloses = OSAllocatedUnfairLock(initialState: 0)
            let system = LocalFileOperations.InteractiveRenameSystem(isSMB: { _ in true }, rename: { directory, from, to, flags in
                if flags != 0 { return ENOTSUP }
                if to == target.lastPathComponent {
                    if rollback && from == "src.txt" { return EACCES }
                    XCTFail("A replacement after the reader closed must prevent the native rename.")
                }
                return Self.simulatedSMBRename(directory, from, to, flags)
            }, closeReservationReader: { descriptor in
                let identity = StagedEntry.identity(of: descriptor)
                let readsTarget = identity != nil && identity == StagedEntry.identity(at: target)
                let result = Darwin.close(descriptor)
                if readsTarget {
                    let count = targetCloses.withLock { count in
                        count += 1
                        return count
                    }
                    // Publication closes twice, plus a cleanup read on failure. Close
                    // twice more to reach the final verification for the rollback rename.
                    if count == (rollback ? 5 : 2) { Self.swapSMBReservation(at: target, movingTo: moved) }
                }
                return result
            })
            let report = try await renameOnSimulatedSMB(folder, to: target.lastPathComponent, system: system, resolve: { _ in .replace })
            guard case .failed(let message)? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
            XCTAssertTrue(message.contains(target.path), message)
            let contents = try tree(folder)
            XCTAssertEqual(contents[target.lastPathComponent], "late occupant")
            XCTAssertEqual(contents["src.txt"], "source")
            XCTAssertTrue(try XCTUnwrap(contents[moved.lastPathComponent]).hasPrefix("WS Commander rename reservation "))
            if rollback {
                let backup = try XCTUnwrap(contents.first { $0.key.hasPrefix(InteractiveRenameSource.smbBackupNamePrefix) })
                XCTAssertEqual(backup.value, "target")
                XCTAssertTrue(message.contains(backup.key), message)
            } else {
                XCTAssertEqual(contents["dst.txt"], "target")
            }
        }
    }

    func testMountedSMBReservationProtectsReplacementDuringCleanupHandleRead() async throws {
        let folder = try makeLocalCase(.fileOntoFile, "smb-reservation-cleanup-path")
        let target = folder.appendingPathComponent("new.srt")
        let moved = folder.appendingPathComponent("moved-reservation.srt")
        let replacing = OSAllocatedUnfairLock(initialState: false)
        let system = LocalFileOperations.InteractiveRenameSystem(isSMB: { _ in true }, rename: { _, _, _, flags in
            if flags != 0 { return ENOTSUP }
            replacing.withLock { $0 = true }
            return EACCES
        }, readReservation: { descriptor, info in
            let result = Darwin.fstat(descriptor, &info)
            if replacing.withLock({ $0 }) { Self.swapSMBReservation(at: target, movingTo: moved) }
            return result
        })
        let report = try await renameOnSimulatedSMB(folder, to: target.lastPathComponent, system: system)
        guard case .failed(let message)? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
        XCTAssertTrue(message.contains(target.path), message)
        var contents = try tree(folder)
        XCTAssertTrue(try XCTUnwrap(contents.removeValue(forKey: moved.lastPathComponent)).hasPrefix("WS Commander rename reservation "))
        XCTAssertEqual(contents, ["src.txt": "source", "dst.txt": "target", "new.srt": "late occupant"])
    }

    private static func swapSMBReservation(at target: URL, movingTo moved: URL) {
        do {
            try FileManager.default.moveItem(at: target, to: moved)
            try Data("late occupant".utf8).write(to: target, options: .withoutOverwriting)
        } catch { XCTFail("Could not swap fixture reservation: \(error)") }
    }

    func testMountedSMBInteractiveRenameRequiresOverwriteAndRechecksChangedOccupant() async throws {
        let folder = try makeLocalCase(.fileOntoFile, "smb-overwrite")
        let source = folder.appendingPathComponent("src.txt")
        let target = folder.appendingPathComponent("dst.txt")
        let before = try XCTUnwrap(StagedEntry.identity(at: source))
        let skipped = ConflictLog()
        let skip = try await renameOnSimulatedSMB(folder, to: "dst.txt", resolve: resolver(skipped, .skip))
        XCTAssertEqual(skip.items.first?.outcome, .skipped)
        XCTAssertEqual(skipped.conflicts.count, 1)
        XCTAssertEqual(skipped.conflicts.first?.canOverwrite, true)
        XCTAssertEqual(try tree(folder), ["src.txt": "source", "dst.txt": "target"])

        let repeated = ConflictLog()
        let changed = try await renameOnSimulatedSMB(folder, to: "dst.txt", resolve: { conflict in
            repeated.add(conflict)
            if repeated.conflicts.count > 1 { return .skip }
            do { try Data("changed target".utf8).write(to: target, options: .atomic) }
            catch { XCTFail("Could not change fixture target: \(error)"); return .cancelRemaining }
            return .replace
        })
        XCTAssertEqual(changed.items.first?.outcome, .skipped)
        XCTAssertEqual(repeated.conflicts.map(\.isAskedAgain), [false, true])
        XCTAssertEqual(try tree(folder), ["src.txt": "source", "dst.txt": "changed target"])

        let approved = ConflictLog()
        let report = try await renameOnSimulatedSMB(folder, to: "dst.txt", resolve: resolver(approved, .replace))
        XCTAssertTrue(report.succeeded, "\(report.items)")
        XCTAssertEqual(approved.conflicts.count, 1)
        XCTAssertEqual(StagedEntry.identity(at: target), before)
        XCTAssertEqual(try tree(folder), ["dst.txt": "source"])
    }

    func testMountedSMBInteractiveRenameRejectsNameTakenBeforeReservation() async throws {
        let folder = try makeLocalCase(.fileOntoFile, "smb-new-occupant")
        let target = folder.appendingPathComponent("new.srt")
        let questions = ConflictLog()
        let report = try await renameOnSimulatedSMB(folder, to: "new.srt", system: smbSystem { directory, from, to, flags in
            if flags == UInt32(RENAME_EXCL) {
                do { try Data("late arrival".utf8).write(to: target, options: .withoutOverwriting) }
                catch { XCTFail("Could not occupy fixture name: \(error)") }
                return EOPNOTSUPP
            }
            XCTFail("A taken name must prevent the native rename.")
            return EIO
        }, resolve: resolver(questions, .cancelRemaining))
        guard case .failed? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
        XCTAssertTrue(questions.conflicts.isEmpty)
        XCTAssertEqual(try tree(folder), ["src.txt": "source", "dst.txt": "target", "new.srt": "late arrival"])
    }

    func testMountedSMBInteractiveRenameFailureKeepsSourceAndRollsBackApprovedTarget() async throws {
        for (name, removesReservation) in [("dst.txt", true), ("new.srt", true), ("new.srt", false)] {
            let folder = try makeLocalCase(.fileOntoFile, "smb-failed-\(name)-\(removesReservation)")
            let before = try tree(folder)
            let target = folder.appendingPathComponent("dst.txt")
            let original = try XCTUnwrap(StagedEntry.identity(at: target))
            let report = try await renameOnSimulatedSMB(folder, to: name, system: smbSystem { directory, from, to, flags in
                if flags == 0 && from == "src.txt" && to == name {
                    if removesReservation { XCTAssertEqual(Darwin.unlinkat(directory, to, 0), 0) }
                    return EACCES
                }
                return Self.simulatedSMBRename(directory, from, to, flags)
            }, resolve: { _ in .replace })
            guard case .failed? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
            XCTAssertEqual(try tree(folder), before)
            XCTAssertEqual(StagedEntry.identity(at: target), original)
        }
    }

    func testMountedSMBInteractiveRenameKeepsBackupWhenRollbackNameWasTaken() async throws {
        let folder = try makeLocalCase(.fileOntoFile, "smb-failed-rollback")
        let target = folder.appendingPathComponent("dst.txt")
        let original = try XCTUnwrap(StagedEntry.identity(at: target))
        let report = try await renameOnSimulatedSMB(folder, to: "dst.txt", system: smbSystem { directory, from, to, flags in
            if flags == 0 && from == "src.txt" && to == "dst.txt" {
                XCTAssertEqual(Darwin.unlinkat(directory, to, 0), 0)
                do { try Data("late arrival".utf8).write(to: target, options: .withoutOverwriting) }
                catch { XCTFail("Could not occupy fixture name: \(error)") }
                return EEXIST
            }
            return Self.simulatedSMBRename(directory, from, to, flags)
        }, resolve: { _ in .replace })
        guard case .failed(let message)? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
        let contents = try tree(folder)
        let backup = try XCTUnwrap(contents.keys.first { $0.hasPrefix("wscommander-rename-backup-") })
        XCTAssertTrue(message.contains(backup), message)
        XCTAssertEqual(StagedEntry.identity(at: folder.appendingPathComponent(backup)), original)
        XCTAssertEqual(contents, ["src.txt": "source", "dst.txt": "late arrival", backup: "target"])
    }

    func testMountedSMBInteractiveRenameReservesBackupOfReconfirmedDestination() async throws {
        let folder = try makeLocalCase(.fileOntoFile, "smb-backup-admission")
        let target = folder.appendingPathComponent("dst.txt")
        let admission = OperationAdmissionOrder()
        let questions = ConflictLog()
        let report = try await renameOnSimulatedSMB(folder, to: "dst.txt", system: smbSystem { directory, from, to, flags in
            if flags == 0 && from == "src.txt" && to == "dst.txt" {
                let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
                guard let backup = names?.first(where: { $0.hasPrefix(InteractiveRenameSource.smbBackupNamePrefix) }) else {
                    XCTFail("Expected the in-flight SMB backup.")
                    return EIO
                }
                let deletion = PaneOperation.delete([.local(folder.appendingPathComponent(backup))])
                XCTAssertTrue(admission.register(deletion.id))
                XCTAssertFalse(admission.start(deletion.id, operation: .pane(deletion)))
                admission.release(deletion.id)
                return EACCES
            }
            return Self.simulatedSMBRename(directory, from, to, flags)
        }, admission: admission, resolve: { conflict in
            questions.add(conflict)
            if !conflict.isAskedAgain {
                do { try Data("reconfirmed target".utf8).write(to: target, options: .atomic) }
                catch { XCTFail("Could not change fixture target: \(error)"); return .cancelRemaining }
            }
            return .replace
        })
        guard case .failed? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
        XCTAssertEqual(questions.conflicts.map(\.isAskedAgain), [false, true])
        XCTAssertEqual(try tree(folder), ["src.txt": "source", "dst.txt": "reconfirmed target"])
    }

    func testMountedSMBInteractiveRenameRechecksSourceAfterUnsupportedExclusiveRename() async throws {
        let folder = try makeLocalCase(.fileOntoFile, "smb-source-swapped")
        let source = folder.appendingPathComponent("src.txt")
        let report = try await renameOnSimulatedSMB(folder, to: "new.srt", system: smbSystem { _, _, _, flags in
            if flags == UInt32(RENAME_EXCL) {
                do { try Data("different source".utf8).write(to: source, options: .atomic) }
                catch { XCTFail("Could not change fixture source: \(error)") }
                return ENOTSUP
            }
            XCTFail("A changed source must prevent the native rename.")
            return EIO
        })
        guard case .failed(let message)? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
        XCTAssertEqual(message, InteractiveRenameError.sourceChanged.localizedDescription)
        XCTAssertEqual(try tree(folder), ["src.txt": "different source", "dst.txt": "target"])
    }

    func testMountedSMBInteractiveCaseOnlyRenameUsesNativeRename() async throws {
        let folder = try makeLocalCase(.fileOntoFile, "smb-case-only")
        let source = folder.appendingPathComponent("src.txt")
        let uppercase = folder.appendingPathComponent("SRC.TXT")
        guard StagedEntry.identity(at: source) == StagedEntry.identity(at: uppercase) else {
            throw XCTSkip("Case-only alias fixture needs a case-insensitive scratch volume.")
        }
        let report = try await renameOnSimulatedSMB(folder, to: "SRC.TXT")
        XCTAssertTrue(report.succeeded, "\(report.items)")
        XCTAssertEqual(try tree(folder), ["SRC.TXT": "source", "dst.txt": "target"])
    }

    func testMountedSMBInteractiveFolderRenameDoesNotUseFileReservation() async throws {
        let folder = try makeLocalCase(.folderOntoFile, "smb-folder")
        let before = try tree(folder)
        let report = try await renameOnSimulatedSMB(folder, sourceName: "src", to: "renamed")
        guard case .failed? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
        XCTAssertEqual(try tree(folder), before)
    }

    func testMountedSMBInteractiveCaseOnlyFallbackRequiresARegularFile() async throws {
        let folder = try makeLocalCase(.folderOntoFile, "smb-case-non-regular")
        let files = FileManager.default
        try files.createSymbolicLink(atPath: folder.appendingPathComponent("link").path,
                                     withDestinationPath: "dst.txt")
        let entries = try files.contentsOfDirectory(atPath: folder.path).sorted()
        for name in ["src", "link"] {
            let upper = name.uppercased()
            guard StagedEntry.identity(at: folder.appendingPathComponent(name)) ==
                  StagedEntry.identity(at: folder.appendingPathComponent(upper)) else {
                throw XCTSkip("Case-only alias fixture needs a case-insensitive scratch volume.")
            }
            let report = try await renameOnSimulatedSMB(folder, sourceName: name, to: upper)
            guard case .failed? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
            XCTAssertEqual(try files.contentsOfDirectory(atPath: folder.path).sorted(), entries)
        }
    }

    func testUnsupportedExclusiveRenameOnOtherFilesystemDoesNotUseSMBFallback() async throws {
        let folder = try makeLocalCase(.fileOntoFile, "non-smb")
        let before = try tree(folder)
        let system = LocalFileOperations.InteractiveRenameSystem(isSMB: { _ in false }, rename: Self.simulatedSMBRename)
        let report = try await renameOnSimulatedSMB(folder, to: "new.srt", system: system)
        guard case .failed? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
        XCTAssertEqual(try tree(folder), before)
    }

    func testMountedSMBFallbackIsUnavailableToAutomationAuthority() async throws {
        let folder = try makeLocalCase(.fileOntoFile, "smb-automation")
        let before = try tree(folder)
        let report = try await OperationAuthority.$current.withValue(OperationAuthority(holds: { true })) {
            try await renameOnSimulatedSMB(folder, to: "dst.txt", resolve: { _ in .replace })
        }
        guard case .failed? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
        XCTAssertEqual(try tree(folder), before)
    }

    private func smbSystem(rename: @escaping @Sendable (Int32, String, String, UInt32) -> Int32 = RenameRulesTests.simulatedSMBRename)
        -> LocalFileOperations.InteractiveRenameSystem {
        .init(isSMB: { _ in true }, rename: rename)
    }

    private func renameOnSimulatedSMB(
        _ folder: URL, sourceName: String = "src.txt", to name: String,
        system: LocalFileOperations.InteractiveRenameSystem? = nil,
        admission: OperationAdmissionOrder = OperationAdmissionOrder(),
        resolve: @escaping PaneFileOperations.ConflictResolver = { _ in XCTFail("Unexpected conflict"); return .cancelRemaining }
    ) async throws -> PaneOperationReport {
        let listing = try await LocalPaneLocationProvider().list(.local(folder))
        let source = try await InteractiveRenameSource(capturing: XCTUnwrap(listing.entries.first { $0.name == sourceName }))
        return await LocalFileOperations.$interactiveRenameSystem.withValue(system ?? smbSystem()) {
            await localOperations.renameInteractively(source, to: name, settings: .init(), admission: admission,
                                                      resolveConflict: resolve, confirmUnconfirmedName: { _ in false })
        }
    }

    /// Model smbfs: flag-based rename is unavailable. An ordinary rename removes a distinct
    /// target first, then sends a server rename that refuses a taken name.
    private static let simulatedSMBRename: @Sendable (Int32, String, String, UInt32) -> Int32 = { directory, source, target, flags in
        guard flags == 0 else { return ENOTSUP }
        let native = LocalFileOperations.InteractiveRenameSystem.darwin
        var destination = stat()
        if Darwin.fstatat(directory, target, &destination, AT_SYMLINK_NOFOLLOW) == 0 {
            if StagedEntry.identity(named: source, in: directory) == StagedEntry.Identity(destination) {
                return native.rename(directory, source, target, 0)
            }
            let flags = destination.st_mode & S_IFMT == S_IFDIR ? AT_REMOVEDIR : 0
            guard Darwin.unlinkat(directory, target, flags) == 0 else { return errno }
        }
        return native.rename(directory, source, target, UInt32(RENAME_EXCL))
    }

    func testInteractiveRenameRejectsRetargetedParentWithSameHardLink() async throws {
        let files = FileManager.default
        for duringConflict in [false, true] {
            let first = try makeLocalCase(.fileOntoFile, "rename-parent-\(duringConflict)")
            let second = try makeLocalCase(.fileOntoFile, "rename-other-parent-\(duringConflict)")
            let alias = fixture.left.appendingPathComponent("rename-alias-\(duringConflict)")
            let original = first.appendingPathComponent("src.txt")
            let other = second.appendingPathComponent("src.txt")
            try files.removeItem(at: other)
            try files.linkItem(at: original, to: other)
            try files.createSymbolicLink(at: alias, withDestinationURL: first)
            let listing = try await LocalPaneLocationProvider().list(.local(alias))
            let entry = try XCTUnwrap(listing.entries.first { $0.name == "src.txt" })
            let selection = try await InteractiveRenameSource(capturing: entry)
            let retarget: @Sendable () throws -> Void = {
                try FileManager.default.removeItem(at: alias)
                try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: second)
            }
            if !duringConflict { try retarget() }
            let newName = duringConflict ? "dst.txt" : "renamed.txt"
            let report = await localOperations.renameInteractively(
                selection, to: newName, settings: .init(), admission: OperationAdmissionOrder(),
                resolveConflict: { _ in
                    do { try retarget(); return .replace }
                    catch { XCTFail("Could not retarget fixture alias: \(error)"); return .cancelRemaining }
                }, confirmUnconfirmedName: { _ in false }
            )
            guard case .failed(let reason)? = report.items.first?.outcome else {
                XCTFail("Expected a changed source, received \(report.items).")
                continue
            }
            XCTAssertTrue(reason.contains(InteractiveRenameError.sourceChanged.localizedDescription), reason)
            XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "source")
            XCTAssertEqual(try String(contentsOf: other, encoding: .utf8), "source")
            if duringConflict {
                XCTAssertEqual(try String(contentsOf: second.appendingPathComponent(newName), encoding: .utf8), "target")
            } else {
                XCTAssertFalse(files.fileExists(atPath: second.appendingPathComponent(newName).path))
            }
        }
    }

    /// A fresh folder under the scratch root holding the source and the occupant of the new name.
    private func makeLocalCase(_ shape: Shape, _ label: String) throws -> URL {
        let folder = fixture.left.appendingPathComponent("\(shape.rawValue)-\(label)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for (name, isFolder, text) in [(shape.sourceName, shape.sourceIsFolder, "source"), (shape.targetName, shape.targetIsFolder, "target")] {
            let url = folder.appendingPathComponent(name)
            if isFolder {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                try Data(text.utf8).write(to: url.appendingPathComponent("\(text)-child.txt"))
            } else {
                try Data(text.utf8).write(to: url)
            }
        }
        return folder
    }

    /// Relative path → contents of every file below `folder`, with `<dir>` for folders.
    private func tree(_ folder: URL) throws -> [String: String] {
        var result: [String: String] = [:]
        let base = folder.resolvingSymlinksInPath().path
        for case let url as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)! {
            let relative = String(url.resolvingSymlinksInPath().path.dropFirst(base.count + 1))
            var isDirectory = ObjCBool(false)
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            result[relative] = isDirectory.boolValue ? "<dir>" : try String(contentsOf: url, encoding: .utf8)
        }
        return result
    }

    func testLocalRenameOntoATakenNameAlwaysAsksAndNeverMerges() async throws {
        for shape in Shape.allCases {
            // Skip and Cancel: one question each, nothing changes.
            for (label, answer) in [("skip", ConflictResolution.skip), ("cancel", .cancelRemaining)] {
                let folder = try makeLocalCase(shape, label)
                let before = try tree(folder)
                let asked = ConflictLog()
                let report = await localOperations.perform(
                    .rename(.local(folder.appendingPathComponent(shape.sourceName)), to: shape.targetName),
                    resolveConflict: resolver(asked, answer)
                )
                XCTAssertEqual(asked.conflicts.count, 1, "\(shape) \(label): the resolver is always asked")
                XCTAssertEqual(asked.conflicts.first?.canOverwrite, shape == .fileOntoFile, "\(shape)")
                XCTAssertEqual(asked.conflicts.first?.allowsKeepBoth, true, "\(shape)")
                XCTAssertEqual(asked.conflicts.first?.isTypeMismatch, shape.sourceIsFolder != shape.targetIsFolder, "\(shape)")
                if answer == .skip {
                    XCTAssertEqual(report.items.map(\.outcome), [.skipped], "\(shape)")
                } else {
                    XCTAssertTrue(report.wasCancelled, "\(shape)")
                }
                XCTAssertEqual(try tree(folder), before, "\(shape) \(label)")
            }

            // Overwrite: obeyed only for a file onto a file, also as a preset policy.
            for (label, policy) in [("replace", PaneConflictPolicy.ask), ("policy", .overwrite)] {
                let folder = try makeLocalCase(shape, label)
                let before = try tree(folder)
                let asked = ConflictLog()
                let rename = PaneOperation.rename(.local(folder.appendingPathComponent(shape.sourceName)), to: shape.targetName)
                let report = await localOperations.perform(rename.withConflictPolicy(policy), resolveConflict: resolver(asked, .replace))
                if shape == .fileOntoFile {
                    XCTAssertEqual(report.items.map(\.outcome), [.completed], label)
                    XCTAssertEqual(asked.conflicts.count, policy == .ask ? 1 : 0, label)
                    XCTAssertEqual(try tree(folder), ["dst.txt": "source"], label)
                } else {
                    XCTAssertEqual(asked.conflicts.count, 1, "\(shape) \(label): a preset Overwrite does not apply, so the user is asked")
                    guard case .failed? = report.items.first?.outcome else {
                        XCTFail("\(shape) \(label): \(report.items)")
                        continue
                    }
                    XCTAssertEqual(try tree(folder), before, "\(shape) \(label): nothing was replaced, merged, or removed")
                }
            }

            // Keep Both: a free name, and the occupant is untouched.
            let folder = try makeLocalCase(shape, "keep")
            var expected = try tree(folder)
            let report = await localOperations.perform(
                PaneOperation.rename(.local(folder.appendingPathComponent(shape.sourceName)), to: shape.targetName).withConflictPolicy(.keepBoth)
            )
            guard case .local(let renamed)? = report.items.first?.destination else {
                XCTFail("\(shape): \(report.items)")
                continue
            }
            XCTAssertEqual(renamed.lastPathComponent, shape.keptBothName, "\(shape)")
            for (path, contents) in expected where path == shape.sourceName || path.hasPrefix(shape.sourceName + "/") {
                expected[path] = nil
                expected[shape.keptBothName + path.dropFirst(shape.sourceName.count)] = contents
            }
            XCTAssertEqual(try tree(folder), expected, "\(shape)")
        }
    }

    /// The reviewed case: a folder renamed onto an existing folder was merged with zero resolver calls.
    func testLocalFolderRenamedOntoAFolderIsNotMergedBehindACancellingResolver() async throws {
        let folder = try makeLocalCase(.folderOntoFolder, "review")
        let before = try tree(folder)
        let asked = ConflictLog()
        let report = await localOperations.perform(.rename(.local(folder.appendingPathComponent("src")), to: "dst"),
                                                   resolveConflict: resolver(asked, .cancelRemaining))
        XCTAssertEqual(asked.conflicts.count, 1)
        XCTAssertTrue(report.wasCancelled)
        XCTAssertEqual(try tree(folder), before)
        XCTAssertEqual(before["src/source-child.txt"], "source")
    }

    /// The reviewed case: the file being renamed was replaced by a populated folder while the
    /// conflict sheet was open, and Overwrite then put that folder in place of the destination file.
    func testLocalRenameRefusesASourceThatChangedWhileTheConflictWasOpen() async throws {
        for (label, answer, replacementIsFolder) in [("folder-overwrite", ConflictResolution.replace, true),
                                                     ("file-overwrite", .replace, false),
                                                     ("folder-keep-both", .keepBoth, true)] {
            let folder = try makeLocalCase(.fileOntoFile, label)
            let source = folder.appendingPathComponent("src.txt")
            let asked = ConflictLog()
            let report = await localOperations.perform(.rename(.local(source), to: "dst.txt"), resolveConflict: { conflict in
                asked.add(conflict)
                try? FileManager.default.moveItem(at: source, to: folder.appendingPathComponent("old-source"))
                if replacementIsFolder {
                    try? FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
                    try? Data("child".utf8).write(to: source.appendingPathComponent("child.txt"))
                } else {
                    try? Data("another file".utf8).write(to: source)
                }
                return answer
            })
            XCTAssertEqual(asked.conflicts.map(\.canOverwrite), [true], "\(label): the sheet was about a file onto a file")
            guard case .failed? = report.items.first?.outcome else {
                XCTFail("\(label): the changed source was renamed: \(report.items)")
                continue
            }
            var expected = ["dst.txt": "target", "old-source": "source"]
            if replacementIsFolder {
                expected["src.txt"] = "<dir>"
                expected["src.txt/child.txt"] = "child"
            } else {
                expected["src.txt"] = "another file"
            }
            XCTAssertEqual(try tree(folder), expected, label)
        }
    }

    // MARK: New folder

    /// The reviewed case: New Folder over an existing archive folder, answered with Overwrite,
    /// removed that folder's entries. An existing name means "already exists": nothing is asked.
    func testNewFolderOverAnExistingNameNeverAsksAndNeverReplaces() async throws {
        let archive = try makeArchive("mkdir")
        let original = try entries(archive)
        XCTAssertEqual(original["dir-b/b.txt"], 5)
        for name in ["dir-b", "y.txt"] {
            for policy in [PaneConflictPolicy.ask, .overwrite] {
                let asked = ConflictLog()
                let report = await localOperations.perform(
                    PaneOperation.createDirectory(named: name, in: .archive(archiveURL: archive, innerPath: "")).withConflictPolicy(policy),
                    resolveConflict: resolver(asked, .replace)
                )
                XCTAssertEqual(asked.conflicts.count, 0, "\(name) \(policy): a new folder never offers a replacement")
                guard case .failed(let reason)? = report.items.first?.outcome else {
                    XCTFail("\(name) \(policy): \(report.items)")
                    continue
                }
                XCTAssertTrue(reason.contains(name), reason)
                XCTAssertEqual(try entries(archive), original, "\(name) \(policy)")
            }
        }
        // A free name is still created, also inside an existing folder.
        let created = await localOperations.perform(.createDirectory(named: "new", in: .archive(archiveURL: archive, innerPath: "dir-b")))
        XCTAssertEqual(created.items.map(\.outcome), [.completed])
        var expected = original
        expected["dir-b/new"] = -1
        XCTAssertEqual(try entries(archive), expected)

        // Local folders: the pane operation and the engine's own operation.
        let folder = try makeLocalCase(.fileOntoFolder, "mkdir")
        let before = try tree(folder)
        for name in ["dst", "src.txt"] {
            let asked = ConflictLog()
            let report = await localOperations.perform(
                PaneOperation.createDirectory(named: name, in: .local(folder)).withConflictPolicy(.overwrite),
                resolveConflict: resolver(asked, .replace)
            )
            XCTAssertEqual(asked.conflicts.count, 0, name)
            guard case .failed? = report.items.first?.outcome else {
                XCTFail("\(name): \(report.items)")
                continue
            }
            let engineAsked = ConflictLog()
            let engine = await LocalFileOperations().perform(.createDirectory(at: folder.appendingPathComponent(name)), resolveConflict: { conflict in
                engineAsked.add(PaneFileConflict(conflict))
                return .replace
            }, progress: { _ in })
            XCTAssertEqual(engineAsked.conflicts.count, 0, "\(name): the engine offers no replacement for a new folder")
            guard case .failed? = engine.items.first?.outcome else {
                XCTFail("\(name): \(engine.items)")
                continue
            }
        }
        XCTAssertEqual(try tree(folder), before)
    }

    // MARK: SFTP (stub)

    func testInteractiveRemoteRenameStaysWithListingSession() async throws {
        let original = RenameRulesRemote(files: ["source.txt"], folders: [], atomicReplace: false)
        let replacement = RenameRulesRemote(files: ["source.txt"], folders: [], atomicReplace: false)
        let sessions = RemotePaneSessionRegistry()
        let firstProfile = RemoteConnectionProfile(id: "srv", host: "first.invalid", username: "u", protocolKind: .sftp)
        let secondProfile = RemoteConnectionProfile(id: "srv", host: "second.invalid", username: "u", protocolKind: .sftp)
        let first = RemotePaneLocationProvider(profiles: [firstProfile], sessions: sessions, factory: { _ in original })
        let second = RemotePaneLocationProvider(profiles: [secondProfile], sessions: sessions, factory: { _ in replacement })
        let root = PaneLocation.remote(profileID: firstProfile.id, path: "/")
        let listing = try await first.list(root)
        let selected = try await InteractiveRenameSource(capturing: XCTUnwrap(listing.entries.first))
        await first.disconnect(profileID: firstProfile.id)
        try await second.connect(profileID: secondProfile.id)
        let operations = PaneFileOperations(remote: second)
        func rename(_ source: InteractiveRenameSource) async -> PaneOperationReport {
            await operations.renameInteractively(source, to: "renamed.txt", settings: .init(), admission: .init(),
                                                 resolveConflict: { _ in .cancelRemaining }, confirmUnconfirmedName: { _ in false })
        }
        let report = await rename(selected)
        XCTAssertEqual(report.items.first?.outcome, .failed(InteractiveRenameError.sourceChanged.localizedDescription))
        let writes = await replacement.log
        XCTAssertEqual(writes, [])

        let current = try await second.list(root)
        let refreshed = try await InteractiveRenameSource(capturing: XCTUnwrap(current.entries.first))
        let success = await rename(refreshed)
        XCTAssertEqual(success.items.map(\.outcome), [.completed])
        let successfulWrites = await replacement.log
        XCTAssertEqual(successfulWrites, ["rename /source.txt /renamed.txt"])
    }

    private func remoteOperations(_ stub: RenameRulesRemote) -> PaneFileOperations {
        let profile = RemoteConnectionProfile(id: "srv", host: "example.invalid", username: "u", protocolKind: .sftp)
        return PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in stub }))
    }

    private func remoteStub(_ shape: Shape, atomicReplace: Bool) -> RenameRulesRemote {
        RenameRulesRemote(files: Set([shape.sourceIsFolder ? nil : shape.sourceName, shape.targetIsFolder ? nil : shape.targetName].compactMap { $0 }),
                          folders: Set([shape.sourceIsFolder ? shape.sourceName : nil, shape.targetIsFolder ? shape.targetName : nil].compactMap { $0 }),
                          atomicReplace: atomicReplace)
    }

    func testRemoteRenameOverwritesOnlyAFileOntoAFileWithAnAtomicReplace() async throws {
        for shape in Shape.allCases {
            for atomicReplace in [true, false] {
                let label = "\(shape) atomic=\(atomicReplace)"
                let source = PaneEntryReference.remote(profileID: "srv", path: "/" + shape.sourceName)
                let mayOverwrite = shape == .fileOntoFile && atomicReplace

                var stub = remoteStub(shape, atomicReplace: atomicReplace)
                var asked = ConflictLog()
                let skipped = await remoteOperations(stub).perform(.rename(source, to: shape.targetName), resolveConflict: resolver(asked, .skip))
                XCTAssertEqual(skipped.items.map(\.outcome), [.skipped], label)
                XCTAssertEqual(asked.conflicts.map(\.canOverwrite), [mayOverwrite], label)
                XCTAssertEqual(asked.conflicts.map(\.allowsKeepBoth), [true], label)
                XCTAssertEqual(asked.conflicts.first?.sourceInfo?.isDirectory, shape.sourceIsFolder, label)
                XCTAssertEqual(asked.conflicts.first?.destinationInfo?.isDirectory, shape.targetIsFolder, label)
                var log = await stub.log
                XCTAssertEqual(log, [], label)

                stub = remoteStub(shape, atomicReplace: atomicReplace)
                asked = ConflictLog()
                let replaced = await remoteOperations(stub).perform(
                    PaneOperation.rename(source, to: shape.targetName).withConflictPolicy(.overwrite), resolveConflict: resolver(asked, .replace)
                )
                log = await stub.log
                if mayOverwrite {
                    XCTAssertEqual(replaced.items.map(\.outcome), [.completed], label)
                    XCTAssertEqual(log, ["replace /src.txt /dst.txt"], "one atomic step, and nothing is deleted first")
                } else {
                    XCTAssertEqual(asked.conflicts.count, 1, "\(label): a preset Overwrite does not apply, so the user is asked")
                    guard case .failed? = replaced.items.first?.outcome else {
                        XCTFail("\(label): \(replaced.items)")
                        continue
                    }
                    XCTAssertEqual(log, [], "\(label): nothing was deleted or renamed")
                }

                stub = remoteStub(shape, atomicReplace: atomicReplace)
                let kept = await remoteOperations(stub).perform(PaneOperation.rename(source, to: shape.targetName).withConflictPolicy(.keepBoth))
                XCTAssertEqual(kept.items.map(\.destination), [.remote(profileID: "srv", path: "/" + shape.keptBothName)], label)
                log = await stub.log
                XCTAssertEqual(log, ["rename /\(shape.sourceName) /\(shape.keptBothName)"], label)
            }
        }
    }

    /// A real `sftp-server`: the extension replaces a file, and folders are refused on both sides.
    func testSFTPReplacesAFileOnlyThroughThePosixRenameExtension() async throws {
        let executable = URL(fileURLWithPath: "/usr/libexec/sftp-server")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw XCTSkip("/usr/libexec/sftp-server is unavailable") }
        let root = fixture.right
        for (name, text) in [("a.txt", "a"), ("b.txt", "b")] { try Data(text.utf8).write(to: root.appendingPathComponent(name)) }
        for name in ["dir-a", "dir-b"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: false)
            try Data(name.utf8).write(to: root.appendingPathComponent(name).appendingPathComponent("inner.txt"))
        }
        let profile = RemoteConnectionProfile(id: "sftp", host: "127.0.0.1", port: 22, username: "test-user",
                                              protocolKind: .sftp, initialPath: root.path)
        let client = SFTPClient(profile: profile, transport: SFTPProcessTransport(executableURL: executable, arguments: ["-d", root.path]))
        defer { Task { await client.disconnect() } }
        let supported = await client.canRenameReplacingFile()
        XCTAssertTrue(supported, "OpenSSH's sftp-server announces posix-rename@openssh.com")

        for (source, target) in [("a.txt", "dir-b"), ("dir-a", "b.txt"), ("dir-a", "dir-b")] {
            do {
                try await client.renameReplacingFile(from: source, to: target)
                XCTFail("\(source) → \(target) must be refused")
            } catch RemoteFileSystemError.conflict {
                // Refused before any request that changes the server.
            }
        }
        XCTAssertEqual(try tree(root), ["a.txt": "a", "b.txt": "b", "dir-a": "<dir>", "dir-a/inner.txt": "dir-a",
                                        "dir-b": "<dir>", "dir-b/inner.txt": "dir-b"])

        // Through the pane operation: the sheet may offer Overwrite, and Overwrite replaces in one step.
        let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: [profile], factory: { _ in client }))
        let asked = ConflictLog()
        let report = await operations.perform(.rename(.remote(profileID: "sftp", path: root.appendingPathComponent("a.txt").path), to: "b.txt"),
                                              resolveConflict: resolver(asked, .replace))
        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(asked.conflicts.map(\.canOverwrite), [true])
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("b.txt"), encoding: .utf8), "a")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("a.txt").path))
    }

    // MARK: Archive

    /// `pair.zip` with x.txt, y.txt, dir-a/a.txt and dir-b/b.txt.
    private func makeArchive(_ label: String) throws -> URL {
        let staging = fixture.right.appendingPathComponent("stage-\(label)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        try Data("x-contents".utf8).write(to: staging.appendingPathComponent("x.txt"))
        try Data("y".utf8).write(to: staging.appendingPathComponent("y.txt"))
        for (folder, child) in [("dir-a", "a.txt"), ("dir-b", "b.txt")] {
            try FileManager.default.createDirectory(at: staging.appendingPathComponent(folder), withIntermediateDirectories: false)
            try Data(child.utf8).write(to: staging.appendingPathComponent(folder).appendingPathComponent(child))
        }
        let archive = fixture.right.appendingPathComponent("pair-\(label).zip")
        _ = try ZipArchiveWriter.create(from: ["x.txt", "y.txt", "dir-a", "dir-b"].map(staging.appendingPathComponent), at: archive)
        return archive
    }

    /// Entry path → uncompressed size for files, -1 for folders.
    private func entries(_ archive: URL) throws -> [String: Int] {
        var result: [String: Int] = [:]
        for entry in try ZipArchive(url: archive).entries {
            result[entry.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))] = entry.path.hasSuffix("/") ? -1 : Int(entry.uncompressedSize)
        }
        return result
    }

    private let archiveNames: [Shape: (source: String, target: String, keptBoth: String)] = [
        .fileOntoFile: ("x.txt", "y.txt", "y (2).txt"), .fileOntoFolder: ("x.txt", "dir-b", "dir-b (2)"),
        .folderOntoFile: ("dir-a", "y.txt", "y.txt (2)"), .folderOntoFolder: ("dir-a", "dir-b", "dir-b (2)")
    ]

    func testArchiveRenameTellsBothTypesAndNeverReplacesOrMergesAFolder() async throws {
        let original = ["x.txt": 10, "y.txt": 1, "dir-a": -1, "dir-a/a.txt": 5, "dir-b": -1, "dir-b/b.txt": 5]
        for shape in Shape.allCases {
            let names = try unwrapped(archiveNames[shape])

            var archive = try makeArchive("\(shape.rawValue)-skip")
            XCTAssertEqual(try entries(archive), original)
            var asked = ConflictLog()
            let skipped = await localOperations.perform(.rename(.archive(archiveURL: archive, path: names.source), to: names.target),
                                                        resolveConflict: resolver(asked, .skip))
            XCTAssertEqual(skipped.items.map(\.outcome), [.skipped], "\(shape)")
            XCTAssertEqual(asked.conflicts.first?.sourceInfo?.isDirectory, shape.sourceIsFolder, "\(shape)")
            XCTAssertEqual(asked.conflicts.first?.destinationInfo?.isDirectory, shape.targetIsFolder, "\(shape)")
            XCTAssertEqual(asked.conflicts.map(\.canOverwrite), [shape == .fileOntoFile], "\(shape)")
            XCTAssertEqual(asked.conflicts.map(\.allowsKeepBoth), [true], "\(shape)")
            XCTAssertEqual(try entries(archive), original, "\(shape)")

            archive = try makeArchive("\(shape.rawValue)-replace")
            asked = ConflictLog()
            let replaced = await localOperations.perform(
                PaneOperation.rename(.archive(archiveURL: archive, path: names.source), to: names.target).withConflictPolicy(.overwrite),
                resolveConflict: resolver(asked, .replace)
            )
            if shape == .fileOntoFile {
                XCTAssertEqual(replaced.items.map(\.outcome), [.completed])
                XCTAssertEqual(try entries(archive), ["y.txt": 10, "dir-a": -1, "dir-a/a.txt": 5, "dir-b": -1, "dir-b/b.txt": 5])
            } else {
                XCTAssertEqual(asked.conflicts.count, 1, "\(shape): a preset Overwrite does not apply, so the user is asked")
                guard case .failed? = replaced.items.first?.outcome else {
                    XCTFail("\(shape): \(replaced.items)")
                    continue
                }
                XCTAssertEqual(try entries(archive), original, "\(shape): no entry was removed")
            }

            archive = try makeArchive("\(shape.rawValue)-keep")
            let kept = await localOperations.perform(
                PaneOperation.rename(.archive(archiveURL: archive, path: names.source), to: names.target).withConflictPolicy(.keepBoth)
            )
            XCTAssertEqual(kept.items.map(\.destination), [.archive(archiveURL: archive, path: names.keptBoth)], "\(shape)")
            var expected: [String: Int] = [:]
            for (path, size) in original {
                if path == names.source || path.hasPrefix(names.source + "/") {
                    expected[names.keptBoth + path.dropFirst(names.source.count)] = size
                } else {
                    expected[path] = size
                }
            }
            XCTAssertEqual(try entries(archive), expected, "\(shape)")
        }
    }

    /// The reviewed case: while the sheet about a file onto a file was open, the archive was
    /// replaced by one in which the new name is a populated folder, and Overwrite removed it.
    func testArchiveRenameRefusesAnArchiveThatChangedWhileTheConflictWasOpen() async throws {
        for (label, answer) in [("overwrite", ConflictResolution.replace), ("keep-both", .keepBoth)] {
            let archive = try makeArchive("swap-\(label)")
            // An archive in which the new name, y.txt, is a folder with a child.
            let staging = fixture.right.appendingPathComponent("stage-swapped-\(label)", isDirectory: true)
            try FileManager.default.createDirectory(at: staging.appendingPathComponent("y.txt"), withIntermediateDirectories: true)
            try Data("x-contents".utf8).write(to: staging.appendingPathComponent("x.txt"))
            try Data("irreplaceable".utf8).write(to: staging.appendingPathComponent("y.txt/child.txt"))
            let replacement = fixture.right.appendingPathComponent("swapped-\(label).zip")
            _ = try ZipArchiveWriter.create(from: ["x.txt", "y.txt"].map(staging.appendingPathComponent), at: replacement)
            let swapped = try entries(replacement)
            XCTAssertEqual(swapped, ["x.txt": 10, "y.txt": -1, "y.txt/child.txt": 13])

            let asked = ConflictLog()
            let report = await localOperations.perform(.rename(.archive(archiveURL: archive, path: "x.txt"), to: "y.txt"),
                                                       resolveConflict: { conflict in
                asked.add(conflict)
                // Another process puts a different archive in place while the sheet is open.
                XCTAssertEqual(Darwin.rename(replacement.path, archive.path), 0)
                return answer
            })
            XCTAssertEqual(asked.conflicts.map(\.canOverwrite), [true], "\(label): the sheet was about a file onto a file")
            guard case .failed(let reason)? = report.items.first?.outcome else {
                XCTFail("\(label): the changed archive was rewritten: \(report.items)")
                continue
            }
            XCTAssertTrue(reason.contains(archive.lastPathComponent), reason)
            XCTAssertEqual(try entries(archive), swapped, "\(label): the folder and its child are still there")
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.right.path).filter { $0.hasPrefix(".wscommander-") }, [],
                           "\(label): no staged copy is left behind")
        }

        // An archive that only changed in place (same file, new modification time) is refused too.
        let archive = try makeArchive("touched")
        let original = try entries(archive)
        let report = await localOperations.perform(.rename(.archive(archiveURL: archive, path: "x.txt"), to: "y.txt"),
                                                   resolveConflict: { _ in
            try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000_000)], ofItemAtPath: archive.path)
            return .replace
        })
        guard case .failed? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
        XCTAssertEqual(try entries(archive), original)
    }

    /// The reviewed case: a file renamed onto a populated archive folder removed the folder's child.
    func testArchiveFileRenamedOntoAPopulatedFolderKeepsTheFoldersChild() async throws {
        let archive = try makeArchive("review")
        let asked = ConflictLog()
        let report = await localOperations.perform(.rename(.archive(archiveURL: archive, path: "x.txt"), to: "dir-b"),
                                                   resolveConflict: resolver(asked, .replace))
        XCTAssertEqual(asked.conflicts.map(\.isTypeMismatch), [true], "the conflict tells that a file meets a folder")
        guard case .failed? = report.items.first?.outcome else { return XCTFail("\(report.items)") }
        let after = try entries(archive)
        XCTAssertEqual(after["dir-b/b.txt"], 5)
        XCTAssertEqual(after["x.txt"], 10)
    }
}

/// A remote folder `/` whose plain rename refuses a taken name, as SFTP's does, and whose atomic
/// replacement exists only when `atomicReplace` is set (SFTP with `posix-rename@openssh.com`).
private actor RenameRulesRemote: RemoteFileSystem {
    private var files: Set<String>
    private var folders: Set<String>
    private let atomicReplace: Bool
    private(set) var log: [String] = []

    init(files: Set<String>, folders: Set<String>, atomicReplace: Bool) {
        self.files = files
        self.folders = folders
        self.atomicReplace = atomicReplace
    }

    private func name(_ path: String) -> String { (path as NSString).lastPathComponent }

    func list(path: String) async throws -> [RemoteEntry] {
        (files.map { ($0, false) } + folders.map { ($0, true) }).map {
            RemoteEntry(name: $0.0, isDirectory: $0.1, isSymlink: false, size: $0.1 ? nil : 3, modified: nil, permissions: nil)
        }
    }
    func download(from remotePath: String, to localURL: URL, conflict: RemoteConflictPolicy,
                  progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome { .completed }
    func upload(from localURL: URL, to remotePath: String, conflict: RemoteConflictPolicy,
                progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome { .completed }
    func makeDirectory(path: String) async throws {}
    func delete(path: String, isDirectory: Bool) async throws {
        log.append("delete \(path)")
        files.remove(name(path))
        folders.remove(name(path))
    }
    func rename(from sourcePath: String, to destinationPath: String) async throws {
        guard !files.contains(name(destinationPath)), !folders.contains(name(destinationPath)) else {
            throw RemoteFileSystemError.conflict(destinationPath)
        }
        log.append("rename \(sourcePath) \(destinationPath)")
        if files.remove(name(sourcePath)) != nil { files.insert(name(destinationPath)) }
        if folders.remove(name(sourcePath)) != nil { folders.insert(name(destinationPath)) }
    }
    func canRenameReplacingFile() async -> Bool { atomicReplace }
    func renameReplacingFile(from sourcePath: String, to destinationPath: String) async throws {
        guard atomicReplace, files.contains(name(sourcePath)), !folders.contains(name(destinationPath)) else {
            throw RemoteFileSystemError.conflict(destinationPath)
        }
        log.append("replace \(sourcePath) \(destinationPath)")
        files.remove(name(sourcePath))
        files.insert(name(destinationPath))
    }
    func disconnect() async {}
}
