import Darwin
import Foundation
private struct SearchArchiveEntry {
    let path: String
    let size: UInt64
    let modifiedAt: Date?
    let isDirectory: Bool
    let isSymbolicLink: Bool
    let isEncrypted: Bool
}

private struct SearchArchiveView {
    let entries: [SearchArchiveEntry]
    let extract: (String, URL) throws -> Void
}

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

    public let isArchiveMember: Bool
    /// Captured before publishing a local match. Archive members never carry a pane source.
    public fileprivate(set) var paneHit: SearchPaneHit?
    public var id: URL { url }

    public init(url: URL, name: String, isDirectory: Bool, isSymbolicLink: Bool, size: UInt64, modifiedAt: Date, isArchiveMember: Bool = false) {
        self.isArchiveMember = isArchiveMember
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
    public let skippedLargeArchiveEntries: Int

    public init(
        matches: [SearchMatch],
        inaccessibleDirectories: [URL],
        issues: [SearchWalkIssue],
        visitedCount: Int,
        skippedLargeArchiveEntries: Int = 0
    ) {
        self.matches = matches
        self.inaccessibleDirectories = inaccessibleDirectories
        self.issues = issues
        self.visitedCount = visitedCount
        self.skippedLargeArchiveEntries = skippedLargeArchiveEntries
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
        case .invalidNameRegex(let message): return String(localized: "The filename regular expression is invalid: \(message)", bundle: .main, comment: "Search criteria or template error.")
        case .invalidContentRegex(let message): return String(localized: "The content regular expression is invalid: \(message)", bundle: .main, comment: "Search criteria or template error.")
        case .emptyContentQuery: return String(localized: "The content search text cannot be empty.", bundle: .main, comment: "Search criteria or template error.")
        case .invalidDateRange: return String(localized: "The modified-date range is invalid.", bundle: .main, comment: "Search criteria or template error.")
        case .invalidDepth: return String(localized: "The maximum search depth cannot be negative.", bundle: .main, comment: "Search criteria or template error.")
        case .invalidSizeRange: return String(localized: "The minimum search size exceeds the maximum.", bundle: .main, comment: "Search criteria or template error.")
        case .invalidTextEncoding(let url): return String(localized: "Unable to decode text using the selected encoding: \(url.path)", bundle: .main, comment: "Search criteria or template error.")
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
    public var searchArchives: Bool

    private enum CodingKeys: String, CodingKey {
        case namePatterns, nameRegularExpression, nameRegexCaseSensitive, minimumSize, maximumSize
        case modifiedAfter, modifiedBefore, notOlderThan, attributes, content, maximumDepth, followSymlinks
        case searchArchives
    }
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
        followSymlinks: Bool = false,
        searchArchives: Bool = false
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
        self.searchArchives = searchArchives
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            namePatterns: try values.decode(String.self, forKey: .namePatterns),
            nameRegularExpression: try values.decodeIfPresent(String.self, forKey: .nameRegularExpression),
            nameRegexCaseSensitive: try values.decode(Bool.self, forKey: .nameRegexCaseSensitive),
            minimumSize: try values.decodeIfPresent(SearchSizeLimit.self, forKey: .minimumSize),
            maximumSize: try values.decodeIfPresent(SearchSizeLimit.self, forKey: .maximumSize),
            modifiedAfter: try values.decodeIfPresent(Date.self, forKey: .modifiedAfter),
            modifiedBefore: try values.decodeIfPresent(Date.self, forKey: .modifiedBefore),
            notOlderThan: try values.decodeIfPresent(SearchAgeLimit.self, forKey: .notOlderThan),
            attributes: try values.decode(SearchAttributeFilter.self, forKey: .attributes),
            content: try values.decodeIfPresent(SearchContentCriteria.self, forKey: .content),
            maximumDepth: try values.decodeIfPresent(Int.self, forKey: .maximumDepth),
            followSymlinks: try values.decode(Bool.self, forKey: .followSymlinks),
            searchArchives: try values.decodeIfPresent(Bool.self, forKey: .searchArchives) ?? false
        )
    }

    /// Walks roots recursively, streaming each newly discovered match through `progress`.
    public static func walk(
        roots: [URL],
        criteria: SearchCriteria,
        now: Date = Date(),
        calendar: Calendar = .current,
        maximumMatches: Int? = nil,
        capturePaneHits: Bool = false,
        progress: (@Sendable (SearchWalkProgress) -> Void)? = nil
    ) throws -> SearchWalkReport {
        try criteria.validate()
        var matches: [SearchMatch] = []
        var inaccessible: [URL] = []
        var issues: [SearchWalkIssue] = []
        var visited = 0
        var seen: Set<String> = []
        var visitedDirectories: Set<SearchDirectoryIdentity> = []
        var skippedLargeArchiveEntries = 0
        var reachedMatchLimit = maximumMatches.map { $0 <= 0 } ?? false
        let (includePatterns, excludePatterns) = criteria.splitPatterns(criteria.namePatterns)
        let includeMatcher = FileNamePattern.Matcher(patterns: includePatterns)
        let excludeMatcher = FileNamePattern.Matcher(patterns: excludePatterns)
        let nameRegex = try criteria.makeNameRegex()
        let contentRegex = try criteria.makeContentRegex()
        let fastScanner = criteria.content.flatMap { SearchStreamScanner(contentCriteria: $0) }
        let childBatchSize = SearchParallel.width * 4

        func metadataMatches(name: String, info: stat, isLink: Bool) -> Bool {
            criteria.metadataMatches(
                name: name,
                size: UInt64(max(info.st_size, 0)),
                modifiedAt: Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000),
                isHidden: name.hasPrefix(".") || (info.st_flags & UInt32(UF_HIDDEN)) != 0,
                isSymbolicLink: isLink,
                isDirectory: info.st_mode & S_IFMT == S_IFDIR,
                isExecutable: (info.st_mode & 0o111) != 0,
                now: now,
                calendar: calendar,
                nameRegex: nameRegex,
                includeMatcher: includeMatcher,
                excludeMatcher: excludeMatcher
            )
        }

        /// Lists a directory with `getattrlistbulk`, falling back to FileManager (and its error) on failure.
        func listChildren(of url: URL) throws -> [SearchChild]? {
            var children: [SearchChild]
            do {
                children = try SearchBulkDirectory.entries(atPath: url.path, includeIdentity: capturePaneHits).map { entry in
                    if entry.isRegularFile {
                        return SearchChild(name: entry.name, url: url.appendingPathComponent(entry.name, isDirectory: false),
                                           info: entry.regularFileStat)
                    }
                    let childURL = entry.isDirectory
                        ? url.appendingPathComponent(entry.name, isDirectory: true)
                        : url.appendingPathComponent(entry.name)
                    return SearchChild(name: entry.name, url: childURL, info: nil)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                do {
                    children = try FileManager.default.contentsOfDirectory(atPath: url.path).map {
                        SearchChild(name: $0, url: url.appendingPathComponent($0), info: nil)
                    }
                } catch {
                    inaccessible.append(url)
                    issues.append(SearchWalkIssue(url: url, message: error.localizedDescription))
                    return nil
                }
            }
            children.sort { $0.name < $1.name }
            return children
        }

        /// Evaluates content criteria for listed regular files in parallel; results are consumed in walk order.
        func precomputeContent(_ batch: ArraySlice<SearchChild>) -> [Result<Bool, Error>?] {
            var results = [Result<Bool, Error>?](repeating: nil, count: batch.count)
            guard let content = criteria.content, SearchParallel.width > 1 else { return results }
            var candidates: [(offset: Int, url: URL)] = []
            for (offset, child) in batch.enumerated() {
                guard let info = child.info else { continue }
                if criteria.searchArchives && (info.st_size >= 32_774 || ArchiveFormat.hasBuiltInArchiveFilename(child.url)
                    || ArchiveBackendRegistry.shared.matchesFilename(child.url)) { continue }
                guard metadataMatches(name: child.name, info: info, isLink: false) else { continue }
                candidates.append((offset, child.url))
            }
            guard candidates.count > 1 else { return results }
            let computed = SearchCancellation.withCheck { checkCancellation in
                SearchParallel.map(count: candidates.count) { index in
                    Result {
                        try criteria.contentMatches(candidates[index].url, criteria: content, regex: contentRegex,
                                                    fastScanner: fastScanner, checkCancellation: checkCancellation)
                    }
                }
            }
            for (candidate, result) in zip(candidates, computed) { results[candidate.offset] = result }
            return results
        }

        func visit(_ url: URL, depth: Int, parent: LocalListingIdentity? = nil,
                   listedInfo: stat? = nil, precomputedContent: Result<Bool, Error>? = nil) throws {
            try Task.checkCancellation()
            guard !reachedMatchLimit else { return }
            let path = url.standardizedFileURL.path
            guard seen.insert(path).inserted else { return }
            var info = stat()
            var isLink = false
            var linkInfo = stat()
            if let listedInfo {
                // Regular files listed by getattrlistbulk already carry lstat/stat-equivalent metadata.
                info = listedInfo
            } else {
                guard lstat(url.path, &linkInfo) == 0 else { return }
                isLink = (linkInfo.st_mode & S_IFMT) == S_IFLNK
                if isLink && !criteria.followSymlinks {
                    try process(url, info: linkInfo, isLink: true, parent: parent)
                    return
                }
                if !isLink {
                    info = linkInfo
                } else if stat(url.path, &info) != 0 {
                    issues.append(SearchWalkIssue(url: url, message: String(cString: strerror(errno))))
                    return
                }
            }
            let mode = info.st_mode & S_IFMT
            let archiveCandidate = mode == S_IFREG && criteria.searchArchives && !isLink
                && (ArchiveFormat.hasBuiltInArchiveFilename(url) || ArchiveBackendRegistry.shared.matchesFilename(url)
                    || ArchiveBackendRegistry.shared.matchesMagic(at: url) || info.st_size >= 32_774)
            let detectedArchiveFormat: ArchiveFormat?
            if archiveCandidate {
                do {
                    let detected = try ArchiveFormat.detect(at: url)
                    let externalDefinition = try ArchiveBackendRegistry.shared.definition(for: url)
                    detectedArchiveFormat = detected ?? (externalDefinition != nil ? .sevenZip : nil)
                }
                catch {
                    issues.append(SearchWalkIssue(url: url, message: error.localizedDescription))
                    detectedArchiveFormat = nil
                }
            } else {
                detectedArchiveFormat = nil
            }
            if detectedArchiveFormat != nil {
                visited += 1
                progress?(SearchWalkProgress(visitedCount: visited, matchCount: matches.count, currentURL: url))
            } else {
                try process(url, info: info, isLink: isLink, parent: parent,
                            followedLink: isLink ? LocalListingIdentity(linkInfo) : nil, precomputedContent: precomputedContent)
            }
            if reachedMatchLimit { return }
            if mode == S_IFDIR {
                guard criteria.maximumDepth.map({ depth <= $0 }) ?? true else { return }
                let identity = SearchDirectoryIdentity(device: UInt64(info.st_dev), inode: UInt64(info.st_ino))
                guard visitedDirectories.insert(identity).inserted else { return }
                guard let children = try listChildren(of: url) else { return }
                let directory = capturePaneHits ? LocalListingIdentity(info) : nil
                var batchStart = 0
                while batchStart < children.count && !reachedMatchLimit {
                    let batchEnd = min(children.count, batchStart + childBatchSize)
                    let precomputed = precomputeContent(children[batchStart..<batchEnd])
                    for index in batchStart..<batchEnd {
                        let child = children[index]
                        try visit(child.url, depth: depth + 1, parent: directory, listedInfo: child.info,
                                  precomputedContent: precomputed[index - batchStart])
                        if reachedMatchLimit { break }
                    }
                    batchStart = batchEnd
                }
            } else if let detectedArchiveFormat {
                try visitArchive(url, format: detectedArchiveFormat)
            }
        }

        func visitArchive(
            _ archiveURL: URL,
            format: ArchiveFormat,
            nestedDepth: Int = 0,
            resultPrefix: String? = nil
        ) throws {
            try Task.checkCancellation()
            do {
                guard let archive = try makeSearchArchiveView(url: archiveURL, format: format) else { return }
                for entry in archive.entries {
                    try Task.checkCancellation()
                    if reachedMatchLimit { break }
                    let entryPath = entry.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    guard !entryPath.isEmpty else { continue }
                    let name = (entryPath as NSString).lastPathComponent
                    let resultURL = URL(fileURLWithPath: (resultPrefix ?? archiveURL.path) + "!/" + entryPath)
                    let size = entry.size
                    let modified = entry.modifiedAt ?? ((try? archiveURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
                    visited += 1
                    if entry.isEncrypted {
                        issues.append(SearchWalkIssue(url: resultURL, message: String(localized: "Encrypted archive entry was skipped.", bundle: .main, comment: "Search criteria or template error.")))
                    }
                    var found = criteria.metadataMatches(
                        name: name, size: size, modifiedAt: modified,
                        isHidden: name.hasPrefix("."), isSymbolicLink: entry.isSymbolicLink,
                        isDirectory: entry.isDirectory, isExecutable: false,
                        now: now, calendar: calendar, nameRegex: nameRegex,
                        includeMatcher: includeMatcher, excludeMatcher: excludeMatcher
                    )
                    if criteria.content != nil && (entry.isDirectory || entry.isSymbolicLink) { found = false }
                    let tooLargeForContent = criteria.content != nil && !entry.isDirectory && !entry.isSymbolicLink
                        && entry.size > 16 * 1024 * 1024 && !entry.isEncrypted
                    if tooLargeForContent { skippedLargeArchiveEntries += 1 }
                    if found, let content = criteria.content, !entry.isDirectory {
                        if entry.isEncrypted {
                            found = false
                        } else if tooLargeForContent {
                            found = false
                        } else {
                            let temporary = FileManager.default.temporaryDirectory
                                .appendingPathComponent("wscommander-search-\(UUID().uuidString)", isDirectory: true)
                            do {
                                let temporaryFolder = try StagedEntry.createFolder(at: temporary)
                                defer { _ = temporaryFolder.remove() }
                                try temporaryFolder.recording { try archive.extract(entry.path, temporary) }
                                let extracted = temporary.appendingPathComponent(entryPath)
                                try temporaryFolder.require(extracted)
                                found = try criteria.contentMatches(extracted, criteria: content, regex: contentRegex,
                                                                    fastScanner: fastScanner)
                            } catch is CancellationError {
                                throw CancellationError()
                            } catch {
                                issues.append(SearchWalkIssue(url: resultURL, message: error.localizedDescription))
                                found = false
                            }
                        }
                    }
                    if nestedDepth == 0 && !tooLargeForContent && !entry.isDirectory && !entry.isSymbolicLink
                        && (ArchiveFormat.isArchiveFilename(URL(fileURLWithPath: entryPath)) || entry.size >= 32_774) {
                        let temporary = FileManager.default.temporaryDirectory
                            .appendingPathComponent("wscommander-nested-search-\(UUID().uuidString)", isDirectory: true)
                        do {
                            let temporaryFolder = try StagedEntry.createFolder(at: temporary)
                            defer { _ = temporaryFolder.remove() }
                            try temporaryFolder.recording { try archive.extract(entry.path, temporary) }
                            let nestedURL = temporary.appendingPathComponent(entryPath)
                            try temporaryFolder.require(nestedURL)
                            let detected = try ArchiveFormat.detect(at: nestedURL)
                            let hasExternalDefinition = try ArchiveBackendRegistry.shared.definition(for: nestedURL) != nil
                            if let nestedFormat = detected ?? (hasExternalDefinition ? .sevenZip : nil) {
                                try visitArchive(
                                    nestedURL,
                                    format: nestedFormat,
                                    nestedDepth: nestedDepth + 1,
                                    resultPrefix: resultURL.path
                                )
                            }
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            issues.append(SearchWalkIssue(url: resultURL, message: error.localizedDescription))
                        }
                    }
                    if found {
                        let match = SearchMatch(url: resultURL, name: name, isDirectory: entry.isDirectory,
                                                isSymbolicLink: entry.isSymbolicLink, size: size, modifiedAt: modified, isArchiveMember: true)
                        matches.append(match)
                        progress?(SearchWalkProgress(visitedCount: visited, matchCount: matches.count, currentURL: resultURL, match: match))
                    } else {
                        progress?(SearchWalkProgress(visitedCount: visited, matchCount: matches.count, currentURL: resultURL))
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                issues.append(SearchWalkIssue(url: archiveURL, message: error.localizedDescription))
            }
        }
        func process(_ url: URL, info: stat, isLink: Bool, parent: LocalListingIdentity?,
                     followedLink: LocalListingIdentity? = nil, precomputedContent: Result<Bool, Error>? = nil) throws {
            try Task.checkCancellation()
            visited += 1
            let mode = info.st_mode & S_IFMT
            let isDirectory = mode == S_IFDIR
            let name = url.lastPathComponent
            let size = UInt64(max(info.st_size, 0))
            let modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000)

            guard metadataMatches(name: name, info: info, isLink: isLink) else {
                progress?(SearchWalkProgress(visitedCount: visited, matchCount: matches.count, currentURL: url))
                return
            }

            // Explicit file roots have no enclosing walk frame. Pin the parent
            // before a potentially long content scan, just as for directory children.
            let rootHit = capturePaneHits && parent == nil ? SearchPaneHit(capturing: url) : nil
            if let content = criteria.content, !isDirectory {
                do {
                    let found = try precomputedContent?.get() ?? criteria.contentMatches(
                        url,
                        criteria: content,
                        regex: contentRegex,
                        fastScanner: fastScanner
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

            var match = SearchMatch(
                url: url,
                name: name,
                isDirectory: isDirectory,
                isSymbolicLink: isLink,
                size: size,
                modifiedAt: modified
            )
            if capturePaneHits, isLink || mode == S_IFREG || isDirectory {
                // Use the metadata that passed the filters, even if a parallel content
                // scan or the progress callback outlives this name in the directory.
                let item = followedLink ?? LocalListingIdentity(info)
                if let parent {
                    match.paneHit = SearchPaneHit(url: url.standardizedFileURL, identity: .init(item: item, parent: parent))
                } else if rootHit?.identity.item == item {
                    match.paneHit = rootHit
                }
            }
            matches.append(match)
            progress?(SearchWalkProgress(visitedCount: visited, matchCount: matches.count, currentURL: url, match: match))
            if let maximumMatches, matches.count >= maximumMatches { reachedMatchLimit = true }
        }

        for root in roots {
            try visit(root, depth: 0)
            if reachedMatchLimit { break }
        }
        return SearchWalkReport(matches: matches, inaccessibleDirectories: inaccessible, issues: issues,
                                visitedCount: visited, skippedLargeArchiveEntries: skippedLargeArchiveEntries)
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
        regex: NSRegularExpression?,
        fastScanner: SearchStreamScanner? = nil,
        checkCancellation: () throws -> Void = { try Task.checkCancellation() }
    ) throws -> Bool {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | (followSymlinks ? 0 : O_NOFOLLOW))
        guard descriptor >= 0 else { throw SearchCriteriaError.invalidTextEncoding(url) }
        defer { close(descriptor) }

        if let fastScanner {
            let outcome: SearchStreamScanner.Outcome
            do {
                outcome = try fastScanner.scan(descriptor: descriptor, stopOnMatch: true, checkCancellation: checkCancellation)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw SearchCriteriaError.invalidTextEncoding(url)
            }
            if outcome.invalidEncoding { throw SearchCriteriaError.invalidTextEncoding(url) }
            return outcome.found != criteria.filesNotContaining
        }

        let overlap = criteria.isRegularExpression
            ? 64 * 1024
            : max(criteria.text.count + (criteria.wholeWords ? 2 : 0), 4)
        let chunkSize = 64 * 1024
        let capacity = chunkSize + 64
        let storage = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        defer { storage.deallocate() }
        var pending = 0
        var previousText = ""

        while true {
            try checkCancellation()
            let count = read(descriptor, storage + pending, min(chunkSize, capacity - pending))
            if count < 0 {
                if errno == EINTR { continue }
                throw SearchCriteriaError.invalidTextEncoding(url)
            }
            let isFinal = count == 0
            pending += count

            let processCount = decodablePrefixLength(
                UnsafeBufferPointer(start: storage, count: pending),
                encoding: criteria.encoding,
                final: isFinal
            )
            if processCount > 0 {
                guard let decoded = String(
                    bytes: UnsafeBufferPointer(start: storage, count: processCount),
                    encoding: criteria.encoding.stringEncoding
                ) else {
                    throw SearchCriteriaError.invalidTextEncoding(url)
                }
                let window = previousText + decoded
                if containsMatch(window, criteria: criteria, regex: regex, isFinal: isFinal) {
                    return !criteria.filesNotContaining
                }
                previousText = String(window.suffix(overlap))
                pending -= processCount
                if pending > 0 { memmove(storage, storage + processCount, pending) }
            } else if isFinal && !previousText.isEmpty,
                      containsMatch(previousText, criteria: criteria, regex: regex, isFinal: true) {
                return !criteria.filesNotContaining
            }
            if isFinal { return criteria.filesNotContaining }
        }
    }

    private func decodablePrefixLength(
        _ data: UnsafeBufferPointer<UInt8>,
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
        case .applicationSupportUnavailable: String(localized: "Application Support is unavailable.", bundle: .main, comment: "Search criteria or template error.")
        case .emptyName: String(localized: "A search template must have a name.", bundle: .main, comment: "Search criteria or template error.")
        case .unsupportedVersion(let version): String(localized: "Search template version \(version) is not supported.", bundle: .main, comment: "Search criteria or template error.")
        }
    }
}
private struct SearchDirectoryIdentity: Hashable {
    let device: UInt64
    let inode: UInt64
}

private func makeSearchArchiveView(url: URL, format: ArchiveFormat) throws -> SearchArchiveView? {
    if [.gzip, .xz, .bzip2].contains(format) {
        let reader = try CompressedStreamArchiveReader(url: url, format: format)
        return SearchArchiveView(entries: reader.entries.map {
            SearchArchiveEntry(path: $0.path, size: $0.size, modifiedAt: $0.modificationDate,
                               isDirectory: false, isSymbolicLink: false, isEncrypted: false)
        }, extract: { path, destination in
            guard let entry = reader.entries.first(where: { $0.path == path }) else { return }
            _ = try reader.extract([entry], to: destination, conflict: .fail, progress: nil)
        })
    }
    let registry = ArchiveBackendRegistry.shared
    guard let reader = try registry.backend(at: url) else { return nil }
    return SearchArchiveView(entries: reader.entries.map {
        SearchArchiveEntry(path: $0.path, size: $0.size, modifiedAt: $0.modificationDate,
                           isDirectory: $0.isDirectory, isSymbolicLink: $0.isSymlink, isEncrypted: $0.isEncrypted)
    }, extract: { path, destination in
        _ = try reader.extract(paths: [path], to: destination, conflict: .fail, progress: nil)
    })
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

// MARK: - Fast search primitives shared by Find Files and Quick Search

/// A directory child awaiting a walk visit; `info` is set for regular files listed in bulk.
private struct SearchChild {
    let name: String
    let url: URL
    let info: stat?
}

/// One `getattrlistbulk` record.
struct SearchBulkEntry {
    let name: String
    let objectType: UInt32
    let accessMask: UInt32
    let flags: UInt32
    let fileID: UInt64
    let device: dev_t
    let birth: timespec
    let size: Int64
    let modified: timespec
    /// The filesystem reported a per-entry error; callers must resolve this entry individually.
    let failed: Bool

    var isRegularFile: Bool { !failed && objectType == VREG.rawValue }
    var isDirectory: Bool { !failed && objectType == VDIR.rawValue }
    var isSymbolicLink: Bool { !failed && objectType == VLNK.rawValue }

    /// `lstat`/`stat`-equivalent metadata for a regular file (the two agree for non-links).
    var regularFileStat: stat {
        var info = stat()
        info.st_mode = mode_t(S_IFREG) | mode_t(truncatingIfNeeded: accessMask & 0o7777)
        info.st_flags = flags
        info.st_size = off_t(size)
        info.st_mtimespec = modified
        info.st_ino = fileID
        info.st_dev = device
        info.st_birthtimespec = birth
        return info
    }
}

enum SearchBulkDirectory {
    private static let bufferSize = 256 * 1024

    /// Lists `path` with `getattrlistbulk`. Throws on any failure so callers can fall back.
    static func entries(atPath path: String, includeIdentity: Bool = false) throws -> [SearchBulkEntry] {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }

        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = UInt32(ATTR_CMN_RETURNED_ATTRS) | UInt32(ATTR_CMN_NAME) | UInt32(ATTR_CMN_OBJTYPE) |
            UInt32(ATTR_CMN_MODTIME) | UInt32(ATTR_CMN_ACCESSMASK) | UInt32(ATTR_CMN_FLAGS) |
            UInt32(ATTR_CMN_FILEID) | UInt32(ATTR_CMN_ERROR)
        let identityMask = UInt32(ATTR_CMN_DEVID | ATTR_CMN_CRTIME | ATTR_CMN_FILEID)
        if includeIdentity { attributes.commonattr |= identityMask }
        attributes.fileattr = UInt32(ATTR_FILE_DATALENGTH)

        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 16)
        defer { buffer.deallocate() }
        var result: [SearchBulkEntry] = []
        while true {
            try Task.checkCancellation()
            let count = getattrlistbulk(fd, &attributes, buffer, bufferSize, 0)
            if count < 0 {
                if errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            if count == 0 { break }

            var cursor = buffer
            for _ in 0..<count {
                let recordLength = Int(cursor.loadUnaligned(as: UInt32.self))
                guard recordLength >= MemoryLayout<UInt32>.size + MemoryLayout<attribute_set_t>.size,
                      recordLength <= bufferSize else { throw POSIXError(.EIO) }
                let recordEnd = cursor.advanced(by: recordLength)
                var field = cursor.advanced(by: MemoryLayout<UInt32>.size)
                let returned = field.loadUnaligned(as: attribute_set_t.self)
                field = field.advanced(by: MemoryLayout<attribute_set_t>.size)

                var name: String?
                var objectType: UInt32 = 0
                var modified = timespec()
                var accessMask: UInt32 = 0
                var flags: UInt32 = 0
                var fileID: UInt64 = 0
                var device: dev_t = 0
                var birth = timespec()
                var entryError: Int32 = 0
                var size: Int64 = 0

                if returned.commonattr & UInt32(ATTR_CMN_NAME) != 0 {
                    let reference = field.loadUnaligned(as: attrreference_t.self)
                    let nameStart = field.advanced(by: Int(reference.attr_dataoffset))
                    let nameLength = Int(reference.attr_length)
                    guard nameLength > 0, nameStart >= field, nameStart.advanced(by: nameLength) <= recordEnd else {
                        throw POSIXError(.EIO)
                    }
                    let bytes = UnsafeBufferPointer(start: nameStart.assumingMemoryBound(to: UInt8.self), count: nameLength)
                    name = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
                    field = field.advanced(by: MemoryLayout<attrreference_t>.size)
                }
                if returned.commonattr & UInt32(ATTR_CMN_DEVID) != 0 {
                    device = field.loadUnaligned(as: dev_t.self)
                    field = field.advanced(by: MemoryLayout<dev_t>.size)
                }
                if returned.commonattr & UInt32(ATTR_CMN_OBJTYPE) != 0 {
                    objectType = field.loadUnaligned(as: fsobj_type_t.self)
                    field = field.advanced(by: MemoryLayout<fsobj_type_t>.size)
                }
                if returned.commonattr & UInt32(ATTR_CMN_CRTIME) != 0 {
                    birth = field.loadUnaligned(as: timespec.self)
                    field = field.advanced(by: MemoryLayout<timespec>.size)
                }
                if returned.commonattr & UInt32(ATTR_CMN_MODTIME) != 0 {
                    modified = field.loadUnaligned(as: timespec.self)
                    field = field.advanced(by: MemoryLayout<timespec>.size)
                }
                if returned.commonattr & UInt32(ATTR_CMN_ACCESSMASK) != 0 {
                    accessMask = field.loadUnaligned(as: UInt32.self)
                    field = field.advanced(by: MemoryLayout<UInt32>.size)
                }
                if returned.commonattr & UInt32(ATTR_CMN_FLAGS) != 0 {
                    flags = field.loadUnaligned(as: UInt32.self)
                    field = field.advanced(by: MemoryLayout<UInt32>.size)
                }
                if returned.commonattr & UInt32(ATTR_CMN_FILEID) != 0 {
                    fileID = field.loadUnaligned(as: UInt64.self)
                    field = field.advanced(by: MemoryLayout<UInt64>.size)
                }
                if returned.commonattr & UInt32(ATTR_CMN_ERROR) != 0 {
                    entryError = field.loadUnaligned(as: Int32.self)
                    field = field.advanced(by: MemoryLayout<Int32>.size)
                }
                let hasSize = returned.fileattr & UInt32(ATTR_FILE_DATALENGTH) != 0
                if hasSize {
                    size = field.loadUnaligned(as: Int64.self)
                }
                guard field <= recordEnd, let name else { throw POSIXError(.EIO) }
                let complete = returned.commonattr & UInt32(ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME | ATTR_CMN_ACCESSMASK | ATTR_CMN_FLAGS)
                    == UInt32(ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME | ATTR_CMN_ACCESSMASK | ATTR_CMN_FLAGS)
                let missingIdentity = includeIdentity && returned.commonattr & identityMask != identityMask
                let regularWithoutSize = objectType == VREG.rawValue && !hasSize
                result.append(SearchBulkEntry(
                    name: name, objectType: objectType, accessMask: accessMask, flags: flags, fileID: fileID,
                    device: device, birth: birth, size: size, modified: modified,
                    failed: entryError != 0 || !complete || regularWithoutSize || missingIdentity
                ))
                cursor = recordEnd
            }
        }
        return result
    }
}

/// Bounded fan-out for independent per-file work.
enum SearchParallel {
    static let width = max(1, min(ProcessInfo.processInfo.activeProcessorCount, 8))

    /// Maps `0..<count` on at most `width` threads, returning results in index order.
    static func map<T>(count: Int, _ transform: (Int) -> T) -> [T] {
        let workers = min(width, count)
        guard workers > 1 else { return (0..<count).map(transform) }
        let results = UnsafeMutableBufferPointer<T?>.allocate(capacity: count)
        results.initialize(repeating: nil)
        defer {
            _ = results.deinitialize()
            results.deallocate()
        }
        let lock = NSLock()
        var nextIndex = 0
        DispatchQueue.concurrentPerform(iterations: workers) { _ in
            while true {
                lock.lock()
                let index = nextIndex
                nextIndex += 1
                lock.unlock()
                guard index < count else { return }
                results[index] = transform(index)
            }
        }
        return results.map { $0! }
    }
}

enum SearchCancellation {
    /// Provides a cancellation check for the current task that is safe to call from worker threads
    /// for the duration of `body` (`Task.checkCancellation()` only sees the calling thread's task).
    static func withCheck<T>(_ body: (_ checkCancellation: () throws -> Void) throws -> T) rethrows -> T {
        try withUnsafeCurrentTask { task in
            try body {
                if task?.isCancelled == true { throw CancellationError() }
            }
        }
    }
}

/// Boyer–Moore–Horspool byte matcher with optional ASCII case folding.
struct SearchByteMatcher: Sendable {
    /// Needle bytes; lowercased when `foldsASCIICase`.
    let needle: [UInt8]
    let foldsASCIICase: Bool
    private let shifts: [Int]

    init(needle: [UInt8], foldASCIICase: Bool) {
        let folded = foldASCIICase ? needle.map(Self.fold) : needle
        self.needle = folded
        foldsASCIICase = foldASCIICase
        var shifts = [Int](repeating: folded.count, count: 256)
        for index in 0..<max(folded.count - 1, 0) {
            shifts[Int(folded[index])] = folded.count - 1 - index
        }
        if foldASCIICase {
            for byte in UInt8(ascii: "A")...UInt8(ascii: "Z") { shifts[Int(byte)] = shifts[Int(byte | 0x20)] }
        }
        self.shifts = shifts
    }

    @inline(__always)
    static func fold(_ byte: UInt8) -> UInt8 {
        byte &- 0x41 < 26 ? byte | 0x20 : byte
    }

    /// Start offset of the first match lying entirely within `base[from..<to]`.
    func firstMatch(in base: UnsafePointer<UInt8>, from: Int, to: Int) -> Int? {
        let length = needle.count
        guard length > 0, from >= 0, to - from >= length else { return nil }
        return needle.withUnsafeBufferPointer { pattern -> Int? in
            guard let patternBase = pattern.baseAddress else { return nil }
            if !foldsASCIICase {
                guard let found = memmem(base + from, to - from, patternBase, length) else { return nil }
                return base.distance(to: found.assumingMemoryBound(to: UInt8.self))
            }
            return shifts.withUnsafeBufferPointer { shift -> Int? in
                let last = length - 1
                let lastByte = pattern[last]
                var index = from
                while index + length <= to {
                    let byte = Self.fold(base[index + last])
                    if byte == lastByte {
                        var offset = last - 1
                        while offset >= 0 && Self.fold(base[index + offset]) == pattern[offset] { offset -= 1 }
                        if offset < 0 { return index }
                    }
                    index += shift[Int(byte)]
                }
                return nil
            }
        }
    }
}

enum SearchUTF8 {
    static func isASCII(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        guard let base = bytes.baseAddress else { return true }
        return validPrefixLength(base, count: bytes.count, final: true, asciiOnly: true) != nil
    }

    /// Length of the prefix made of complete, valid UTF-8 sequences. Returns `nil` on invalid input
    /// (or, when `final`, a truncated trailing sequence). A valid partial trailing sequence is left
    /// for the next call when `final` is false.
    static func validPrefixLength(_ bytes: UnsafePointer<UInt8>, count: Int, final: Bool, asciiOnly: Bool = false) -> Int? {
        let raw = UnsafeRawPointer(bytes)
        var index = 0
        while index < count {
            while index + 8 <= count && raw.loadUnaligned(fromByteOffset: index, as: UInt64.self) & 0x8080_8080_8080_8080 == 0 {
                index += 8
            }
            guard index < count else { break }
            let lead = bytes[index]
            if lead < 0x80 { index += 1; continue }
            if asciiOnly { return nil }
            var low: UInt8 = 0x80
            var high: UInt8 = 0xBF
            let continuation: Int
            switch lead {
            case 0xC2...0xDF: continuation = 1
            case 0xE0: continuation = 2; low = 0xA0
            case 0xE1...0xEC, 0xEE, 0xEF: continuation = 2
            case 0xED: continuation = 2; high = 0x9F
            case 0xF0: continuation = 3; low = 0x90
            case 0xF1...0xF3: continuation = 3
            case 0xF4: continuation = 3; high = 0x8F
            default: return nil
            }
            for offset in 1...continuation {
                guard index + offset < count else { return final ? nil : index }
                let byte = bytes[index + offset]
                if offset == 1 {
                    guard byte >= low && byte <= high else { return nil }
                } else {
                    guard byte & 0xC0 == 0x80 else { return nil }
                }
            }
            index += continuation + 1
        }
        return count
    }

    /// Decodes the validated scalar starting at `index`.
    static func scalar(at index: Int, in bytes: UnsafePointer<UInt8>, end: Int) -> (scalar: Unicode.Scalar, length: Int)? {
        guard index < end else { return nil }
        let lead = bytes[index]
        let length = lead < 0x80 ? 1 : (lead < 0xE0 ? 2 : (lead < 0xF0 ? 3 : 4))
        guard index + length <= end else { return nil }
        var value = length == 1 ? UInt32(lead) : UInt32(lead) & (0x7F >> UInt32(length))
        for offset in 1..<length { value = (value << 6) | UInt32(bytes[index + offset] & 0x3F) }
        return Unicode.Scalar(value).map { ($0, length) }
    }

    /// Decodes the validated scalar ending just before `index`.
    static func scalar(before index: Int, in bytes: UnsafePointer<UInt8>, start: Int) -> (scalar: Unicode.Scalar, length: Int)? {
        var lead = index - 1
        while lead > start && index - lead < 4 && bytes[lead] & 0xC0 == 0x80 { lead -= 1 }
        guard lead >= start, let decoded = scalar(at: lead, in: bytes, end: index), decoded.length == index - lead else { return nil }
        return decoded
    }

    /// True when `scalar` continues the preceding grapheme cluster instead of starting a new one.
    static func extendsGrapheme(_ scalar: Unicode.Scalar) -> Bool {
        guard scalar.value >= 0x300 else { return false }
        let properties = scalar.properties
        return properties.isGraphemeExtend || scalar.value == 0x200D || properties.generalCategory == .spacingMark
            || (0x1F3FB...0x1F3FF).contains(scalar.value)
    }

    static func isWord(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.value < 0x80 {
            let byte = UInt8(scalar.value)
            return byte == UInt8(ascii: "_") || (byte >= 0x30 && byte <= 0x39) || SearchByteMatcher.fold(byte) &- 0x61 < 26
        }
        return CharacterSet.alphanumerics.contains(scalar)
    }
}

/// Streaming raw-byte content scanner for ASCII-compatible encodings (UTF-8, ISO Latin 1, Windows-1252).
/// Matches are only accepted at grapheme-cluster boundaries so results agree with `String` searching.
struct SearchStreamScanner: Sendable {
    struct Outcome {
        var found = false
        var invalidEncoding = false
        var containsNUL = false
        var exceededLimit = false
    }

    private struct SingleByteTables: Sendable {
        let valid: [Bool]
        let word: [Bool]

        init(encoding: String.Encoding) {
            var valid = [Bool](repeating: true, count: 256)
            var word = [Bool](repeating: false, count: 256)
            for byte in 0..<256 {
                guard let decoded = String(data: Data([UInt8(byte)]), encoding: encoding) else {
                    valid[byte] = false
                    continue
                }
                word[byte] = decoded.unicodeScalars.contains(where: SearchUTF8.isWord)
            }
            self.valid = valid
            self.word = word
        }

        static let isoLatin1 = SingleByteTables(encoding: .isoLatin1)
        static let windows1252 = SingleByteTables(encoding: .windowsCP1252)
    }

    private static let chunkSize = 256 * 1024
    /// Bytes of context kept around undecided candidates (left word boundary / right grapheme lookahead).
    private static let contextMargin = 32

    let matcher: SearchByteMatcher
    private let singleByte: SingleByteTables?
    private let wholeWords: Bool
    private let needleStartsWithLF: Bool
    private let needleEndsWithCR: Bool
    private let needleEndsWithControl: Bool
    /// Mirrors `range(of:options:locale:)` with a locale (collation-based) instead of plain `range(of:)`.
    private let localeSemantics: Bool

    /// UTF-8 scanner for an ASCII query, matching like `range(of:options:locale:)` with a fixed locale.
    init(localeAwareUTF8Matcher matcher: SearchByteMatcher) {
        self.init(matcher: matcher, singleByte: nil, wholeWords: false, localeSemantics: true)
    }

    /// Fast scanner for plain-text content criteria, or `nil` when `String` searching is required
    /// (regular expressions, UTF-16, or queries whose matching depends on Unicode case folding).
    init?(contentCriteria criteria: SearchContentCriteria) {
        guard !criteria.isRegularExpression, !criteria.text.isEmpty else { return nil }
        let isASCII = criteria.text.utf8.allSatisfy { $0 < 0x80 }
        let tables: SingleByteTables?
        switch criteria.encoding {
        case .utf8: tables = nil
        case .isoLatin1: tables = .isoLatin1
        case .windows1252: tables = .windows1252
        case .utf16LittleEndian, .utf16BigEndian: return nil
        }
        let needle: [UInt8]
        if isASCII {
            needle = Array(criteria.text.utf8)
        } else {
            // Single-byte encodings have no combining sequences, so a case-sensitive byte match is exact.
            guard criteria.caseSensitive, tables != nil,
                  let data = criteria.text.data(using: criteria.encoding.stringEncoding, allowLossyConversion: false),
                  String(data: data, encoding: criteria.encoding.stringEncoding) == criteria.text else { return nil }
            needle = [UInt8](data)
        }
        self.init(
            matcher: SearchByteMatcher(needle: needle, foldASCIICase: !criteria.caseSensitive && isASCII),
            singleByte: tables,
            wholeWords: criteria.wholeWords,
            localeSemantics: false
        )
    }

    private init(matcher: SearchByteMatcher, singleByte: SingleByteTables?, wholeWords: Bool, localeSemantics: Bool) {
        self.matcher = matcher
        self.singleByte = singleByte
        self.wholeWords = wholeWords
        self.localeSemantics = localeSemantics
        needleStartsWithLF = matcher.needle.first == 0x0A
        needleEndsWithCR = matcher.needle.last == 0x0D
        needleEndsWithControl = matcher.needle.last.map { $0 < 0x20 || $0 == 0x7F } ?? false
    }

    /// Whether `scalar` right after a candidate glues onto its last character, so `String` search
    /// would not report a match there (checked empirically against Foundation).
    private func blocksMatch(_ scalar: Unicode.Scalar) -> Bool {
        guard SearchUTF8.extendsGrapheme(scalar) else { return false }
        if localeSemantics {
            return scalar.value != 0x200D && scalar.properties.generalCategory != .spacingMark
        }
        return !needleEndsWithControl
    }

    /// Streams `descriptor` through one reusable buffer. Stops at the first match when `stopOnMatch`,
    /// at invalid encoding, at a NUL byte when `detectNUL`, or once `byteLimit` bytes have been read.
    func scan(
        descriptor: Int32,
        byteLimit: Int64? = nil,
        stopOnMatch: Bool,
        detectNUL: Bool = false,
        checkCancellation: () throws -> Void
    ) throws -> Outcome {
        let needleLength = matcher.needle.count
        let capacity = Self.chunkSize + needleLength + 2 * Self.contextMargin + 8
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        defer { buffer.deallocate() }
        var outcome = Outcome()
        var filled = 0
        var validated = 0
        var searchFrom = 0
        var total: Int64 = 0

        while true {
            try checkCancellation()
            var want = capacity - filled
            if let byteLimit {
                if total >= byteLimit {
                    outcome.exceededLimit = true
                    return outcome
                }
                want = Int(min(Int64(want), byteLimit - total))
            }
            let count = read(descriptor, buffer + filled, want)
            if count < 0 {
                if errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            let isFinal = count == 0
            total += Int64(count)
            if detectNUL && count > 0 && memchr(buffer + filled, 0, count) != nil {
                outcome.containsNUL = true
                return outcome
            }
            filled += count

            if let singleByte {
                for index in validated..<filled where !singleByte.valid[Int(buffer[index])] {
                    outcome.invalidEncoding = true
                    return outcome
                }
                validated = filled
            } else {
                guard let length = SearchUTF8.validPrefixLength(buffer + validated, count: filled - validated, final: isFinal) else {
                    outcome.invalidEncoding = true
                    return outcome
                }
                validated += length
            }

            if !outcome.found {
                // Candidates starting after `decidableLimit` lack right-hand context until the next read.
                let decidableLimit = isFinal ? Int.max : validated - needleLength - Self.contextMargin
                var position = searchFrom
                var deferred: Int?
                while let start = matcher.firstMatch(in: buffer, from: position, to: validated) {
                    if start > decidableLimit {
                        deferred = start
                        break
                    }
                    if accepts(buffer, start: start, end: start + needleLength, limit: validated) {
                        outcome.found = true
                        break
                    }
                    position = start + 1
                }
                if outcome.found {
                    if stopOnMatch { return outcome }
                } else {
                    searchFrom = deferred ?? max(position, validated - needleLength + 1)
                }
            }
            if isFinal { return outcome }

            let keepFrom = outcome.found ? validated : min(validated, max(0, searchFrom - Self.contextMargin))
            if keepFrom > 0 {
                filled -= keepFrom
                if filled > 0 { memmove(buffer, buffer + keepFrom, filled) }
                validated -= keepFrom
                searchFrom = max(0, searchFrom - keepFrom)
            }
        }
    }

    private func accepts(_ bytes: UnsafePointer<UInt8>, start: Int, end: Int, limit: Int) -> Bool {
        // Plain String search treats "\r\n" as one composed sequence and never splits it.
        if !localeSemantics {
            if needleEndsWithCR && end < limit && bytes[end] == 0x0A { return false }
            if needleStartsWithLF && start > 0 && bytes[start - 1] == 0x0D { return false }
        }
        if let singleByte {
            guard wholeWords else { return true }
            if start > 0 && singleByte.word[Int(bytes[start - 1])] { return false }
            if end < limit && singleByte.word[Int(bytes[end])] { return false }
            return true
        }
        let next = SearchUTF8.scalar(at: end, in: bytes, end: limit)
        if let next, blocksMatch(next.scalar) { return false }
        guard wholeWords else { return true }
        // Previous character: trailing extenders plus their base scalar.
        var index = start
        while index > 0, let previous = SearchUTF8.scalar(before: index, in: bytes, start: 0) {
            if SearchUTF8.isWord(previous.scalar) { return false }
            guard SearchUTF8.extendsGrapheme(previous.scalar) else { break }
            index -= previous.length
        }
        // Next character: base scalar plus following extenders.
        if let next {
            if SearchUTF8.isWord(next.scalar) { return false }
            var index = end + next.length
            while let following = SearchUTF8.scalar(at: index, in: bytes, end: limit), SearchUTF8.extendsGrapheme(following.scalar) {
                if SearchUTF8.isWord(following.scalar) { return false }
                index += following.length
            }
        }
        return true
    }
}
