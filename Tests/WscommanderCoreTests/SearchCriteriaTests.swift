import Darwin
import Foundation
import XCTest
@testable import WscommanderCore

final class SearchCriteriaTests: XCTestCase {
    func testWalkerStopsAfterMaximumMatches() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0..<40 {
            try Data("match".utf8).write(to: root.appendingPathComponent(String(format: "%02d.txt", index)))
        }

        let report = try SearchCriteria.walk(roots: [root], criteria: SearchCriteria(namePatterns: "*.txt"), maximumMatches: 3)

        XCTAssertEqual(report.matches.count, 3)
        XCTAssertEqual(report.visitedCount, 4)
    }

    func testNamePatternsExcludeRegexAndMetadataFilters() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let report = root.appendingPathComponent("report.txt")
        let backup = root.appendingPathComponent("report.bak")
        let hidden = root.appendingPathComponent(".hidden.txt")
        let small = root.appendingPathComponent("small.txt")
        try Data(repeating: 0x41, count: 2_048).write(to: report)
        try Data(repeating: 0x41, count: 2_048).write(to: backup)
        try Data(repeating: 0x41, count: 2_048).write(to: hidden)
        try Data("tiny".utf8).write(to: small)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: report.path)
        let modified = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: report.path)

        let criteria = SearchCriteria(
            namePatterns: "*.txt | *.bak",
            nameRegularExpression: "^report\\.txt$",
            minimumSize: SearchSizeLimit(value: 1, unit: .kibibytes),
            maximumSize: SearchSizeLimit(value: 3, unit: .kibibytes),
            modifiedAfter: modified.addingTimeInterval(-1),
            modifiedBefore: modified.addingTimeInterval(1),
            notOlderThan: SearchAgeLimit(value: 1, unit: .years),
            attributes: SearchAttributeFilter(hidden: false, executable: true, kind: .filesOnly)
        )
        let result = try SearchCriteria.walk(roots: [root], criteria: criteria, now: modified.addingTimeInterval(100))

        XCTAssertEqual(result.matches.map(\.url), [report])
        XCTAssertTrue(result.inaccessibleDirectories.isEmpty)
    }

    func testNamePatternWithoutWildcardsMatchesAsSubstring() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let match = root.appendingPathComponent("meeting-report-notes.txt")
        let unrelated = root.appendingPathComponent("meeting-notes.txt")
        try Data("match".utf8).write(to: match)
        try Data("other".utf8).write(to: unrelated)

        let report = try SearchCriteria.walk(roots: [root], criteria: SearchCriteria(namePatterns: "report"))

        XCTAssertEqual(report.matches.map(\.url), [match])
    }

    func testContentSearchFindsMatchesAcrossChunkBoundaryAndSupportsNegativeSearch() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let match = root.appendingPathComponent("match.txt")
        let noMatch = root.appendingPathComponent("other.txt")
        let prefix = String(repeating: "a", count: 64 * 1024 - 3)
        try (prefix + " Needle here").write(to: match, atomically: true, encoding: .utf8)
        try "nothing to see".write(to: noMatch, atomically: true, encoding: .utf8)

        let textCriteria = SearchCriteria(content: SearchContentCriteria(text: "needle", wholeWords: true))
        let textMatches = try SearchCriteria.walk(roots: [root], criteria: textCriteria)
        XCTAssertEqual(textMatches.matches.map(\.url), [match])

        let regexCriteria = SearchCriteria(content: SearchContentCriteria(text: "need.e", isRegularExpression: true))
        XCTAssertEqual(try SearchCriteria.walk(roots: [root], criteria: regexCriteria).matches.map(\.url), [match])

        let negativeCriteria = SearchCriteria(content: SearchContentCriteria(text: "needle", filesNotContaining: true))
        XCTAssertEqual(try SearchCriteria.walk(roots: [root], criteria: negativeCriteria).matches.map(\.url), [noMatch])
    }

    func testContentEncodingsCaseSensitivityAndWholeWords() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let latin = root.appendingPathComponent("latin.txt")
        let little = root.appendingPathComponent("little.txt")
        let big = root.appendingPathComponent("big.txt")
        let windows = root.appendingPathComponent("windows.txt")
        try Data([0xe9, 0x20, 0x6e, 0x6f, 0x20, 0x65, 0x6e, 0x64]).write(to: latin)
        try "Hello Needle".data(using: .utf16LittleEndian)!.write(to: little)
        try "Hello Needle".data(using: .utf16BigEndian)!.write(to: big)
        try "price –".data(using: .windowsCP1252)!.write(to: windows)

        let latinCriteria = SearchCriteria(content: SearchContentCriteria(text: "é", encoding: .isoLatin1))
        XCTAssertEqual(try SearchCriteria.walk(roots: [root], criteria: latinCriteria).matches.map(\.url), [latin])
        let utf16Criteria = SearchCriteria(content: SearchContentCriteria(text: "needle", encoding: .utf16LittleEndian))
        XCTAssertEqual(try SearchCriteria.walk(roots: [root], criteria: utf16Criteria).matches.map(\.url), [little])
        let bigEndianCriteria = SearchCriteria(content: SearchContentCriteria(text: "needle", encoding: .utf16BigEndian))
        XCTAssertEqual(try SearchCriteria.walk(roots: [root], criteria: bigEndianCriteria).matches.map(\.url), [big])
        let windowsCriteria = SearchCriteria(content: SearchContentCriteria(text: "–", encoding: .windows1252))
        XCTAssertEqual(try SearchCriteria.walk(roots: [root], criteria: windowsCriteria).matches.map(\.url), [windows])

        let sensitive = SearchCriteria(content: SearchContentCriteria(text: "needle", caseSensitive: true))
        XCTAssertTrue(try SearchCriteria.walk(roots: [root], criteria: sensitive).matches.isEmpty)
        let word = SearchCriteria(content: SearchContentCriteria(text: "end", wholeWords: true, encoding: .isoLatin1))
        XCTAssertEqual(try SearchCriteria.walk(roots: [root], criteria: word).matches.map(\.url), [latin])
    }

    func testWalkerDepthSymlinkBehaviorAndProgress() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let nested = root.appendingPathComponent("nested", isDirectory: true)
        let deep = nested.appendingPathComponent("deep", isDirectory: true)
        let directFile = root.appendingPathComponent("direct.txt")
        let nestedFile = nested.appendingPathComponent("nested.txt")
        let deepFile = deep.appendingPathComponent("deep.txt")
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        try Data("hit".utf8).write(to: directFile)
        try Data("hit".utf8).write(to: nestedFile)
        try Data("hit".utf8).write(to: deepFile)
        let outside = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: outside) }
        let outsideFile = outside.appendingPathComponent("outside.txt")
        try Data("hit".utf8).write(to: outsideFile)
        let alias = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: outside)
        let recorder = SearchProgressRecorder()

        let limited = try SearchCriteria.walk(
            roots: [root],
            criteria: SearchCriteria(namePatterns: "*.txt", maximumDepth: 1),
            progress: { recorder.append($0) }
        )
        XCTAssertEqual(Set(limited.matches.map(\.url)), Set([directFile, nestedFile]))
        XCTAssertFalse(limited.matches.contains { $0.url == outsideFile })
        XCTAssertGreaterThan(recorder.values.count, 0)
        XCTAssertEqual(recorder.values.compactMap(\.match).map(\.url), [directFile, nestedFile])

        let followed = try SearchCriteria.walk(
            roots: [root],
            criteria: SearchCriteria(namePatterns: "*.txt", followSymlinks: true)
        )
        XCTAssertTrue(followed.matches.contains { $0.url.path == alias.appendingPathComponent("outside.txt").path })
        let directories = try SearchCriteria.walk(
            roots: [root],
            criteria: SearchCriteria(attributes: SearchAttributeFilter(kind: .directoriesOnly), maximumDepth: 1)
        )
        XCTAssertTrue(directories.matches.contains { $0.url == nested })
        let symlinks = try SearchCriteria.walk(
            roots: [root],
            criteria: SearchCriteria(attributes: SearchAttributeFilter(symbolicLink: true))
        )
        XCTAssertEqual(symlinks.matches.map(\.url), [alias])
    }

    func testInaccessibleDirectoriesAreReportedAndInvalidCriteriaFail() throws {
        guard geteuid() != 0 else { throw XCTSkip("Root can traverse directories regardless of mode bits.") }
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let blocked = root.appendingPathComponent("blocked", isDirectory: true)
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: blocked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blocked.path) }

        let report = try SearchCriteria.walk(roots: [root], criteria: SearchCriteria())
        XCTAssertTrue(report.inaccessibleDirectories.contains(blocked))
        XCTAssertThrowsError(try SearchCriteria.walk(
            roots: [root],
            criteria: SearchCriteria(content: SearchContentCriteria(text: "[", isRegularExpression: true))
        ))
    }

    func testSearchTemplatesPersistNamedAndLastCriteriaAsVersionedJSON() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("search-templates.json")
        let store = SearchTemplateStore(fileURL: url)
        let criteria = SearchCriteria(
            namePatterns: "*.swift | *Tests.swift",
            minimumSize: SearchSizeLimit(value: 12, unit: .kibibytes),
            content: SearchContentCriteria(text: "needle", filesNotContaining: true),
            maximumDepth: 3,
            searchArchives: true
        )

        try store.save(criteria, named: "  Source files  ")
        try store.saveLast(criteria)

        XCTAssertEqual(try store.names(), ["Source files"])
        XCTAssertEqual(try store.load(named: "Source files"), criteria)
        XCTAssertEqual(try store.loadLast(), criteria)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual(json["version"] as? Int, SearchTemplateStore.currentVersion)
    }

    func testArchiveSearchMatchesMetadataAndContentAcrossReaders() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let needle = source.appendingPathComponent("needle.txt")
        let other = source.appendingPathComponent("other.txt")
        try Data("needle".utf8).write(to: needle)
        try Data("plain".utf8).write(to: other)
        let modified = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: needle.path)

        let zip = root.appendingPathComponent("fixture.zip")
        let tarGzip = root.appendingPathComponent("fixture.tar.gz")
        let sevenZip = root.appendingPathComponent("fixture.7z")
        _ = try ZipArchiveWriter.create(from: [source], at: zip)
        _ = try BsdtarArchiveWriter.create(from: [source], at: tarGzip, options: ArchivePackOptions(format: .tarGzip))
        guard BsdtarCapabilityProbe.writableFormats.contains(.sevenZip) else {
            throw XCTSkip("The host bsdtar does not support writing 7z fixtures.")
        }
        _ = try BsdtarArchiveWriter.create(from: [source], at: sevenZip, options: ArchivePackOptions(format: .sevenZip))

        let criteria = SearchCriteria(
            namePatterns: "needle.txt",
            minimumSize: SearchSizeLimit(value: 6, unit: .bytes),
            maximumSize: SearchSizeLimit(value: 6, unit: .bytes),
            modifiedAfter: modified.addingTimeInterval(-3),
            modifiedBefore: modified.addingTimeInterval(3),
            content: SearchContentCriteria(text: "needle"),
            searchArchives: true
        )
        for archive in [zip, tarGzip, sevenZip] {
            let report = try SearchCriteria.walk(roots: [root], criteria: criteria)
            XCTAssertTrue(
                report.matches.contains { $0.url.path == archive.path + "!/source/needle.txt" },
                "\(archive.lastPathComponent): results=\(report.matches.map(\.url.path)), issues=\(report.issues.map(\.message))"
            )
        }
        let containing = try SearchCriteria.walk(roots: [root], criteria: SearchCriteria(
            namePatterns: "*.txt",
            content: SearchContentCriteria(text: "needle"),
            searchArchives: true
        ))
        XCTAssertTrue(containing.matches.contains { $0.url.path == zip.path + "!/source/needle.txt" })
        XCTAssertFalse(containing.matches.contains { $0.url.path == zip.path + "!/source/other.txt" })

        let negative = try SearchCriteria.walk(roots: [root], criteria: SearchCriteria(
            namePatterns: "*.txt",
            content: SearchContentCriteria(text: "absent", filesNotContaining: true),
            searchArchives: true
        ))
        XCTAssertTrue(negative.matches.contains { $0.url.path == zip.path + "!/source/needle.txt" })
        XCTAssertTrue(negative.matches.contains { $0.url.path == zip.path + "!/source/other.txt" })
    }

    func testArchiveSearchReportsLargeEntriesAndNonfatalArchiveIssues() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 16 * 1024 * 1024 + 1).write(to: source.appendingPathComponent("large.txt"))
        let largeArchive = root.appendingPathComponent("large.zip")
        _ = try ZipArchiveWriter.create(from: [source], at: largeArchive)
        let unsupported = root.appendingPathComponent("broken.zip")
        try Data("not a valid archive".utf8).write(to: unsupported)

        let report = try SearchCriteria.walk(roots: [root], criteria: SearchCriteria(
            namePatterns: "large.txt",
            content: SearchContentCriteria(text: "needle"),
            searchArchives: true
        ))
        XCTAssertEqual(report.skippedLargeArchiveEntries, 1)
        XCTAssertTrue(report.issues.contains { $0.url == unsupported })
    }

    func testArchiveSearchSupportsOneNestedLevelAndCancellation() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("nested".utf8).write(to: source.appendingPathComponent("nested-hit.txt"))
        let inner = root.appendingPathComponent("inner.zip")
        _ = try ZipArchiveWriter.create(from: [source], at: inner)
        let outerSource = root.appendingPathComponent("outer-source", isDirectory: true)
        try FileManager.default.createDirectory(at: outerSource, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: inner, to: outerSource.appendingPathComponent("inner.zip"))
        let outer = root.appendingPathComponent("outer.zip")
        _ = try ZipArchiveWriter.create(from: [outerSource], at: outer)
        let nested = try SearchCriteria.walk(roots: [root], criteria: SearchCriteria(
            namePatterns: "nested-hit.txt", searchArchives: true
        ))
        XCTAssertTrue(nested.matches.contains {
            $0.url.path == outer.path + "!/outer-source/inner.zip!/source/nested-hit.txt"
        })

        let many = root.appendingPathComponent("many", isDirectory: true)
        try FileManager.default.createDirectory(at: many, withIntermediateDirectories: true)
        for index in 0..<500 { try Data("cancel".utf8).write(to: many.appendingPathComponent("entry-\(index).txt")) }
        let cancellableArchive = root.appendingPathComponent("many.zip")
        _ = try ZipArchiveWriter.create(from: [many], at: cancellableArchive)
        let started = expectation(description: "archive traversal began")
        let cancellationSignal = SearchArchiveCancellationSignal(expectation: started)
        let worker = Task.detached {
            try SearchCriteria.walk(roots: [root], criteria: SearchCriteria(searchArchives: true)) { progress in
                if progress.currentURL.path.hasSuffix("many.zip!/many/entry-0.txt") {
                    cancellationSignal.signal()
                }
            }
        }
        cancellationSignal.install(worker)
        await fulfillment(of: [started], timeout: 5)
        do {
            _ = try await worker.value
            XCTFail("Archive search ignored cancellation.")
        } catch is CancellationError {
        }
    }

    func testSearchArchivesOffPreservesRegularTreeResultsAndOldTemplatesDecode() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("ordinary".utf8).write(to: root.appendingPathComponent("ordinary.txt"))
        let archiveSource = root.appendingPathComponent("archive-source.txt")
        try Data("archive bytes".utf8).write(to: archiveSource)
        _ = try ZipArchiveWriter.create(from: [archiveSource], at: root.appendingPathComponent("fixture.zip"))
        let largePlain = root.appendingPathComponent("large-ordinary.txt")
        try Data(repeating: 0x41, count: 40_000).write(to: largePlain)
        let largeCriteria = SearchCriteria(namePatterns: "large-ordinary.txt")
        let largeWithoutArchiveSearch = try SearchCriteria.walk(roots: [root], criteria: largeCriteria)
        let largeWithArchiveSearch = try SearchCriteria.walk(
            roots: [root],
            criteria: SearchCriteria(namePatterns: "large-ordinary.txt", searchArchives: true)
        )
        XCTAssertEqual(largeWithoutArchiveSearch.matches.map(\.url), [largePlain])
        XCTAssertEqual(largeWithArchiveSearch.matches, largeWithoutArchiveSearch.matches)
        let disabled = try SearchCriteria.walk(roots: [root], criteria: SearchCriteria())
        let explicitDisabled = try SearchCriteria.walk(roots: [root], criteria: SearchCriteria(searchArchives: false))
        XCTAssertEqual(disabled.matches, explicitDisabled.matches)

        let oldJSON = Data(#"{"namePatterns":"*","nameRegexCaseSensitive":false,"attributes":{"kind":"any"},"followSymlinks":false}"#.utf8)
        XCTAssertFalse(try JSONDecoder().decode(SearchCriteria.self, from: oldJSON).searchArchives)
    }
    func testEncryptedArchiveEntryIsReportedWithoutFailingTheWalk() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("needle".utf8).write(to: source.appendingPathComponent("encrypted.txt"))
        let archive = root.appendingPathComponent("encrypted.zip")
        _ = try ZipArchiveWriter.create(from: [source], at: archive)
        let reader = try ZipArchive(url: archive)
        let entry = try XCTUnwrap(reader.entries.first { $0.path == "source/encrypted.txt" })
        var bytes = [UInt8](try Data(contentsOf: archive))
        let local = Int(entry.localOffset)
        bytes[local + 6] |= 1
        let signature: [UInt8] = [0x50, 0x4b, 0x01, 0x02]
        if let directoryOffset = bytes.indices.dropLast(46).first(where: { offset in
            offset + 46 + entry.path.utf8.count <= bytes.count
                && bytes[offset..<(offset + 4)].elementsEqual(signature)
                && Int(bytes[offset + 28]) + (Int(bytes[offset + 29]) << 8) == entry.path.utf8.count
                && String(bytes: bytes[(offset + 46)..<(offset + 46 + entry.path.utf8.count)], encoding: .utf8) == entry.path
        }) {
            bytes[directoryOffset + 8] |= 1
        } else {
            XCTFail("Could not find ZIP central-directory entry.")
            return
        }
        try Data(bytes).write(to: archive)
        let report = try SearchCriteria.walk(roots: [root], criteria: SearchCriteria(
            namePatterns: "encrypted.txt",
            content: SearchContentCriteria(text: "needle"),
            searchArchives: true
        ))
        XCTAssertTrue(report.issues.contains { $0.url.path == archive.path + "!/source/encrypted.txt" })
        XCTAssertFalse(report.matches.contains { $0.url.path == archive.path + "!/source/encrypted.txt" })
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}

private final class SearchProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [SearchWalkProgress] = []

    var values: [SearchWalkProgress] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func append(_ value: SearchWalkProgress) {
        lock.lock()
        defer { lock.unlock() }
        stored.append(value)
    }
}
private final class SearchArchiveCancellationSignal: @unchecked Sendable {
    private let lock = NSLock()
    private let expectation: XCTestExpectation
    private var task: Task<SearchWalkReport, Error>?
    private var didSignal = false

    init(expectation: XCTestExpectation) {
        self.expectation = expectation
    }

    func install(_ task: Task<SearchWalkReport, Error>) {
        lock.lock()
        self.task = task
        let shouldCancel = didSignal
        lock.unlock()
        if shouldCancel { task.cancel() }
    }

    func signal() {
        lock.lock()
        let shouldSignal = !didSignal
        didSignal = true
        let task = self.task
        lock.unlock()
        guard shouldSignal else { return }
        task?.cancel()
        expectation.fulfill()
    }
}
