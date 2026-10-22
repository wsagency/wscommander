import CryptoKit
import Darwin
import Foundation

/// Progress notification emitted as candidate files are discovered.
public struct DuplicateFinderProgress: Sendable, Equatable {
    public let scannedFiles: Int
    public let currentURL: URL

    public init(scannedFiles: Int, currentURL: URL) {
        self.scannedFiles = scannedFiles
        self.currentURL = currentURL
    }
}

/// Options controlling which duplicate files are considered equivalent.
public struct DuplicateFinderOptions: Sendable, Equatable {
    public var requireSameName: Bool
    public var includeEmptyFiles: Bool

    public init(requireSameName: Bool = false, includeEmptyFiles: Bool = false) {
        self.requireSameName = requireSameName
        self.includeEmptyFiles = includeEmptyFiles
    }
}

/// A candidate file in a duplicate group.
public struct DuplicateFile: Sendable, Equatable, Identifiable {
    public let url: URL
    public let name: String
    public let size: UInt64
    public let sha256: String

    public var id: String { url.path }

    public init(url: URL, name: String, size: UInt64, sha256: String) {
        self.url = url
        self.name = name
        self.size = size
        self.sha256 = sha256
    }
}

/// A set of content-identical files and the storage duplicated beyond one copy.
public struct DuplicateGroup: Sendable, Equatable, Identifiable {
    public let files: [DuplicateFile]
    public let wastedBytes: UInt64

    public var id: String { files.map(\.url.path).joined(separator: "\n") }

    public init(files: [DuplicateFile], wastedBytes: UInt64) {
        self.files = files
        self.wastedBytes = wastedBytes
    }
}

/// Results of a duplicate search, including directories that could not be read.
public struct DuplicateFinderResult: Sendable, Equatable {
    public let groups: [DuplicateGroup]
    public let inaccessibleDirectories: [URL]
    public let scannedFiles: Int

    public init(groups: [DuplicateGroup], inaccessibleDirectories: [URL], scannedFiles: Int) {
        self.groups = groups
        self.inaccessibleDirectories = inaccessibleDirectories
        self.scannedFiles = scannedFiles
    }
}

/// Recursively finds duplicate regular files without following symbolic links.
public enum DuplicateFinder {
    private static let prefixByteCount = 4 * 1024
    private static let bufferSize = 64 * 1024

    /// Searches one or more roots, grouping candidates by size, prefix hash, and full SHA-256.
    public static func find(
        in roots: [URL],
        options: DuplicateFinderOptions = DuplicateFinderOptions(),
        progress: (@Sendable (DuplicateFinderProgress) -> Void)? = nil
    ) throws -> DuplicateFinderResult {
        guard !roots.isEmpty else { throw DuplicateFinderError.noRoots }
        var candidates: [Candidate] = []
        var inaccessibleDirectories: [URL] = []
        var visitedDirectories: Set<String> = []
        var visitedFiles: Set<String> = []
        var scannedFiles = 0

        func visit(_ url: URL) throws {
            try Task.checkCancellation()
            var info = stat()
            guard lstat(url.path, &info) == 0 else { return }
            let type = info.st_mode & S_IFMT
            guard type != S_IFLNK else { return }

            if type == S_IFDIR {
                let path = url.standardizedFileURL.path
                guard visitedDirectories.insert(path).inserted else { return }
                let names: [String]
                do {
                    names = try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
                } catch {
                    inaccessibleDirectories.append(url)
                    return
                }
                for name in names {
                    try visit(url.appendingPathComponent(name))
                }
                return
            }
            guard type == S_IFREG else { return }

            let path = url.standardizedFileURL.path
            guard visitedFiles.insert(path).inserted else { return }
            scannedFiles += 1
            progress?(DuplicateFinderProgress(scannedFiles: scannedFiles, currentURL: url))
            let size = UInt64(info.st_size)
            guard options.includeEmptyFiles || size > 0 else { return }
            candidates.append(Candidate(url: url, name: url.lastPathComponent, size: size))
        }

        for root in roots { try visit(root) }

        let bySize = Dictionary(grouping: candidates, by: \.size)
        var groups: [DuplicateGroup] = []
        for (size, sameSizeFiles) in bySize where sameSizeFiles.count > 1 {
            try Task.checkCancellation()
            var byPrefix: [String: [Candidate]] = [:]
            for candidate in sameSizeFiles {
                try Task.checkCancellation()
                let prefix = try prefixHash(candidate.url)
                byPrefix[prefix, default: []].append(candidate)
            }

            for possibleDuplicates in byPrefix.values where possibleDuplicates.count > 1 {
                try Task.checkCancellation()
                var byFullHash: [String: [Candidate]] = [:]
                for candidate in possibleDuplicates {
                    let digest = try FileChecksums.digest(candidate.url, algorithm: .sha256)
                    byFullHash[digest, default: []].append(candidate)
                }
                for (digest, equalContent) in byFullHash where equalContent.count > 1 {
                    let nameGroups: [[Candidate]]
                    if options.requireSameName {
                        nameGroups = Array(Dictionary(grouping: equalContent, by: \.name).values)
                    } else {
                        nameGroups = [equalContent]
                    }
                    for nameGroup in nameGroups where nameGroup.count > 1 {
                        let files = nameGroup
                            .map { DuplicateFile(url: $0.url, name: $0.name, size: size, sha256: digest) }
                            .sorted { $0.url.path < $1.url.path }
                        groups.append(DuplicateGroup(
                            files: files,
                            wastedBytes: size * UInt64(files.count - 1)
                        ))
                    }
                }
            }
        }

        groups.sort {
            if $0.wastedBytes != $1.wastedBytes { return $0.wastedBytes > $1.wastedBytes }
            return $0.files[0].url.path < $1.files[0].url.path
        }
        return DuplicateFinderResult(
            groups: groups,
            inaccessibleDirectories: inaccessibleDirectories,
            scannedFiles: scannedFiles
        )
    }

    private static func prefixHash(_ url: URL) throws -> String {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw CorePOSIXError(errno) }
        defer { _ = close(descriptor) }

        let buffer = UnsafeMutableRawPointer.allocate(byteCount: prefixByteCount, alignment: 1)
        defer { buffer.deallocate() }
        var hasher = SHA256()
        var consumed = 0
        while consumed < prefixByteCount {
            try Task.checkCancellation()
            let count = read(descriptor, buffer.advanced(by: consumed), prefixByteCount - consumed)
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                throw CorePOSIXError(errno)
            }
            buffer.withMemoryRebound(to: UInt8.self, capacity: count) { bytes in
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: bytes, count: count))
            }
            consumed += count
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Errors raised when a duplicate search request cannot be started.
public enum DuplicateFinderError: Error, LocalizedError, Sendable {
    case noRoots

    public var errorDescription: String? {
        switch self {
        case .noRoots: return String(localized: "At least one duplicate-search root is required.", bundle: .main, comment: "Duplicate search error for a request with no roots.")
        }
    }
}

private struct Candidate {
    let url: URL
    let name: String
    let size: UInt64
}

