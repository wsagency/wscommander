import Foundation

public struct DirectorySearchRequest: Sendable, Equatable {
    public let root: URL
    public let query: String
    public let includeContents: Bool

    public init(root: URL, query: String, includeContents: Bool) {
        self.root = root.standardizedFileURL
        self.query = query
        self.includeContents = includeContents
    }
}

public enum DirectorySearchMatch: String, Hashable, Sendable {
    case name
    case content
}

public struct DirectorySearchResult: Identifiable, Equatable, Sendable {
    public let url: URL
    public let matches: Set<DirectorySearchMatch>
    public var id: URL { url }

    public init(url: URL, matches: Set<DirectorySearchMatch>) {
        self.url = url
        self.matches = matches
    }
}

public struct DirectorySearchIssue: Equatable, Sendable {
    public let url: URL
    public let message: String

    public init(url: URL, message: String) {
        self.url = url
        self.message = message
    }
}

public struct DirectorySearchProgress: Equatable, Sendable {
    public let visitedEntries: Int
    public let matchCount: Int

    public init(visitedEntries: Int, matchCount: Int) {
        self.visitedEntries = visitedEntries
        self.matchCount = matchCount
    }
}

public struct DirectorySearchReport: Equatable, Sendable {
    public let results: [DirectorySearchResult]
    public let issues: [DirectorySearchIssue]
    public let visitedEntries: Int
    public let skippedBinaryFiles: Int
    public let skippedLargeFiles: Int

    public init(results: [DirectorySearchResult], issues: [DirectorySearchIssue], visitedEntries: Int, skippedBinaryFiles: Int, skippedLargeFiles: Int) {
        self.results = results
        self.issues = issues
        self.visitedEntries = visitedEntries
        self.skippedBinaryFiles = skippedBinaryFiles
        self.skippedLargeFiles = skippedLargeFiles
    }
}

public enum DirectorySearchError: Error, Equatable, LocalizedError {
    case notAFileURL
    case emptyQuery

    public var errorDescription: String? {
        switch self {
        case .notAFileURL: return String(localized: "Search requires a local filesystem directory.", bundle: .main, comment: "Search validation error for an unsupported search root.")
        case .emptyQuery: return String(localized: "Enter a search term.", bundle: .main, comment: "Search validation error for an empty query.")
        }
    }
}

public protocol DirectorySearching: Sendable {
    func search(
        _ request: DirectorySearchRequest,
        progress: @escaping @Sendable (DirectorySearchProgress) -> Void
    ) async throws -> DirectorySearchReport
}

public struct LocalDirectorySearcher: DirectorySearching {
    public static let defaultMaximumTextFileSize: Int64 = 1_048_576
    private let maximumTextFileSize: Int64

    public init(maximumTextFileSize: Int64 = LocalDirectorySearcher.defaultMaximumTextFileSize) {
        self.maximumTextFileSize = max(maximumTextFileSize, 0)
    }

    public func search(
        _ request: DirectorySearchRequest,
        progress: @escaping @Sendable (DirectorySearchProgress) -> Void = { _ in }
    ) async throws -> DirectorySearchReport {
        guard request.root.isFileURL else { throw DirectorySearchError.notAFileURL }
        guard !request.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw DirectorySearchError.emptyQuery }
        let worker = Task.detached(priority: .userInitiated) {
            try Self.perform(request, maximumTextFileSize: maximumTextFileSize, progress: progress)
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private enum ChildKind {
        /// Listed without metadata; resolve through `URLResourceValues` like the FileManager fallback.
        case unresolved
        case directory
        case regular(size: Int64)
        case symbolicLink
        case special
    }

    private struct Child {
        let url: URL
        let name: String
        let kind: ChildKind
    }

    private enum ContentOutcome {
        case match, noMatch, binary, tooLarge
    }

    private static func perform(
        _ request: DirectorySearchRequest,
        maximumTextFileSize: Int64,
        progress: @escaping @Sendable (DirectorySearchProgress) -> Void
    ) throws -> DirectorySearchReport {
        var matches: [URL: Set<DirectorySearchMatch>] = [:]
        var issues: [DirectorySearchIssue] = []
        var visitedEntries = 0
        var skippedBinaryFiles = 0
        var skippedLargeFiles = 0
        let query = request.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let locale = Locale(identifier: "en_US_POSIX")
        let asciiMatcher = query.utf8.allSatisfy { $0 < 0x80 }
            ? SearchByteMatcher(needle: Array(query.utf8), foldASCIICase: true)
            : nil
        let contentScanner = asciiMatcher.map { SearchStreamScanner(localeAwareUTF8Matcher: $0) }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        let fileManager = FileManager.default
        let batchSize = SearchParallel.width * 4

        func nameMatches(_ name: String) -> Bool {
            if let asciiMatcher {
                var name = name
                let asciiResult: Bool? = name.withUTF8 { bytes in
                    guard let base = bytes.baseAddress, SearchUTF8.isASCII(bytes) else { return nil }
                    return asciiMatcher.firstMatch(in: base, from: 0, to: bytes.count) != nil
                }
                if let asciiResult { return asciiResult }
            }
            return name.range(of: query, options: [.caseInsensitive], locale: locale) != nil
        }

        func listChildren(of directory: URL) throws -> [Child] {
            do {
                return try SearchBulkDirectory.entries(atPath: directory.path).map { entry in
                    let kind: ChildKind
                    if entry.failed { kind = .unresolved }
                    else if entry.isSymbolicLink { kind = .symbolicLink }
                    else if entry.isDirectory { kind = .directory }
                    else if entry.isRegularFile { kind = .regular(size: entry.size) }
                    else { kind = .special }
                    let isDirectory: Bool
                    switch kind {
                    case .directory: isDirectory = true
                    case .unresolved, .symbolicLink:
                        return Child(url: directory.appendingPathComponent(entry.name), name: entry.name, kind: kind)
                    default: isDirectory = false
                    }
                    return Child(url: directory.appendingPathComponent(entry.name, isDirectory: isDirectory), name: entry.name, kind: kind)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Re-list through FileManager: either it succeeds or it reports the same error as before.
                return try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: [])
                    .map { Child(url: $0, name: $0.lastPathComponent, kind: .unresolved) }
            }
        }

        func precomputeContent(_ batch: ArraySlice<Child>) -> [Result<ContentOutcome, Error>?] {
            var results = [Result<ContentOutcome, Error>?](repeating: nil, count: batch.count)
            guard request.includeContents, SearchParallel.width > 1 else { return results }
            let candidates: [(offset: Int, url: URL)] = batch.enumerated().compactMap { offset, child in
                guard case .regular(let size) = child.kind, size <= maximumTextFileSize else { return nil }
                return (offset, child.url)
            }
            guard candidates.count > 1 else { return results }
            let computed = SearchCancellation.withCheck { checkCancellation in
                SearchParallel.map(count: candidates.count) { index in
                    Result {
                        try scanContent(candidates[index].url, query: query, locale: locale, scanner: contentScanner,
                                        maximumTextFileSize: maximumTextFileSize, checkCancellation: checkCancellation)
                    }
                }
            }
            for (candidate, result) in zip(candidates, computed) { results[candidate.offset] = result }
            return results
        }

        func visit(_ directory: URL) throws {
            try Task.checkCancellation()
            var children: [Child]
            do {
                children = try listChildren(of: directory)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                issues.append(DirectorySearchIssue(url: directory, message: error.localizedDescription))
                return
            }
            children.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

            var batchStart = 0
            while batchStart < children.count {
                let batchEnd = min(children.count, batchStart + batchSize)
                let precomputed = precomputeContent(children[batchStart..<batchEnd])
                for index in batchStart..<batchEnd {
                    let child = children[index].url
                    try Task.checkCancellation()
                    var kind = children[index].kind
                    if case .unresolved = kind {
                        let values: URLResourceValues
                        do { values = try child.resourceValues(forKeys: keys) }
                        catch {
                            issues.append(DirectorySearchIssue(url: child, message: error.localizedDescription))
                            continue
                        }
                        if values.isSymbolicLink == true { kind = .symbolicLink }
                        else if values.isDirectory == true { kind = .directory }
                    }
                    if case .symbolicLink = kind { continue }
                    visitedEntries += 1
                    if nameMatches(children[index].name) {
                        matches[child.standardizedFileURL, default: []].insert(.name)
                    }

                    if case .directory = kind {
                        try visit(child)
                    } else if request.includeContents {
                        do {
                            let fileSize: Int64?
                            switch kind {
                            case .regular(let size):
                                fileSize = size
                            case .special:
                                continue
                            default:
                                let attributes = try fileManager.attributesOfItem(atPath: child.path)
                                guard attributes[.type] as? FileAttributeType == .typeRegular else { continue }
                                fileSize = (attributes[.size] as? NSNumber)?.int64Value
                            }
                            if let fileSize, fileSize > maximumTextFileSize {
                                skippedLargeFiles += 1
                            } else {
                                let outcome = try precomputed[index - batchStart]?.get()
                                    ?? scanContent(child, query: query, locale: locale, scanner: contentScanner,
                                                   maximumTextFileSize: maximumTextFileSize,
                                                   checkCancellation: { try Task.checkCancellation() })
                                switch outcome {
                                case .tooLarge: skippedLargeFiles += 1
                                case .binary: skippedBinaryFiles += 1
                                case .match: matches[child.standardizedFileURL, default: []].insert(.content)
                                case .noMatch: break
                                }
                            }
                        } catch {
                            issues.append(DirectorySearchIssue(url: child, message: error.localizedDescription))
                        }
                    }
                    progress(DirectorySearchProgress(visitedEntries: visitedEntries, matchCount: matches.count))
                }
                batchStart = batchEnd
            }
        }

        try Task.checkCancellation()
        try visit(request.root)
        try Task.checkCancellation()
        let results = matches.map { DirectorySearchResult(url: $0.key, matches: $0.value) }
            .sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
        progress(DirectorySearchProgress(visitedEntries: visitedEntries, matchCount: results.count))
        return DirectorySearchReport(
            results: results,
            issues: issues,
            visitedEntries: visitedEntries,
            skippedBinaryFiles: skippedBinaryFiles,
            skippedLargeFiles: skippedLargeFiles
        )
    }

    /// Reads at most `maximumTextFileSize + 1` bytes, classifying the file as large, binary (NUL byte
    /// or invalid UTF-8), or text that does or does not contain `query` case-insensitively.
    private static func scanContent(
        _ url: URL,
        query: String,
        locale: Locale,
        scanner: SearchStreamScanner?,
        maximumTextFileSize: Int64,
        checkCancellation: () throws -> Void
    ) throws -> ContentOutcome {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else {
            let code = errno
            // Surface the same Foundation error the FileHandle-based reader reported.
            let handle = try FileHandle(forReadingFrom: url)
            try? handle.close()
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        defer { close(descriptor) }
        let byteLimit = min(maximumTextFileSize, Int64(Int.max - 1)) + 1

        if let scanner {
            let outcome = try scanner.scan(descriptor: descriptor, byteLimit: byteLimit, stopOnMatch: false,
                                           detectNUL: true, checkCancellation: checkCancellation)
            if outcome.exceededLimit { return .tooLarge }
            if outcome.containsNUL || outcome.invalidEncoding {
                var info = stat()
                if fstat(descriptor, &info) == 0 && Int64(info.st_size) > maximumTextFileSize { return .tooLarge }
                return .binary
            }
            return outcome.found ? .match : .noMatch
        }

        // Non-ASCII queries need full Unicode case folding, so decode the (bounded) file as a String.
        var data = Data()
        let chunkSize = 256 * 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { buffer.deallocate() }
        while Int64(data.count) < byteLimit {
            try checkCancellation()
            let count = read(descriptor, buffer, Int(min(Int64(chunkSize), byteLimit - Int64(data.count))))
            if count < 0 {
                if errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            if count == 0 { break }
            data.append(buffer, count: count)
        }
        if Int64(data.count) > maximumTextFileSize { return .tooLarge }
        if data.contains(0) { return .binary }
        guard let text = String(data: data, encoding: .utf8) else { return .binary }
        return text.range(of: query, options: [.caseInsensitive], locale: locale) != nil ? .match : .noMatch
    }
}
