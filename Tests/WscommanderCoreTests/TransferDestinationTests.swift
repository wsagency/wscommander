import Foundation
import XCTest
@testable import WscommanderCore

final class TransferDestinationTests: XCTestCase {
    private var root: URL!
    private var sourceFolder: URL!
    private var otherFolder: URL!
    private var file: URL!
    private var folder: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("transfer-destination-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        sourceFolder = root.appendingPathComponent("source", isDirectory: true)
        otherFolder = root.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: otherFolder, withIntermediateDirectories: true)
        file = sourceFolder.appendingPathComponent("notes.txt")
        try Data("notes".utf8).write(to: file)
        folder = sourceFolder.appendingPathComponent("Docs", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func resolve(_ text: String, _ sources: [URL]? = nil) throws -> TransferDestination {
        try TransferDestinationResolver.resolve(text, sources: sources ?? [file], relativeTo: sourceFolder,
                                                homeDirectory: root)
    }

    func testAbsoluteExistingDirectoryReceivesSources() throws {
        XCTAssertEqual(try resolve(otherFolder.path), .intoDirectory(otherFolder.standardizedFileURL))
        XCTAssertEqual(try resolve(otherFolder.path + "/", [file, folder]), .intoDirectory(otherFolder.standardizedFileURL))
    }

    func testRelativePathsResolveAgainstTheSourceFolder() throws {
        XCTAssertEqual(try resolve("../other"), .intoDirectory(otherFolder.standardizedFileURL))
        XCTAssertEqual(try resolve("copy.txt"), .item(sourceFolder.appendingPathComponent("copy.txt").standardizedFileURL))
        XCTAssertEqual(try resolve("  Docs  "), .intoDirectory(folder.standardizedFileURL))
    }

    func testTildeExpandsToTheHomeDirectory() throws {
        XCTAssertEqual(try resolve("~/other/"), .intoDirectory(otherFolder.standardizedFileURL))
        XCTAssertEqual(try resolve("~"), .intoDirectory(root.standardizedFileURL))
        XCTAssertEqual(try resolve("~/other/renamed.txt"),
                       .item(otherFolder.appendingPathComponent("renamed.txt").standardizedFileURL))
    }

    func testTrailingSlashRequiresAnExistingDirectory() {
        XCTAssertThrowsError(try resolve("missing/")) { error in
            XCTAssertEqual(error as? TransferDestinationError,
                           .missingDirectory(sourceFolder.appendingPathComponent("missing").standardizedFileURL.path))
        }
        XCTAssertThrowsError(try resolve("notes.txt/"))
    }

    func testSingleSourceToMissingNameTargetsThatName() throws {
        XCTAssertEqual(try resolve(otherFolder.appendingPathComponent("new.txt").path),
                       .item(otherFolder.appendingPathComponent("new.txt").standardizedFileURL))
        XCTAssertThrowsError(try resolve("missing/new.txt")) { error in
            XCTAssertEqual(error as? TransferDestinationError,
                           .missingDirectory(sourceFolder.appendingPathComponent("missing").standardizedFileURL.path))
        }
    }

    func testSingleSourceToExistingFileTargetsThatFile() throws {
        let existing = otherFolder.appendingPathComponent("existing.txt")
        try Data().write(to: existing)
        XCTAssertEqual(try resolve(existing.path), .item(existing.standardizedFileURL))
    }

    func testMultipleSourcesRequireAnExistingDirectory() throws {
        let missing = otherFolder.appendingPathComponent("new-folder")
        XCTAssertThrowsError(try resolve(missing.path, [file, folder])) { error in
            XCTAssertEqual(error as? TransferDestinationError, .multipleSourcesNeedDirectory(missing.path))
        }
        let existing = otherFolder.appendingPathComponent("existing.txt")
        try Data().write(to: existing)
        XCTAssertThrowsError(try resolve(existing.path, [file, folder]))
    }

    func testEmptyDestinationIsRejected() {
        XCTAssertThrowsError(try resolve("  \n")) { error in
            XCTAssertEqual(error as? TransferDestinationError, .empty)
        }
    }

    func testADirectorySourceNamingItselfTargetsTheItemInsteadOfEnteringIt() throws {
        XCTAssertEqual(try resolve("Docs", [folder]), .item(folder.standardizedFileURL))
        XCTAssertEqual(try resolve("Docs", [file]), .intoDirectory(folder.standardizedFileURL))
    }

    func testSameFolderCopyUnderNewNameIsANamedCopy() throws {
        let destination = try resolve("notes copy.txt")
        let operation = TransferDestinationResolver.operation(.copy, sources: [file], destination: destination)
        XCTAssertEqual(operation.kind, .copy)
        XCTAssertEqual(operation.destination, .local(sourceFolder.standardizedFileURL))
        XCTAssertEqual(operation.name, "notes copy.txt")
    }

    func testMoveWithinTheSameFolderIsANamedMoveThatTheEngineRenames() async throws {
        let operation = TransferDestinationResolver.operation(.move, sources: [file], destination: try resolve("renamed.txt"))
        XCTAssertEqual(operation.kind, .move)
        XCTAssertEqual(operation.sources, [.local(file)])
        XCTAssertEqual(operation.destination, .local(sourceFolder.standardizedFileURL))
        XCTAssertEqual(operation.name, "renamed.txt")
        let inode = try inodeNumber(file)
        let report = await paneOperations().perform(operation)
        let renamed = sourceFolder.appendingPathComponent("renamed.txt")
        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(report.items.first?.destination, .local(renamed))
        XCTAssertEqual(try inodeNumber(renamed), inode, "a same-volume named move must be a rename, not a copy")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testMoveOntoAnotherExistingFileInTheSameFolderKeepsConflictHandling() throws {
        let existing = sourceFolder.appendingPathComponent("existing.txt")
        try Data().write(to: existing)
        let operation = TransferDestinationResolver.operation(.move, sources: [file], destination: try resolve("existing.txt"))
        XCTAssertEqual(operation.kind, .move)
        XCTAssertEqual(operation.name, "existing.txt")
    }

    func testDirectoryDestinationsAndUnchangedNamesKeepPlainTransfers() throws {
        let into = TransferDestinationResolver.operation(.move, sources: [file, folder], destination: .intoDirectory(otherFolder))
        XCTAssertEqual(into.kind, .move)
        XCTAssertEqual(into.destination, .local(otherFolder))
        XCTAssertNil(into.name)
        let sameName = TransferDestinationResolver.operation(
            .copy, sources: [file], destination: .item(otherFolder.appendingPathComponent("notes.txt"))
        )
        XCTAssertNil(sameName.name)
    }

    func testEditableNameRangeSelectsTheBaseNameOfFiles() {
        XCTAssertEqual(TransferDestinationResolver.editableNameRange("report.final.pdf", isDirectory: false),
                       NSRange(location: 0, length: 12))
        XCTAssertEqual(TransferDestinationResolver.editableNameRange("Docs.app", isDirectory: true),
                       NSRange(location: 0, length: 8))
        XCTAssertEqual(TransferDestinationResolver.editableNameRange(".profile", isDirectory: false),
                       NSRange(location: 0, length: 8))
        XCTAssertEqual(TransferDestinationResolver.editableNameRange("Makefile", isDirectory: false),
                       NSRange(location: 0, length: 8))
    }

    func testNamedPaneCopyCreatesASecondItemInTheSameFolder() async throws {
        let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: []))
        let report = await operations.perform(.copy([.local(file)], to: .local(sourceFolder), named: "notes copy.txt"))
        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(try String(contentsOf: sourceFolder.appendingPathComponent("notes copy.txt"), encoding: .utf8), "notes")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testNamedPaneMoveRenamesIntoAnotherFolder() async throws {
        let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: []))
        let report = await operations.perform(.move([.local(folder)], to: .local(otherFolder), named: "Moved"))
        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertTrue(FileManager.default.fileExists(atPath: otherFolder.appendingPathComponent("Moved").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testNamedPaneCopyOntoAnExistingFileAsksForAConflictDecision() async throws {
        let existing = sourceFolder.appendingPathComponent("existing.txt")
        try Data("old".utf8).write(to: existing)
        let operations = PaneFileOperations(remote: RemotePaneLocationProvider(profiles: []))
        let report = await operations.perform(.copy([.local(file)], to: .local(sourceFolder), named: "existing.txt"),
                                              resolveConflict: { _ in .skip })
        XCTAssertEqual(report.items.map(\.outcome), [.skipped])
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "old")
    }

    // MARK: Name length

    func testOverlongNameIsRejectedBeforeTheSheetCloses() {
        let long = String(repeating: "x", count: 256)
        XCTAssertThrowsError(try resolve(long)) { error in
            XCTAssertEqual(error as? TransferDestinationError, .nameTooLong(long))
        }
        XCTAssertThrowsError(try resolve(long + "/inner.txt")) { error in
            XCTAssertEqual(error as? TransferDestinationError, .nameTooLong(long))
        }
        XCTAssertEqual(try resolve(String(repeating: "x", count: 255)),
                       .item(sourceFolder.appendingPathComponent(String(repeating: "x", count: 255)).standardizedFileURL))
    }

    func testNameLengthRuleMatchesTheFilesystem() throws {
        let names = [
            String(repeating: "x", count: 255), String(repeating: "x", count: 256),
            "e" + String(repeating: "\u{E9}", count: 127), String(repeating: "\u{E9}", count: 128),
            String(repeating: "\u{C5}", count: 255),
            String(repeating: "\u{4E2D}", count: 255), String(repeating: "\u{4E2D}", count: 256),
            String(repeating: "\u{1F600}", count: 127), String(repeating: "\u{1F600}", count: 128)
        ]
        for name in names {
            let url = otherFolder.appendingPathComponent(name)
            let descriptor = url.withUnsafeFileSystemRepresentation { open($0!, O_CREAT | O_WRONLY | O_EXCL, 0o644) }
            let error = errno
            if descriptor >= 0 { close(descriptor); unlink(url.path) }
            XCTAssertTrue(descriptor >= 0 || error == ENAMETOOLONG, "unexpected errno \(error)")
            // The sheet must never refuse a name the file system accepts; it refuses only names
            // that are too long everywhere, and the transfer reports any volume-specific refusal.
            if descriptor >= 0 {
                XCTAssertFalse(TransferDestinationResolver.isTooLongName(name),
                               "\(name.count) characters, \(name.utf8.count) UTF-8 bytes")
            }
            if name.precomposedStringWithCanonicalMapping.utf16.count > Int(NAME_MAX) {
                XCTAssertTrue(TransferDestinationResolver.isTooLongName(name))
            }
        }
    }

    // MARK: Case-only rename through a symlinked parent

    func testCaseOnlyRenameThroughASymlinkedParentIsARename() async throws {
        try XCTSkipIf(DarwinFileSystemCapabilities().isCaseSensitive(at: sourceFolder), "needs a case-insensitive volume")
        let alias = root.appendingPathComponent("parentAlias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: sourceFolder)
        let destination = try resolve(alias.appendingPathComponent("NOTES.txt").path)
        let operation = TransferDestinationResolver.operation(.move, sources: [file], destination: destination)
        let inode = try inodeNumber(file)
        let report = await paneOperations().perform(operation, resolveConflict: { _ in
            XCTFail("a case-only rename is not a conflict")
            return .cancelRemaining
        })
        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        let names = try FileManager.default.contentsOfDirectory(atPath: sourceFolder.path)
        XCTAssertTrue(names.contains("NOTES.txt"))
        XCTAssertFalse(names.contains("notes.txt"))
        XCTAssertEqual(try inodeNumber(sourceFolder.appendingPathComponent("NOTES.txt")), inode)
    }

    // MARK: Named transfers go through the engine

    func testNamedMoveOfAFolderWithAnUnreadableFileAcrossVolumesKeepsTheSource() async throws {
        try XCTSkipIf(geteuid() == 0, "root can read mode-000 files")
        let tree = try makeFolderWithUnreadableFile()
        defer { chmod(tree.locked.path, 0o600) }
        let operations = PaneFileOperations(local: LocalFileOperations(capabilities: TwoVolumes(sourcePrefix: sourceFolder.path + "/")),
                                            remote: RemotePaneLocationProvider(profiles: []))
        let report = await operations.perform(
            PaneOperation.move([.local(tree.folder)], to: .local(otherFolder), named: "Renamed")
                .withSettings(OperationSettings(cloneEnabled: false))
        )
        XCTAssertFalse(report.succeeded)
        guard case .failed = report.items.first?.outcome else { return XCTFail("expected a failure, got \(report.items)") }
        XCTAssertEqual(try String(contentsOf: tree.readable, encoding: .utf8), "readable")
        XCTAssertTrue(FileManager.default.fileExists(atPath: tree.locked.path))
        chmod(tree.locked.path, 0o600)
        XCTAssertEqual(try String(contentsOf: tree.locked, encoding: .utf8), "locked")
    }

    func testNamedMoveOfAFolderWithAnUnreadableFileOnOneVolumeRenamesItWhole() async throws {
        let tree = try makeFolderWithUnreadableFile()
        let report = await paneOperations().perform(
            PaneOperation.move([.local(tree.folder)], to: .local(otherFolder), named: "Renamed")
                .withSettings(OperationSettings(cloneEnabled: false))
        )
        let renamed = otherFolder.appendingPathComponent("Renamed")
        defer { chmod(renamed.appendingPathComponent("locked.txt").path, 0o600) }
        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: renamed.path)), ["readable.txt", "locked.txt"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: tree.folder.path))
    }

    func testNamedCopyOntoAnExistingFolderMergesWithRememberedDecisions() async throws {
        try Data("new a".utf8).write(to: folder.appendingPathComponent("a.txt"))
        try Data("new b".utf8).write(to: folder.appendingPathComponent("b.txt"))
        try Data("new c".utf8).write(to: folder.appendingPathComponent("c.txt"))
        let target = otherFolder.appendingPathComponent("Target", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        try Data("old a".utf8).write(to: target.appendingPathComponent("a.txt"))
        try Data("old b".utf8).write(to: target.appendingPathComponent("b.txt"))
        try Data("keep".utf8).write(to: target.appendingPathComponent("keep.txt"))
        let prompts = Counter()
        let report = await paneOperations().perform(.copy([.local(folder)], to: .local(otherFolder), named: "Target"),
                                                    resolveConflict: { _ in prompts.increment(); return .skipAll })
        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(prompts.value, 1, "Skip All must answer the second conflict")
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("a.txt"), encoding: .utf8), "old a")
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("b.txt"), encoding: .utf8), "old b")
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("c.txt"), encoding: .utf8), "new c")
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("keep.txt"), encoding: .utf8), "keep")
    }

    func testNamedMoveMergeKeepsSkippedEntriesInTheSource() async throws {
        try Data("new a".utf8).write(to: folder.appendingPathComponent("a.txt"))
        try Data("new c".utf8).write(to: folder.appendingPathComponent("c.txt"))
        let target = otherFolder.appendingPathComponent("Target", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        try Data("old a".utf8).write(to: target.appendingPathComponent("a.txt"))
        let report = await paneOperations().perform(.move([.local(folder)], to: .local(otherFolder), named: "Target"),
                                                    resolveConflict: { _ in .skip })
        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("a.txt"), encoding: .utf8), "new a")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("c.txt").path))
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("a.txt"), encoding: .utf8), "old a")
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("c.txt"), encoding: .utf8), "new c")
    }

    func testNamedCopyKeepBothReportsTheActualDestinationAndAvoidsTakenNames() async throws {
        try Data("old".utf8).write(to: otherFolder.appendingPathComponent("existing.txt"))
        try Data("older".utf8).write(to: otherFolder.appendingPathComponent("existing (2).txt"))
        let report = await paneOperations().perform(.copy([.local(file)], to: .local(otherFolder), named: "existing.txt"),
                                                    resolveConflict: { _ in .keepBoth })
        let kept = otherFolder.appendingPathComponent("existing (3).txt")
        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(report.items.first?.destination, .local(kept))
        XCTAssertEqual(try String(contentsOf: kept, encoding: .utf8), "notes")
        XCTAssertEqual(try String(contentsOf: otherFolder.appendingPathComponent("existing.txt"), encoding: .utf8), "old")
    }

    func testNamedTransferConflictCarriesBothSidesMetadata() async throws {
        try Data("much older contents".utf8).write(to: otherFolder.appendingPathComponent("existing.txt"))
        let seen = ConflictBox()
        _ = await paneOperations().perform(.move([.local(file)], to: .local(otherFolder), named: "existing.txt"),
                                           resolveConflict: { seen.store($0); return .skip })
        let conflict = try XCTUnwrap(seen.value)
        XCTAssertEqual(conflict.source, .local(file))
        XCTAssertEqual(conflict.destination, .local(otherFolder.appendingPathComponent("existing.txt")))
        XCTAssertEqual(conflict.sourceInfo?.size, 5)
        XCTAssertEqual(conflict.destinationInfo?.size, 19)
        XCTAssertTrue(conflict.allowsKeepBoth)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "a skipped move keeps its source")
    }

    func testNamedOverwriteRefusesADestinationReplacedWhileTheDecisionWasPending() async throws {
        for kind in [PaneOperationKind.copy, .move] {
            let existing = otherFolder.appendingPathComponent("existing.txt")
            try Data("approved".utf8).write(to: existing)
            let operation: PaneOperation = kind == .copy
                ? .copy([.local(file)], to: .local(otherFolder), named: "existing.txt")
                : .move([.local(file)], to: .local(otherFolder), named: "existing.txt")
            let report = await paneOperations().perform(operation, resolveConflict: { _ in
                try? FileManager.default.removeItem(at: existing)
                try? Data("replaced meanwhile".utf8).write(to: existing)
                return .replace
            })
            guard case .failed = report.items.first?.outcome else { return XCTFail("\(kind): expected a failure, got \(report.items)") }
            XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "replaced meanwhile", "\(kind)")
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "notes", "\(kind)")
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: otherFolder.path).filter { $0.hasPrefix(".wscommander-") }, [])
        }
    }

    func testNamedOverwriteReplacesTheApprovedDestination() async throws {
        let existing = sourceFolder.appendingPathComponent("existing.txt")
        try Data("old".utf8).write(to: existing)
        let report = await paneOperations().perform(.move([.local(file)], to: .local(sourceFolder), named: "existing.txt"),
                                                    resolveConflict: { _ in .replace })
        XCTAssertEqual(report.items.map(\.outcome), [.completed])
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "notes")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testNamedOverwriteNeverReplacesAFolderWithAFile() async throws {
        let target = otherFolder.appendingPathComponent("Folder", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        try Data("inside".utf8).write(to: target.appendingPathComponent("inside.txt"))
        let report = await paneOperations().perform(.move([.local(file)], to: .local(otherFolder), named: "Folder"),
                                                    resolveConflict: { _ in .replace })
        guard case .failed = report.items.first?.outcome else { return XCTFail("expected a failure, got \(report.items)") }
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("inside.txt"), encoding: .utf8), "inside")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testNamedTransfersOutsideLocalFoldersAreUnsupported() async throws {
        let archive = root.appendingPathComponent("a.zip")
        let report = await paneOperations().perform(.copy([.local(file)], to: .archive(archiveURL: archive, innerPath: ""), named: "x.txt"))
        guard case .unsupported(let message) = report.items.first?.outcome else { return XCTFail("\(report.items)") }
        XCTAssertEqual(message, "Copying or moving under a new name is supported only between local folders.")
    }

    func testOperationSettingsDecodeMissingTransferConfirmationAsEnabled() throws {
        let legacy = Data(#"{"verifyCopiesWithChecksum":false,"cloneEnabled":true,"deleteBehavior":"trash","confirmPermanentDelete":true}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(OperationSettings.self, from: legacy)
        XCTAssertTrue(decodedLegacy.confirmTransferDestination)
        XCTAssertEqual(decodedLegacy.deleteConfirmationDefault, .delete)
        let disabled = OperationSettings(confirmTransferDestination: false, deleteConfirmationDefault: .cancel)
        let roundTrip = try JSONDecoder().decode(OperationSettings.self, from: JSONEncoder().encode(disabled))
        XCTAssertFalse(roundTrip.confirmTransferDestination)
        XCTAssertEqual(roundTrip.deleteConfirmationDefault, .cancel)
    }

    private func paneOperations() -> PaneFileOperations {
        PaneFileOperations(remote: RemotePaneLocationProvider(profiles: []))
    }

    private func inodeNumber(_ url: URL) throws -> UInt64 {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return UInt64(info.st_ino)
    }

    /// A source folder holding a readable file and a mode-000 file.
    private func makeFolderWithUnreadableFile() throws -> (folder: URL, readable: URL, locked: URL) {
        let tree = sourceFolder.appendingPathComponent("Tree", isDirectory: true)
        try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: false)
        let readable = tree.appendingPathComponent("readable.txt")
        let locked = tree.appendingPathComponent("locked.txt")
        try Data("readable".utf8).write(to: readable)
        try Data("locked".utf8).write(to: locked)
        XCTAssertEqual(chmod(locked.path, 0), 0)
        return (tree, readable, locked)
    }
}

private struct TwoVolumes: FileSystemCapabilities {
    let sourcePrefix: String
    func volumeIdentifier(for url: URL) throws -> UInt64 { url.path.hasPrefix(sourcePrefix) ? 1 : 2 }
    func cloneFile(from source: URL, to destination: URL) throws -> Bool { false }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    func increment() { lock.lock(); count += 1; lock.unlock() }
}

private final class ConflictBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: PaneFileConflict?
    var value: PaneFileConflict? { lock.lock(); defer { lock.unlock() }; return stored }
    func store(_ conflict: PaneFileConflict) { lock.lock(); stored = conflict; lock.unlock() }
}
