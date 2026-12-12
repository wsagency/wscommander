import Darwin
import Foundation

/// Errors raised while building a recursive branch listing.
public enum BranchListingError: Error, LocalizedError, Sendable {
    case rootIsNotDirectory(String)
    case invalidEntryLimit
    case invalidBatchSize

    public var errorDescription: String? {
        switch self {
        case .rootIsNotDirectory(let path):
            return String(localized: "The branch listing root is not a regular directory: \(path)", bundle: .main, comment: "Branch listing error when the root is not a regular directory.")
        case .invalidEntryLimit:
            return String(localized: "The branch listing entry limit must be greater than zero.", bundle: .main, comment: "Branch listing error for a nonpositive entry limit.")
        case .invalidBatchSize:
            return String(localized: "The branch listing batch size must be greater than zero.", bundle: .main, comment: "Branch listing error for a nonpositive batch size.")
        }
    }
}

/// A branch-view record with the fields used by `FileEntry` plus a root-relative path.
public struct BranchFileEntry: Equatable, Sendable, Identifiable {
    public let url: URL
    public let name: String
    public let isDirectory: Bool
    public let size: Int64
    public let modifiedAt: Date?
    public let relativePath: String
    public let localIdentity: LocalListingIdentity?

    public var id: String { url.path }

    public init(
        url: URL,
        name: String,
        isDirectory: Bool,
        size: Int64,
        modifiedAt: Date?,
        relativePath: String,
        localIdentity: LocalListingIdentity? = nil
    ) {
        self.url = url
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.modifiedAt = modifiedAt
        self.relativePath = relativePath
        self.localIdentity = localIdentity
    }
}

/// A branch listing and any subdirectories that could not be read.
public struct BranchListingResult: Equatable, Sendable {
    public let entries: [BranchFileEntry]
    public let truncated: Bool
    public let inaccessibleDirectories: [URL]

    public init(entries: [BranchFileEntry], truncated: Bool, inaccessibleDirectories: [URL]) {
        self.entries = entries
        self.truncated = truncated
        self.inaccessibleDirectories = inaccessibleDirectories
    }
}

/// Summary returned by a streaming traversal that does not retain all discovered entries.
public struct BranchListingSummary: Equatable, Sendable {
    public let entryCount: Int
    public let truncated: Bool
    public let inaccessibleDirectories: [URL]

    public init(entryCount: Int, truncated: Bool, inaccessibleDirectories: [URL]) {
        self.entryCount = entryCount
        self.truncated = truncated
        self.inaccessibleDirectories = inaccessibleDirectories
    }
}

private struct BranchListingTraversalResult {
    let entries: [BranchFileEntry]
    let summary: BranchListingSummary
}

/// Builds a flat, cancellable recursive listing without following symbolic links.
public struct BranchListing {
    /// Progress receives newly discovered batches while the returned result accumulates all entries.
    public typealias Progress = ([BranchFileEntry]) -> Void

    /// Lists files below `root`, optionally including directory records.
    /// Subdirectory read errors are reported and do not abort the remaining traversal.
    /// Once the next eligible record exceeds `maxEntries`, traversal stops immediately and `truncated` is set.
    public static func list(
        root: URL,
        includeDirectories: Bool = false,
        maxEntries: Int = 100_000,
        batchSize: Int = 128,
        progress: Progress? = nil
    ) throws -> BranchListingResult {
        guard maxEntries > 0 else { throw BranchListingError.invalidEntryLimit }
        guard batchSize > 0 else { throw BranchListingError.invalidBatchSize }

        var rootInfo = stat()
        guard lstat(root.path, &rootInfo) == 0,
              (rootInfo.st_mode & S_IFMT) == S_IFDIR else {
            throw BranchListingError.rootIsNotDirectory(root.path)
        }

        let standardizedRoot = root.standardizedFileURL
        var entries: [BranchFileEntry] = []
        var pendingBatch: [BranchFileEntry] = []
        var inaccessibleDirectories: [URL] = []
        var truncated = false

        func addEntry(_ entry: BranchFileEntry) {
            entries.append(entry)
            pendingBatch.append(entry)
            if pendingBatch.count >= batchSize {
                progress?(pendingBatch)
                pendingBatch.removeAll(keepingCapacity: true)
            }
        }

        func visit(_ directory: URL, relativeDirectory: String, isRoot: Bool = false) throws {
            try Task.checkCancellation()
            let children: [URL]
            do {
                let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
                children = names.map { directory.appendingPathComponent($0) }
            } catch {
                if isRoot { throw error }
                inaccessibleDirectories.append(directory)
                return
            }

            for child in children {
                try Task.checkCancellation()
                var info = stat()
                guard lstat(child.path, &info) == 0 else { continue }
                let type = info.st_mode & S_IFMT
                if type == S_IFLNK { continue }
                guard type == S_IFDIR || type == S_IFREG else { continue }

                let name = child.lastPathComponent
                let relativePath = relativeDirectory.isEmpty ? name : relativeDirectory + "/" + name
                let isDirectory = type == S_IFDIR
                if !isDirectory || includeDirectories {
                    guard entries.count < maxEntries else {
                        truncated = true
                        return
                    }
                    let timestamp = TimeInterval(info.st_mtimespec.tv_sec) +
                        TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000
                    let modifiedAt = Date(timeIntervalSince1970: timestamp)
                    let entry = BranchFileEntry(
                        url: child,
                        name: name,
                        isDirectory: isDirectory,
                        size: Int64(info.st_size),
                        modifiedAt: modifiedAt,
                        relativePath: relativePath,
                        localIdentity: LocalListingIdentity(info)
                    )
                    addEntry(entry)
                }

                if isDirectory {
                    try visit(child, relativeDirectory: relativePath)
                    if truncated { return }
                }
            }
        }

        try visit(standardizedRoot, relativeDirectory: "", isRoot: true)
        if !pendingBatch.isEmpty { progress?(pendingBatch) }
        return BranchListingResult(
            entries: entries,
            truncated: truncated,
            inaccessibleDirectories: inaccessibleDirectories
        )
    }
}
