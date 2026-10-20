import Darwin
import Foundation

/// Size units used by search minimum and maximum filters.
public enum SearchSizeUnit: String, Codable, Sendable {
    case bytes, kibibytes, mebibytes, gibibytes

    fileprivate var multiplier: UInt64 {
        switch self {
        case .bytes: 1
        case .kibibytes: 1_024
        case .mebibytes: 1_048_576
        case .gibibytes: 1_073_741_824
        }
    }
}

/// A size threshold expressed in a user-selected unit.
public struct SearchSizeLimit: Codable, Equatable, Sendable {
    public let value: UInt64
    public let unit: SearchSizeUnit

    public init(value: UInt64, unit: SearchSizeUnit = .bytes) {
        self.value = value
        self.unit = unit
    }

    fileprivate var bytes: UInt64 {
        let (product, overflow) = value.multipliedReportingOverflow(by: unit.multiplier)
        return overflow ? UInt64.max : product
    }
}

/// Units supported by the relative modified-date filter.
public enum SearchAgeUnit: String, Codable, Sendable {
    case minutes, hours, days, weeks, months, years
}

/// A relative age limit for the file's modification date.
public struct SearchAgeLimit: Codable, Equatable, Sendable {
    public let value: Int
    public let unit: SearchAgeUnit

    public init(value: Int, unit: SearchAgeUnit) {
        self.value = max(value, 0)
        self.unit = unit
    }

    fileprivate func threshold(relativeTo now: Date, calendar: Calendar) -> Date? {
        let component: Calendar.Component
        switch unit {
        case .minutes: component = .minute
        case .hours: component = .hour
        case .days: component = .day
        case .weeks: component = .weekOfYear
        case .months: component = .month
        case .years: component = .year
        }
        return calendar.date(byAdding: component, value: -value, to: now)
    }
}

/// File kind restrictions for a search.
public enum SearchItemKind: String, Codable, Sendable {
    case any
    case filesOnly
    case directoriesOnly
}

/// Text encodings supported by streaming content search.
public enum SearchTextEncoding: String, Codable, Sendable {
    case utf8
    case utf16LittleEndian
    case utf16BigEndian
    case isoLatin1
    case windows1252

    fileprivate var stringEncoding: String.Encoding {
        switch self {
        case .utf8: .utf8
        case .utf16LittleEndian: .utf16LittleEndian
        case .utf16BigEndian: .utf16BigEndian
        case .isoLatin1: .isoLatin1
        case .windows1252: .windowsCP1252
        }
    }
}

/// Content-search settings, including plain or regular-expression matching.
public struct SearchContentCriteria: Codable, Sendable, Equatable {
    public let text: String
    public let isRegularExpression: Bool
    public let caseSensitive: Bool
    public let wholeWords: Bool
    public let encoding: SearchTextEncoding
    public let filesNotContaining: Bool

    public init(
        text: String,
        isRegularExpression: Bool = false,
        caseSensitive: Bool = false,
        wholeWords: Bool = false,
        encoding: SearchTextEncoding = .utf8,
        filesNotContaining: Bool = false
    ) {
        self.text = text
        self.isRegularExpression = isRegularExpression
        self.caseSensitive = caseSensitive
        self.wholeWords = wholeWords
        self.encoding = encoding
        self.filesNotContaining = filesNotContaining
    }
}

/// Attributes that can be required or excluded by a search.
public struct SearchAttributeFilter: Codable, Sendable, Equatable {
    public var hidden: Bool?
    public var symbolicLink: Bool?
    public var executable: Bool?
    public var kind: SearchItemKind

    public init(
        hidden: Bool? = nil,
        symbolicLink: Bool? = nil,
        executable: Bool? = nil,
        kind: SearchItemKind = .any
    ) {
        self.hidden = hidden
        self.symbolicLink = symbolicLink
        self.executable = executable
        self.kind = kind
    }
}

/// A matching filesystem item returned by the recursive search walker.
public struct SearchMatch: Sendable, Equatable, Identifiable {
    public let url: URL
    public let name: String
    public let isDirectory: Bool
    public let isSymbolicLink: Bool
    public let size: UInt64
    public let modifiedAt: Date

    public var id: URL { url }

    public init(url: URL, name: String, isDirectory: Bool, isSymbolicLink: Bool, size: UInt64, modifiedAt: Date) {
        self.url = url
        self.name = name
        self.isDirectory = isDirectory
        self.isSymbolicLink = isSymbolicLink
        self.size = size
        self.modifiedAt = modifiedAt
    }
}

/// A nonfatal issue encountered while walking or evaluating a search item.
public struct SearchWalkIssue: Sendable, Equatable {
    public let url: URL
    public let message: String

    public init(url: URL, message: String) {
        self.url = url
        self.message = message
    }
}

/// Progress notification for a recursive search. `match` is non-nil when this visit matched.
public struct SearchWalkProgress: Sendable, Equatable {
    public let visitedCount: Int
    public let matchCount: Int
    public let currentURL: URL
    public let match: SearchMatch?

    public init(visitedCount: Int, matchCount: Int, currentURL: URL, match: SearchMatch? = nil) {
        self.visitedCount = visitedCount
        self.matchCount = matchCount
        self.currentURL = currentURL
        self.match = match
    }
}

/// Results and inaccessible-path diagnostics from a search walk.
public struct SearchWalkReport: Sendable, Equatable {
    public let matches: [SearchMatch]
    public let inaccessibleDirectories: [URL]
    public let issues: [SearchWalkIssue]
    public let visitedCount: Int

    public init(matches: [SearchMatch], inaccessibleDirectories: [URL], issues: [SearchWalkIssue], visitedCount: Int) {
        self.matches = matches
        self.inaccessibleDirectories = inaccessibleDirectories
        self.issues = issues
        self.visitedCount = visitedCount
    }
}

/// Errors found in search criteria before a walk begins.
public enum SearchCriteriaError: Error, LocalizedError, Sendable {
    case invalidNameRegex(String)
    case invalidContentRegex(String)
    case emptyContentQuery
    case invalidDateRange
    case invalidSizeRange
    case invalidDepth
    case invalidTextEncoding(URL)

    public var errorDescription: String? {
        switch self {
        case .invalidNameRegex(let message): return "The filename regular expression is invalid: \(message)"
        case .invalidContentRegex(let message): return "The content regular expression is invalid: \(message)"
        case .emptyContentQuery: return "The content search text cannot be empty."
        case .invalidDateRange: return "The modified-date range is invalid."
        case .invalidDepth: return "The maximum search depth cannot be negative."
        case .invalidSizeRange: return "The minimum search size exceeds the maximum."
        case .invalidTextEncoding(let url): return "Unable to decode text using the selected encoding: \(url.path)"
        }
    }
}

/// Total Commander-style advanced find-files criteria.
public struct SearchCriteria: Codable, Sendable, Equatable {
    public var namePatterns: String
    public var nameRegularExpression: String?
    public var nameRegexCaseSensitive: Bool
    public var minimumSize: SearchSizeLimit?
    public var maximumSize: SearchSizeLimit?
    public var modifiedAfter: Date?
    public var modifiedBefore: Date?
    public var notOlderThan: SearchAgeLimit?
    public var attributes: SearchAttributeFilter
    public var content: SearchContentCriteria?
    public var maximumDepth: Int?
    public var followSymlinks: Bool

    public init(
        namePatterns: String = "*",
        nameRegularExpression: String? = nil,
        nameRegexCaseSensitive: Bool = false,
        minimumSize: SearchSizeLimit? = nil,
        maximumSize: SearchSizeLimit? = nil,
        modifiedAfter: Date? = nil,
        modifiedBefore: Date? = nil,
        notOlderThan: SearchAgeLimit? = nil,
        attributes: SearchAttributeFilter = SearchAttributeFilter(),
        content: SearchContentCriteria? = nil,
        maximumDepth: Int? = nil,
        followSymlinks: Bool = false
    ) {
        self.namePatterns = namePatterns
        self.nameRegularExpression = nameRegularExpression
        self.nameRegexCaseSensitive = nameRegexCaseSensitive
        self.minimumSize = minimumSize
        self.maximumSize = maximumSize
        self.modifiedAfter = modifiedAfter
        self.modifiedBefore = modifiedBefore
        self.notOlderThan = notOlderThan
        self.attributes = attributes
        self.content = content
        self.maximumDepth = maximumDepth
        self.followSymlinks = followSymlinks
    }

    /// Walks roots recursively, streaming each newly discovered match through `progress`.
    public static func walk(
        roots: [URL],
        criteria: SearchCriteria,
        now: Date = Date(),
        calendar: Calendar = .current,
        progress: (@Sendable (SearchWalkProgress) -> Void)? = nil
    ) throws -> SearchWalkReport {
        try criteria.validate()
        var matches: [SearchMatch] = []
        var inaccessible: [URL] = []
        var issues: [SearchWalkIssue] = []
        var visited = 0
        var seen: Set<String> = []
        var visitedDirectories: Set<SearchDirectoryIdentity> = []
        let (includePatterns, excludePatterns) = criteria.splitPatterns(criteria.namePatterns)
        let includeMatcher = FileNamePattern.Matcher(patterns: includePatterns)
        let excludeMatcher = FileNamePattern.Matcher(patterns: excludePatterns)
        let nameRegex = try criteria.makeNameRegex()
        let contentRegex = try criteria.makeContentRegex()
        func visit(_ url: URL, depth: Int) throws {
            try Task.checkCancellation()
            let path = url.standardizedFileURL.path
            guard seen.insert(path).inserted else { return }
            var linkInfo = stat()
            guard lstat(url.path, &linkInfo) == 0 else { return }
            let isLink = (linkInfo.st_mode & S_IFMT) == S_IFLNK
            if isLink && !criteria.followSymlinks {
                let info = linkInfo
                try process(url, info: info, isLink: true, depth: depth)
                return
            }

            var info = stat()
            if stat(url.path, &info) != 0 {
                issues.append(SearchWalkIssue(url: url, message: String(cString: strerror(errno))))
                return
            }
            try process(url, info: info, isLink: isLink, depth: depth)
            guard (info.st_mode & S_IFMT) == S_IFDIR,
                  criteria.maximumDepth.map({ depth <= $0 }) ?? true else { return }
            if (info.st_mode & S_IFMT) == S_IFDIR {
                let identity = SearchDirectoryIdentity(device: UInt64(info.st_dev), inode: UInt64(info.st_ino))
                guard visitedDirectories.insert(identity).inserted else { return }
            }
            let children: [String]
            do {
                children = try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
            } catch {
                inaccessible.append(url)
                issues.append(SearchWalkIssue(url: url, message: error.localizedDescription))
                return
            }
            for name in children {
                try visit(url.appendingPathComponent(name), depth: depth + 1)
            }
        }

        func process(_ url: URL, info: stat, isLink: Bool, depth: Int) throws {
            try Task.checkCancellation()
            visited += 1
            let mode = info.st_mode & S_IFMT
            let isDirectory = mode == S_IFDIR
            let name = url.lastPathComponent
            let hidden = name.hasPrefix(".") || (info.st_flags & UInt32(UF_HIDDEN)) != 0
            let executable = (info.st_mode & 0o111) != 0
            let size = UInt64(max(info.st_size, 0))
            let modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000)

            guard criteria.metadataMatches(
                name: name,
                size: size,
                modifiedAt: modified,
                isHidden: hidden,
                isSymbolicLink: isLink,
                isDirectory: isDirectory,
                isExecutable: executable,
                now: now,
                calendar: calendar,
                nameRegex: nameRegex,
                includeMatcher: includeMatcher,
                excludeMatcher: excludeMatcher
            ) else {
                progress?(SearchWalkProgress(visitedCount: visited, matchCount: matches.count, currentURL: url))
                return
            }

            if let content = criteria.content, !isDirectory {
                do {
                    let found = try criteria.contentMatches(
                        url,
                        criteria: content,
                        regex: contentRegex
                    )
                    guard found else {
                        progress?(SearchWalkProgress(visitedCount: visited, matchCount: matches.count, currentURL: url))
                        return
                    }
                } catch {
                    issues.append(SearchWalkIssue(url: url, message: error.localizedDescription))
                    progress?(SearchWalkProgress(visitedCount: visited, matchCount: matches.count, currentURL: url))
                    return
                }
            } else if criteria.content != nil && isDirectory {
                progress?(SearchWalkProgress(visitedCount: visited, matchCount: matches.count, currentURL: url))
                return
            }

            let match = SearchMatch(
                url: url,
                name: name,
                isDirectory: isDirectory,
                isSymbolicLink: isLink,
                size: size,
                modifiedAt: modified
            )
            matches.append(match)
            progress?(SearchWalkProgress(visitedCount: visited, matchCount: matches.count, currentURL: url, match: match))
        }

        for root in roots { try visit(root, depth: 0) }
        return SearchWalkReport(matches: matches, inaccessibleDirectories: inaccessible, issues: issues, visitedCount: visited)
    }

    private func validate() throws {
        guard maximumDepth.map({ $0 >= 0 }) ?? true else { throw SearchCriteriaError.invalidDepth }
        if let modifiedAfter, let modifiedBefore, modifiedAfter > modifiedBefore {
            throw SearchCriteriaError.invalidDateRange
        }
        if let minimumSize, let maximumSize, minimumSize.bytes > maximumSize.bytes {
            throw SearchCriteriaError.invalidSizeRange
        }
        _ = try makeNameRegex()
        _ = try makeContentRegex()
        if let content, content.text.isEmpty { throw SearchCriteriaError.emptyContentQuery }
    }

    private func makeNameRegex() throws -> NSRegularExpression? {
        guard let pattern = nameRegularExpression else { return nil }
        do {
            return try NSRegularExpression(pattern: pattern, options: nameRegexCaseSensitive ? [] : [.caseInsensitive])
        } catch {
            throw SearchCriteriaError.invalidNameRegex(error.localizedDescription)
        }
    }

    private func makeContentRegex() throws -> NSRegularExpression? {
        guard let content, content.isRegularExpression else { return nil }
        do {
            return try NSRegularExpression(
                pattern: content.text,
                options: content.caseSensitive ? [] : [.caseInsensitive]
            )
        } catch {
            throw SearchCriteriaError.invalidContentRegex(error.localizedDescription)
        }
    }

    private func metadataMatches(
        name: String,
        size: UInt64,
        modifiedAt: Date,
        isHidden: Bool,
        isSymbolicLink: Bool,
        isDirectory: Bool,
        isExecutable: Bool,
        now: Date,
        calendar: Calendar,
        nameRegex: NSRegularExpression?,
        includeMatcher: FileNamePattern.Matcher,
        excludeMatcher: FileNamePattern.Matcher
    ) -> Bool {
        guard includeMatcher.matches(name) else { return false }
        if excludeMatcher.matches(name) { return false }
        if let nameRegex, !nameRegex.matches(name) { return false }
        if let minimumSize, size < minimumSize.bytes { return false }
        if let maximumSize, size > maximumSize.bytes { return false }
        if let modifiedAfter, modifiedAt < modifiedAfter { return false }
        if let modifiedBefore, modifiedAt > modifiedBefore { return false }
        if let notOlderThan,
           let threshold = notOlderThan.threshold(relativeTo: now, calendar: calendar),
           modifiedAt < threshold { return false }
        if let hidden = attributes.hidden, hidden != isHidden { return false }
        if let symbolicLink = attributes.symbolicLink, symbolicLink != isSymbolicLink { return false }
        if let executable = attributes.executable, executable != isExecutable { return false }
        switch attributes.kind {
        case .any: break
        case .filesOnly where isDirectory: return false
        case .directoriesOnly where !isDirectory: return false
        default: break
        }
        return true
    }

    private func splitPatterns(_ patterns: String) -> (includes: String, excludes: String) {
        func substringMatchPatterns(_ value: String) -> String {
            value.split(separator: ";", omittingEmptySubsequences: false).map { part in
                let pattern = part.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !pattern.isEmpty,
                      !pattern.contains("*"),
                      !pattern.contains("?") else { return pattern }
                return "*\(pattern)*"
            }.joined(separator: ";")
        }
        guard let separator = patterns.firstIndex(of: "|") else {
            let trimmed = patterns.trimmingCharacters(in: .whitespacesAndNewlines)
            return (substringMatchPatterns(trimmed.isEmpty ? "*" : trimmed), "")
        }
        let includes = String(patterns[..<separator]).trimmingCharacters(in: .whitespacesAndNewlines)
        let excludes = String(patterns[patterns.index(after: separator)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (
            substringMatchPatterns(includes.isEmpty ? "*" : includes),
            substringMatchPatterns(excludes)
        )
    }

    private func contentMatches(
        _ url: URL,
        criteria: SearchContentCriteria,
        regex: NSRegularExpression?
    ) throws -> Bool {
        let descriptor = open(url.path, O_RDONLY | (followSymlinks ? 0 : O_NOFOLLOW))
        guard descriptor >= 0 else { throw SearchCriteriaError.invalidTextEncoding(url) }
        defer { close(descriptor) }

        let overlap = criteria.isRegularExpression
            ? 64 * 1024
            : max(criteria.text.count + (criteria.wholeWords ? 2 : 0), 4)
        var bytes = Data()
        var previousText = ""
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: 64 * 1024, alignment: 1)
        defer { buffer.deallocate() }

        while true {
            try Task.checkCancellation()
            let count = read(descriptor, buffer, 64 * 1024)
            if count < 0 {
                if errno == EINTR { continue }
                throw SearchCriteriaError.invalidTextEncoding(url)
            }
            let isFinal = count == 0
            if count > 0 { bytes.append(buffer.assumingMemoryBound(to: UInt8.self), count: count) }

            let processCount = decodablePrefixLength(bytes, encoding: criteria.encoding, final: isFinal)
            if processCount > 0 {
                let data = Data(bytes.prefix(processCount))
                guard let decoded = String(data: data, encoding: criteria.encoding.stringEncoding) else {
                    throw SearchCriteriaError.invalidTextEncoding(url)
                }
                let window = previousText + decoded
                if containsMatch(window, criteria: criteria, regex: regex, isFinal: isFinal) {
                    return !criteria.filesNotContaining
                }
                previousText = String(window.suffix(overlap))
                bytes = Data(bytes.dropFirst(processCount))
            } else if isFinal && !previousText.isEmpty,
                      containsMatch(previousText, criteria: criteria, regex: regex, isFinal: true) {
                return !criteria.filesNotContaining
            }
            if isFinal { return criteria.filesNotContaining }
        }
    }

    private func decodablePrefixLength(
        _ data: Data,
        encoding: SearchTextEncoding,
        final: Bool
    ) -> Int {
        let count = data.count
        if final { return count }
        switch encoding {
        case .utf8:
            var boundary = max(0, count - 4)
            guard boundary > 0 else { return 0 }
            var leadIndex = boundary - 1
            while leadIndex > 0 && data[leadIndex] & 0xc0 == 0x80 {
                leadIndex -= 1
            }
            let lead = data[leadIndex]
            let expectedLength = lead < 0x80 ? 1 : (lead & 0xe0 == 0xc0 ? 2 : (lead & 0xf0 == 0xe0 ? 3 : 4))
            if boundary - leadIndex < expectedLength { boundary = leadIndex }
            return boundary
        case .utf16LittleEndian, .utf16BigEndian:
            var boundary = count - (count % 2)
            boundary = max(0, boundary - 2)
            if boundary >= 2 {
                let first = data[boundary - 2]
                let second = data[boundary - 1]
                let codeUnit = encoding == .utf16LittleEndian
                    ? UInt16(first) | (UInt16(second) << 8)
                    : (UInt16(first) << 8) | UInt16(second)
                if (0xd800...0xdbff).contains(codeUnit) { boundary -= 2 }
            }
            return boundary
        case .isoLatin1, .windows1252:
            return count
        }
    }

    private func containsMatch(
        _ text: String,
        criteria: SearchContentCriteria,
        regex: NSRegularExpression?,
        isFinal: Bool
    ) -> Bool {
        if let regex {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            return regex.matches(in: text, range: range).contains { match in
                guard criteria.wholeWords else { return true }
                guard let swiftRange = Range(match.range, in: text) else { return false }
                if !isFinal && swiftRange.upperBound == text.endIndex { return false }
                return isWholeWordRange(swiftRange, in: text)
            }
        }

        let options: String.CompareOptions = criteria.caseSensitive ? [] : [.caseInsensitive]
        var start = text.startIndex
        while start < text.endIndex,
              let range = text.range(of: criteria.text, options: options, range: start..<text.endIndex) {
            if !criteria.wholeWords { return true }
            if (isFinal || range.upperBound < text.endIndex) && isWholeWordRange(range, in: text) {
                return true
            }
            guard range.lowerBound < text.endIndex else { break }
            start = text.index(after: range.lowerBound)
        }
        return false
    }

    private func isWholeWordRange(_ range: Range<String.Index>, in text: String) -> Bool {
        let start = range.lowerBound
        let end = range.upperBound
        let leftIsWord = start > text.startIndex && text[text.index(before: start)].isSearchWordCharacter
        let rightIsWord = end < text.endIndex && text[end].isSearchWordCharacter
        return !leftIsWord && !rightIsWord
    }
}

/// Versioned persistence for named search criteria and the most recently used criteria.
public struct SearchTemplateStore: Sendable {
    public static let currentVersion = 1
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public static func applicationSupportStore(
        fileManager: FileManager = .default
    ) throws -> SearchTemplateStore {
        guard let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw SearchTemplateError.applicationSupportUnavailable
        }
        return SearchTemplateStore(fileURL: support
            .appendingPathComponent("Wscommander", isDirectory: true)
            .appendingPathComponent("search-templates.json"))
    }

    public func save(_ criteria: SearchCriteria, named name: String) throws {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw SearchTemplateError.emptyName }
        var document = try readDocument()
        document.templates[key] = criteria
        try write(document)
    }

    public func load(named name: String) throws -> SearchCriteria? {
        try readDocument().templates[name]
    }

    public func names() throws -> [String] {
        try readDocument().templates.keys.sorted()
    }

    public func saveLast(_ criteria: SearchCriteria) throws {
        var document = try readDocument()
        document.lastCriteria = criteria
        try write(document)
    }

    public func loadLast() throws -> SearchCriteria? {
        try readDocument().lastCriteria
    }

    private func readDocument() throws -> SearchTemplateDocument {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return SearchTemplateDocument() }
        let document = try JSONDecoder().decode(SearchTemplateDocument.self, from: Data(contentsOf: fileURL))
        guard document.version == Self.currentVersion else {
            throw SearchTemplateError.unsupportedVersion(document.version)
        }
        return document
    }

    private func write(_ document: SearchTemplateDocument) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(document).write(to: fileURL, options: .atomic)
    }
}

private struct SearchTemplateDocument: Codable {
    var version = SearchTemplateStore.currentVersion
    var templates: [String: SearchCriteria] = [:]
    var lastCriteria: SearchCriteria?
}

public enum SearchTemplateError: Error, Equatable, LocalizedError {
    case applicationSupportUnavailable
    case emptyName
    case unsupportedVersion(Int)

    public var errorDescription: String? {
        switch self {
        case .applicationSupportUnavailable: "Application Support is unavailable."
        case .emptyName: "A search template must have a name."
        case .unsupportedVersion(let version): "Search template version \(version) is not supported."
        }
    }
}
private struct SearchDirectoryIdentity: Hashable {
    let device: UInt64
    let inode: UInt64
}
private extension Character {
    var isSearchWordCharacter: Bool {
        unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) || $0 == "_" }
    }
}

private extension NSRegularExpression {
    func matches(_ value: String) -> Bool {
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return firstMatch(in: value, range: range) != nil
    }
}
