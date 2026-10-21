import Darwin
import Foundation

public struct CompressedStreamEntry: Sendable, Equatable {
    public let path: String
    public let size: UInt64
    public let modificationDate: Date?

    public init(path: String, size: UInt64 = 0, modificationDate: Date? = nil) {
        self.path = path
        self.size = size
        self.modificationDate = modificationDate
    }
}

/// A virtual single-file reader for gzip, xz, and bzip2 streams that are not TAR containers.
public struct CompressedStreamArchiveReader: ArchiveReader, Sendable {
    public let url: URL
    public let format: ArchiveFormat
    public let entries: [CompressedStreamEntry]

    public init(url: URL, format: ArchiveFormat) throws {
        guard format == .gzip || format == .xz || format == .bzip2 else {
            throw ArchiveProviderError.unsupportedFormat(format.rawValue)
        }
        self.url = url
        self.format = format
        let name = Self.outputName(for: url, format: format)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let modified = attributes[.modificationDate] as? Date
        entries = [CompressedStreamEntry(path: name, modificationDate: modified)]
    }

    public func children(of path: String) -> [CompressedStreamEntry] {
        path.isEmpty ? entries : []
    }

    public func extract(
        _ selected: [CompressedStreamEntry]?,
        to destination: URL,
        conflict: ArchiveConflictPolicy,
        progress: (@Sendable (String, UInt64, UInt64) -> Void)?
    ) throws -> ArchiveExtractionResult {
        let requested = selected ?? entries
        guard let entry = requested.first(where: { $0.path == entries[0].path }) else {
            throw TarArchiveError.invalidArchive("compressed stream entry not found")
        }
        let relativePath = try Self.safeRelative(entry.path)
        try ArchiveStagingDirectory.prepare(destination)
        let output = destination.appendingPathComponent(relativePath)
        var existing = stat()
        if lstat(output.path, &existing) == 0 {
            switch conflict {
            case .skip:
                return ArchiveExtractionResult(extracted: [], skipped: [relativePath])
            case .replace:
                try FileManager.default.removeItem(at: output)
            case .fail:
                throw TarArchiveError.conflict(relativePath)
            }
        } else if errno != ENOENT {
            throw CorePOSIXError(code: errno, path: output.path)
        }

        let tool: String
        switch format {
        case .gzip: tool = "/usr/bin/gzip"
        case .xz: tool = "/usr/bin/xz"
        case .bzip2: tool = "/usr/bin/bzip2"
        default: throw ArchiveProviderError.unsupportedFormat(format.rawValue)
        }
        guard FileManager.default.isExecutableFile(atPath: tool) else {
            throw ArchiveProviderError.unsupportedFormat(format.rawValue)
        }
        do {
            try ProcessGroupRunner.runToFile(executable: tool, arguments: ["-dc", "--", url.path], outputURL: output)
        } catch {
            try? FileManager.default.removeItem(at: output)
            if let error = error as? ProcessGroupRunnerError,
               error.localizedDescription.localizedCaseInsensitiveContains("password")
                || error.localizedDescription.localizedCaseInsensitiveContains("encrypted") {
                throw ArchiveError.encrypted(url.lastPathComponent)
            }
            throw error
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: output.path)[.size] as? NSNumber)?.uint64Value ?? 0
        progress?(relativePath, size, size)
        return ArchiveExtractionResult(extracted: [relativePath], skipped: [])
    }

    private static func outputName(for url: URL, format: ArchiveFormat) -> String {
        let name = url.lastPathComponent
        let suffixes: [String]
        switch format {
        case .gzip: suffixes = [".gzip", ".gz"]
        case .xz: suffixes = [".xz"]
        case .bzip2: suffixes = [".bz2"]
        default: suffixes = []
        }
        if let suffix = suffixes.first(where: { name.lowercased().hasSuffix($0) }) {
            return String(name.dropLast(suffix.count))
        }
        return name
    }

    private static func safeRelative(_ path: String) throws -> String {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0"), !components.contains("..") else {
            throw TarArchiveError.unsafePath(path)
        }
        return components.filter { !$0.isEmpty && $0 != "." }.joined(separator: "/")
    }
}
