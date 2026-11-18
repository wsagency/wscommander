import Compression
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

        // An automation API operation's output is held to its budget, until the folder it is
        // extracted into is removed. An operation the user started has none, and is written as before.
        let lease = ExpansionBudget.outputLease(for: url)
        do {
            let size: UInt64
            if format == .xz {
                size = try decodeXZ(to: output, path: relativePath, lease: lease, progress: progress)
            } else {
                let tool = format == .gzip ? "/usr/bin/gzip" : "/usr/bin/bzip2"
                guard FileManager.default.isExecutableFile(atPath: tool) else {
                    throw ArchiveProviderError.unsupportedFormat(format.rawValue)
                }
                try ProcessGroupRunner.runToFile(
                    executable: tool, arguments: ["-dc", "--", url.path], outputURL: output,
                    admitting: lease.map { lease in { try lease.admit($0, into: $1) } }
                )
                size = (try? FileManager.default.attributesOfItem(atPath: output.path)[.size] as? NSNumber)?
                    .uint64Value ?? 0
            }
            progress?(relativePath, size, size)
            return ArchiveExtractionResult(extracted: [relativePath], skipped: [])
        } catch {
            // An unfinished output stays in `destination`, the caller's staging folder, which
            // the caller removes: it knows which folder it created there.
            if let error = error as? ProcessGroupRunnerError,
               error.localizedDescription.localizedCaseInsensitiveContains("password")
                || error.localizedDescription.localizedCaseInsensitiveContains("encrypted") {
                throw ArchiveError.encrypted(url.lastPathComponent)
            }
            throw error
        }
    }

    /// Decompresses the gzip, xz, or bzip2 stream at `url` into the file `descriptor` holds
    /// open, which the caller created. gzip and bzip2 are decompressed by the system's tools;
    /// xz is decoded in this process. Nothing is written by a path.
    ///
    /// Every piece is asked for from `lease` before it is written, also what a tool produces:
    /// its standard output is then a pipe that this process copies into the file, so that a
    /// tool cannot write past the budget while nobody looks. Without a lease the tool's
    /// standard output is the descriptor itself.
    static func decompress(_ url: URL, format: ArchiveFormat, into descriptor: Int32, lease: ExpansionBudget.Lease? = nil) throws {
        switch format {
        case .xz:
            _ = try decodeXZ(url, into: descriptor, outputPath: url.path, path: url.lastPathComponent, lease: lease, progress: nil,
                             requiringOneStream: true)
        case .gzip, .bzip2:
            let tool = format == .gzip ? "/usr/bin/gzip" : "/usr/bin/bzip2"
            guard FileManager.default.isExecutableFile(atPath: tool) else {
                throw ArchiveProviderError.unsupportedFormat(format.rawValue)
            }
            let run = try ProcessGroupRunner.runToDescriptor(executable: tool, arguments: ["-dc", "--", url.path], output: descriptor,
                                                             admitting: lease.map { lease in { try lease.admit($0, into: descriptor) } })
            let message = String(decoding: run.standardError, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            // bsdtar pads an archive it writes to its standard output with zero bytes. gzip
            // decompresses the stream, says that it ignored what follows it, and exits with 2.
            let ignoredPadding = format == .gzip && run.exitStatus == 2 && message.hasSuffix("trailing garbage ignored")
            guard run.exitStatus == 0 || ignoredPadding, !run.timedOut else {
                throw ArchiveError.invalidArchive(message.isEmpty ? "\(format.rawValue) decoding failed" : message)
            }
        default:
            throw ArchiveProviderError.unsupportedFormat(format.rawValue)
        }
    }

    private func decodeXZ(
        to output: URL,
        path: String,
        lease: ExpansionBudget.Lease?,
        progress: (@Sendable (String, UInt64, UInt64) -> Void)?
    ) throws -> UInt64 {
        let outputDescriptor = open(output.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        guard outputDescriptor >= 0 else { throw CorePOSIXError(code: errno, path: output.path) }
        defer { _ = close(outputDescriptor) }
        StagedEntry.created(StagedEntry.identity(of: outputDescriptor))
        return try Self.decodeXZ(url, into: outputDescriptor, outputPath: output.path, path: path, lease: lease, progress: progress)
    }

    private static func decodeXZ(
        _ url: URL,
        into outputDescriptor: Int32,
        outputPath: String,
        path: String,
        lease: ExpansionBudget.Lease?,
        progress: (@Sendable (String, UInt64, UInt64) -> Void)?,
        requiringOneStream: Bool = false
    ) throws -> UInt64 {
        let inputDescriptor = open(url.path, O_RDONLY)
        guard inputDescriptor >= 0 else { throw CorePOSIXError(code: errno, path: url.path) }
        defer { _ = close(inputDescriptor) }

        let bufferSize = 64 * 1024
        let inputBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        let outputBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer {
            inputBuffer.deallocate()
            outputBuffer.deallocate()
        }
        var stream = compression_stream(
            dst_ptr: outputBuffer, dst_size: bufferSize,
            src_ptr: UnsafePointer(inputBuffer), src_size: 0, state: nil
        )
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_LZMA) != COMPRESSION_STATUS_ERROR else {
            throw ArchiveError.invalidArchive("cannot initialize xz decoder")
        }
        defer { compression_stream_destroy(&stream) }

        var inputFinished = false
        var ended = false
        var outputBytes: UInt64 = 0
        while !ended {
            try Task.checkCancellation()
            if stream.src_size == 0 && !inputFinished {
                let count = Darwin.read(inputDescriptor, inputBuffer, bufferSize)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw CorePOSIXError(code: errno, path: url.path)
                }
                if count == 0 {
                    inputFinished = true
                } else {
                    stream.src_ptr = UnsafePointer(inputBuffer)
                    stream.src_size = count
                }
            }

            let previousSourceSize = stream.src_size
            stream.dst_ptr = outputBuffer
            stream.dst_size = bufferSize
            let flags = inputFinished ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
            let status = compression_stream_process(&stream, flags)
            let produced = bufferSize - stream.dst_size
            if produced > 0 {
                try lease?.admit(produced, into: outputDescriptor)
                var offset = 0
                while offset < produced {
                    try Task.checkCancellation()
                    let count = Darwin.write(outputDescriptor, outputBuffer.advanced(by: offset), produced - offset)
                    if count < 0 {
                        if errno == EINTR { continue }
                        throw CorePOSIXError(code: errno, path: outputPath)
                    }
                    guard count > 0 else { throw ArchiveError.invalidArchive("xz output write made no progress") }
                    offset += count
                }
                outputBytes += UInt64(produced)
                progress?(path, outputBytes, 0)
            }
            if status == COMPRESSION_STATUS_END {
                ended = true
            } else if status == COMPRESSION_STATUS_ERROR {
                throw ArchiveError.invalidArchive("xz decoding failed")
            } else if stream.src_size == previousSourceSize && produced == 0 {
                throw ArchiveError.invalidArchive(inputFinished ? "truncated xz stream" : "xz decoder made no progress")
            }
        }
        // The decoder stops at the end of the first stream. What follows it may only be
        // padding: a second stream would be left out without a word.
        if requiringOneStream {
            var rest = UnsafeBufferPointer(start: stream.src_ptr, count: stream.src_size)
            while true {
                guard rest.allSatisfy({ $0 == 0 }) else {
                    throw ArchiveError.invalidArchive("the xz file has more than one stream")
                }
                let count = Darwin.read(inputDescriptor, inputBuffer, bufferSize)
                if count < 0 {
                    if errno == EINTR { rest = UnsafeBufferPointer(start: nil, count: 0); continue }
                    throw CorePOSIXError(code: errno, path: url.path)
                }
                if count == 0 { break }
                rest = UnsafeBufferPointer(start: UnsafePointer(inputBuffer), count: count)
            }
        }
        return outputBytes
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
