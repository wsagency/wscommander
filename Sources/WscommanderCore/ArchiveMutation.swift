import Darwin
import Foundation

struct ArchiveAddition: Sendable {
    let source: URL
    let path: String
    let includeSubdirectories: Bool
    let excludedPaths: Set<String>
}

struct ArchiveMutationPlan: Sendable {
    var additions: [ArchiveAddition] = []
    var removals: Set<String> = []
    var renames: [String: String] = [:]
    var directories: Set<String> = []
}

enum ArchiveMutationPaths {
    static func renamed(_ path: String, by renames: [String: String]) -> String {
        for (oldPath, newPath) in renames.sorted(by: { $0.key.count > $1.key.count }) {
            let old = oldPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let new = newPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let candidate = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if candidate == old { return new + (path.hasSuffix("/") ? "/" : "") }
            if candidate.hasPrefix(old + "/") { return new + String(candidate.dropFirst(old.count)) }
        }
        return path
    }

    static func isRemoved(_ path: String, paths: Set<String>) -> Bool {
        let candidate = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return paths.contains { removed in
            let base = removed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return candidate == base || candidate.hasPrefix(base + "/")
        }
    }

    static func addedPath(_ entryPath: String, source: URL, destination: String) -> String {
        let sourceName = source.lastPathComponent
        if entryPath.hasPrefix(sourceName + "/") {
            return destination + "/" + String(entryPath.dropFirst(sourceName.count + 1))
        }
        return destination
    }
    static func localURL(root: URL, relativePath: String, createParents: Bool) throws -> URL {
        let normalized = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let components = normalized.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !normalized.isEmpty, !relativePath.hasPrefix("/"), !relativePath.contains("\\"),
              !relativePath.contains("\0"), !components.contains(".."),
              !components.contains(".") else {
            throw TarArchiveError.unsafePath(relativePath)
        }
        var parent = root
        for component in components.dropLast() {
            parent.appendPathComponent(component, isDirectory: true)
            var metadata = stat()
            if lstat(parent.path, &metadata) == 0 {
                guard (metadata.st_mode & S_IFMT) == S_IFDIR else {
                    throw TarArchiveError.unsafePath(relativePath)
                }
            } else if errno == ENOENT && createParents {
                guard mkdir(parent.path, 0o755) == 0 || errno == EEXIST else {
                    throw CorePOSIXError(code: errno, path: parent.path)
                }
                guard lstat(parent.path, &metadata) == 0,
                      (metadata.st_mode & S_IFMT) == S_IFDIR else {
                    throw TarArchiveError.unsafePath(relativePath)
                }
            } else if errno == ENOENT {
                return root.appendingPathComponent(normalized)
            } else {
                throw CorePOSIXError(code: errno, path: parent.path)
            }
        }
        return root.appendingPathComponent(normalized)
    }
}
enum ArchiveMutator {
    static func rewrite(
        archiveURL: URL,
        format: ArchiveFormat,
        at stagedURL: URL,
        plan: ArchiveMutationPlan,
        progress: (@Sendable (String, UInt64, UInt64) -> Void)?
    ) throws -> ArchiveCreationResult {
        switch format {
        case .zip:
            return try ZipArchiveWriter.rewrite(archiveURL: archiveURL, at: stagedURL, plan: plan, progress: progress)
        case .tar:
            return try TarArchiveWriter.rewrite(archiveURL: archiveURL, at: stagedURL, plan: plan, progress: progress)
        case .tarGzip, .tarXZ, .tarBzip2:
            return try rewriteCompressedTar(archiveURL: archiveURL, format: format, at: stagedURL,
                                            plan: plan, progress: progress)
        default:
            throw ArchiveProviderError.unsupportedFormat(format.rawValue)
        }
    }

    private static func rewriteCompressedTar(
        archiveURL: URL,
        format: ArchiveFormat,
        at stagedURL: URL,
        plan: ArchiveMutationPlan,
        progress: (@Sendable (String, UInt64, UInt64) -> Void)?
    ) throws -> ArchiveCreationResult {
        let root = stagedURL.deletingLastPathComponent()
            .appendingPathComponent(".wscommander-modify-\(UUID().uuidString)", isDirectory: true)
        // The folder is next to the archive. It is removed afterwards while its name still holds
        // the folder created here; when it stays, the rewrite fails and the error names it.
        let created = try StagedEntry.createFolder(at: root)
        let result: ArchiveCreationResult
        do {
            let archive = try BsdtarArchiveReader(url: archiveURL, format: format)
            _ = try archive.extract(nil, to: root, conflict: .fail, progress: progress)
            try apply(plan, in: root)
            let sources = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            result = try BsdtarArchiveWriter.create(
                from: sources,
                at: stagedURL,
                options: ArchivePackOptions(format: format),
                progress: progress
            )
        } catch {
            throw LocalFileOperations.discardingFolder(root, created: created, after: error) ?? error
        }
        if let kept = LocalFileOperations.discardingFolder(root, created: created, after: nil) {
            // The rewritten archive is not handed over with a folder left behind.
            throw LocalFileOperations.discarding(stagedURL, created: result.created, after: kept)
        }
        return result
    }

    private static func apply(_ plan: ArchiveMutationPlan, in root: URL) throws {
        for path in plan.removals {
            let target = try ArchiveMutationPaths.localURL(root: root, relativePath: path, createParents: false)
            var metadata = stat()
            if lstat(target.path, &metadata) == 0 {
                try FileManager.default.removeItem(at: target)
            } else if errno != ENOENT {
                throw CorePOSIXError(code: errno, path: target.path)
            }
        }
        for (sourcePath, destinationPath) in plan.renames {
            let source = try ArchiveMutationPaths.localURL(root: root, relativePath: sourcePath, createParents: false)
            let destination = try ArchiveMutationPaths.localURL(root: root, relativePath: destinationPath, createParents: true)
            var sourceMetadata = stat()
            guard lstat(source.path, &sourceMetadata) == 0 else {
                throw CorePOSIXError(code: errno, path: source.path)
            }
            var destinationMetadata = stat()
            guard lstat(destination.path, &destinationMetadata) != 0, errno == ENOENT else {
                throw ArchiveError.conflict(destination.path)
            }
            try FileManager.default.moveItem(at: source, to: destination)
        }
        for path in plan.directories {
            let directory = try ArchiveMutationPaths.localURL(root: root, relativePath: path, createParents: true)
            var metadata = stat()
            if lstat(directory.path, &metadata) == 0 {
                guard (metadata.st_mode & S_IFMT) == S_IFDIR else {
                    throw ArchiveError.conflict(directory.path)
                }
            } else if errno == ENOENT {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            } else {
                throw CorePOSIXError(code: errno, path: directory.path)
            }
        }
        for addition in plan.additions {
            var sourceMetadata = stat()
            guard lstat(addition.source.path, &sourceMetadata) == 0,
                  (sourceMetadata.st_mode & S_IFMT) != S_IFLNK else {
                throw TarArchiveError.unsupportedEntry(addition.source.path)
            }
            let destination = try ArchiveMutationPaths.localURL(
                root: root, relativePath: addition.path, createParents: true
            )
            var destinationMetadata = stat()
            guard lstat(destination.path, &destinationMetadata) != 0, errno == ENOENT else {
                throw ArchiveError.conflict(destination.path)
            }
            try FileManager.default.copyItem(at: addition.source, to: destination)
            for excludedPath in addition.excludedPaths {
                let excluded = try ArchiveMutationPaths.localURL(root: root, relativePath: excludedPath, createParents: false)
                var excludedMetadata = stat()
                if lstat(excluded.path, &excludedMetadata) == 0 {
                    try FileManager.default.removeItem(at: excluded)
                }
            }
        }
    }
}

