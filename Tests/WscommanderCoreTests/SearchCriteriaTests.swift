import Darwin
import Foundation
import XCTest
@testable import WscommanderCore

final class SearchCriteriaTests: XCTestCase {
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
            maximumDepth: 3
        )

        try store.save(criteria, named: "  Source files  ")
        try store.saveLast(criteria)

        XCTAssertEqual(try store.names(), ["Source files"])
        XCTAssertEqual(try store.load(named: "Source files"), criteria)
        XCTAssertEqual(try store.loadLast(), criteria)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual(json["version"] as? Int, SearchTemplateStore.currentVersion)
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
