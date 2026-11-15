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

    func testMoveWithinTheSameFolderIsARename() throws {
        let operation = TransferDestinationResolver.operation(.move, sources: [file], destination: try resolve("renamed.txt"))
        XCTAssertEqual(operation.kind, .rename)
        XCTAssertEqual(operation.sources, [.local(file)])
        XCTAssertEqual(operation.name, "renamed.txt")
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

    func testOperationSettingsDecodeMissingTransferConfirmationAsEnabled() throws {
        let legacy = Data(#"{"verifyCopiesWithChecksum":false,"cloneEnabled":true,"deleteBehavior":"trash","confirmPermanentDelete":true}"#.utf8)
        XCTAssertTrue(try JSONDecoder().decode(OperationSettings.self, from: legacy).confirmTransferDestination)
        let disabled = OperationSettings(confirmTransferDestination: false)
        let roundTrip = try JSONDecoder().decode(OperationSettings.self, from: JSONEncoder().encode(disabled))
        XCTAssertFalse(roundTrip.confirmTransferDestination)
    }
}
