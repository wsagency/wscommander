import Foundation
import XCTest
@testable import WscommanderCore

final class ListingExportTests: XCTestCase {
    func testFormatsNamesFullPathsAndTabSeparatedDetails() {
        let first = FileEntry(
            url: URL(fileURLWithPath: "/tmp/one.txt"),
            name: "one.txt",
            isDirectory: false,
            size: 42,
            modifiedAt: Date(timeIntervalSince1970: 1_700_000_000),
            attributes: "-rw-r--r--"
        )
        let second = FileEntry(
            url: URL(fileURLWithPath: "/tmp/two dir", isDirectory: true),
            name: "two dir",
            isDirectory: true,
            size: 0,
            modifiedAt: nil,
            attributes: "drwxr-xr-x"
        )
        let entries = [first, second]

        XCTAssertEqual(ListingExport.format(entries, style: .namesOnly), "one.txt\ntwo dir")
        XCTAssertEqual(ListingExport.format(entries, style: .fullPaths), "/tmp/one.txt\n/tmp/two dir")
        let details = ListingExport.format(entries, style: .detailed).components(separatedBy: "\n")
        XCTAssertEqual(details[0].components(separatedBy: "\t").count, 4)
        XCTAssertTrue(details[0].contains("2023-11-14T22:13:20"))
        XCTAssertEqual(details[1], "two dir\t0\t\tdrwxr-xr-x")
    }

    func testSelectionSaveLoadAndExactNameRestoreReportsMissingNames() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let entries = [
            FileEntry(url: URL(fileURLWithPath: "/tmp/a"), name: "a", isDirectory: false, size: 1, modifiedAt: nil),
            FileEntry(url: URL(fileURLWithPath: "/tmp/with space"), name: "with space", isDirectory: false, size: 2, modifiedAt: nil)
        ]
        let file = directory.appendingPathComponent("selection.txt")
        try ListingExport.saveSelection(entries, to: file)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "a\nwith space\n")

        let available = [entries[1], entries[0]]
        let result = try ListingExport.restoreSelection(from: file, availableEntries: available)
        XCTAssertEqual(result.selectedEntries, available)
        let clipboard = ListingExport.restoreSelection(fromText: "a\nmissing\na\n", availableEntries: available)
        XCTAssertEqual(clipboard.selectedEntries, [entries[0]])
        XCTAssertEqual(clipboard.missingNames, ["missing"])
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
