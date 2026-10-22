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
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        let fileManager = FileManager.default

        func visit(_ directory: URL) throws {
            try Task.checkCancellation()
            let children: [URL]
            do {
                children = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: [])
                    .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            } catch {
                issues.append(DirectorySearchIssue(url: directory, message: error.localizedDescription))
                return
            }

            for child in children {
                try Task.checkCancellation()
                let values: URLResourceValues
                do { values = try child.resourceValues(forKeys: keys) }
                catch {
                    issues.append(DirectorySearchIssue(url: child, message: error.localizedDescription))
                    continue
                }
                guard values.isSymbolicLink != true else { continue }
                visitedEntries += 1
                var matchedBy: Set<DirectorySearchMatch> = []
                if child.lastPathComponent.range(of: query, options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX")) != nil {
                    matchedBy.insert(.name)
                }
                if !matchedBy.isEmpty { matches[child.standardizedFileURL, default: []].formUnion(matchedBy) }

                if values.isDirectory == true {
                    try visit(child)
                } else if request.includeContents {
                    do {
                        let attributes = try fileManager.attributesOfItem(atPath: child.path)
                        guard attributes[.type] as? FileAttributeType == .typeRegular else { continue }
                        let fileSize = (attributes[.size] as? NSNumber)?.int64Value
                        if let fileSize, fileSize > maximumTextFileSize {
                            skippedLargeFiles += 1
                        } else {
                            let handle = try FileHandle(forReadingFrom: child)
                            let data: Data
                            do {
                                let limit = Int(min(maximumTextFileSize, Int64(Int.max - 1))) + 1
                                data = try handle.read(upToCount: limit) ?? Data()
                                try handle.close()
                            } catch {
                                try? handle.close()
                                throw error
                            }
                            if Int64(data.count) > maximumTextFileSize {
                                skippedLargeFiles += 1
                            } else if data.contains(0) {
                                skippedBinaryFiles += 1
                            } else if let text = String(data: data, encoding: .utf8) {
                                if text.range(of: query, options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX")) != nil {
                                    matches[child.standardizedFileURL, default: []].insert(.content)
                                }
                            } else {
                                skippedBinaryFiles += 1
                            }
                        }
                    } catch {
                        issues.append(DirectorySearchIssue(url: child, message: error.localizedDescription))
                    }
                }
                progress(DirectorySearchProgress(visitedEntries: visitedEntries, matchCount: matches.count))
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
}
