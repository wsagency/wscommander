import Compression
import Darwin
import Foundation
import zlib

/// Errors encountered while reading or writing a ZIP archive.
public enum ZipArchiveError: Error, LocalizedError, Sendable {
    /// The archive structure is malformed or truncated.
    case invalidArchive(String)
    /// The entry uses encryption unsupported by this implementation.
    case encrypted(String)
    /// The entry uses a compression method not supported for extraction.
    case unsupportedMethod(UInt16)
    /// The decompressed entry does not match its stored CRC-32.
    case crcMismatch(String)
    /// The entry path or destination would traverse an unsafe path.
    case unsafePath(String)
    /// The destination already exists and the selected policy forbids replacement.
    case conflict(URL)
    /// A filesystem or archive I/O operation failed.
    case io(String)

    public var errorDescription: String? {
        switch self {
        case .invalidArchive(let reason):
            return String(localized: "Invalid ZIP archive: \(reason)", bundle: .main, comment: "ZIP archive error.")
        case .encrypted(let path):
            return String(localized: "Encrypted ZIP entry is not supported: \(path)", bundle: .main, comment: "ZIP archive error.")
        case .unsupportedMethod(let method):
            return String(localized: "Unsupported ZIP compression method: \(method)", bundle: .main, comment: "ZIP archive error.")
        case .crcMismatch(let path):
            return String(localized: "CRC-32 mismatch for ZIP entry: \(path)", bundle: .main, comment: "ZIP archive error.")
        case .unsafePath(let path):
            return String(localized: "Unsafe ZIP entry path: \(path)", bundle: .main, comment: "ZIP archive error.")
        case .conflict(let url):
            return String(localized: "Destination already exists: \(url.path)", bundle: .main, comment: "ZIP archive error.")
        case .io(let message):
            return message
        }
    }
}

/// Conflict behavior used when an extracted entry already exists.
public enum ArchiveConflictPolicy: Sendable {
    /// Leaves an existing destination unchanged.
    case skip
    /// Replaces an existing destination.
    case replace
    /// Throws when the destination already exists.
    case fail
}

/// Metadata for one central-directory entry.
public struct ZipEntry: Sendable, Equatable {
    /// Entry path as stored in the archive.
    public let path: String
    /// Number of bytes after extraction.
    public let uncompressedSize: UInt64
    /// Number of bytes stored in the archive.
    public let compressedSize: UInt64
    /// Modification time decoded from the DOS timestamp.
    public let modificationDate: Date?
    /// Whether this entry represents a directory.
    public let isDirectory: Bool
    /// ZIP compression method identifier.
    public let method: UInt16
    /// Whether the general-purpose flags mark this entry as encrypted.
    public let isEncrypted: Bool
    /// CRC-32 of the uncompressed entry content.
    public let crc32: UInt32
    /// Offset of the local file header.
    public let localOffset: UInt64
    /// Platform-specific attributes from the central directory.
    public let externalAttributes: UInt32

    /// Whether the archive marks this entry as a Unix symbolic link.
    public var isSymlink: Bool {
        ((externalAttributes >> 28) & 0xf) == 0xa
    }

    public init(
        path: String,
        uncompressedSize: UInt64,
        compressedSize: UInt64,
        modificationDate: Date?,
        isDirectory: Bool,
        method: UInt16,
        isEncrypted: Bool,
        crc32: UInt32,
        localOffset: UInt64,
        externalAttributes: UInt32
    ) {
        self.path = path
        self.uncompressedSize = uncompressedSize
        self.compressedSize = compressedSize
        self.modificationDate = modificationDate
        self.isDirectory = isDirectory
        self.method = method
        self.isEncrypted = isEncrypted
        self.crc32 = crc32
        self.localOffset = localOffset
        self.externalAttributes = externalAttributes
    }
}

/// Files extracted and skipped by one archive operation.
public struct ArchiveExtractionResult: Sendable {
    /// Paths successfully extracted.
    public let extracted: [String]
    /// Paths skipped under the selected conflict policy.
    public let skipped: [String]
}

/// Files added and symbolic links skipped while creating an archive.
public struct ArchiveCreationResult: Sendable {
    /// Archive entry paths written successfully.
    public let added: [String]
    /// Source symbolic links skipped rather than stored.
    public let skippedSymlinks: [String]
    /// The archive file as the writer created it (`StagedEntry`): what a caller that staged
    /// the archive may publish or remove under that name.
    var created: StagedEntry.Identity? = nil
    /// Logical payload of new entries in a rewrite, excluding existing records and
    /// skipped conflicts. Only the caller that publishes the rewrite can credit it.
    var additionBytes: Int64? = nil
}

/// A parsed ZIP archive with virtual directory browsing and safe extraction.
public struct ZipArchive: Sendable {
    /// URL of the archive file.
    public let url: URL
    /// Entries in central-directory order.
    public let entries: [ZipEntry]
    /// Opens an archive and reads its central directory, including Zip64 metadata.
    public init(url: URL) throws {
        self.url = url
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }

        let fileSize = try file.seekToEnd()
        guard fileSize >= 22 else {
            throw ZipArchiveError.invalidArchive("missing end record")
        }
        let tailSize = min(fileSize, 65_557)
        try file.seek(toOffset: fileSize - tailSize)
        let tail = try file.read(upToCount: Int(tailSize)) ?? Data()
        guard let endRecordOffset = Self.findEndRecord(in: tail) else {
            throw ZipArchiveError.invalidArchive("missing EOCD")
        }

        let classicCount = UInt64(tail.u16(endRecordOffset + 10))
        let classicDirectorySize = UInt64(tail.u32(endRecordOffset + 12))
        let classicDirectoryOffset = UInt64(tail.u32(endRecordOffset + 16))
        var entryCount = classicCount
        var directorySize = classicDirectorySize
        var directoryOffset = classicDirectoryOffset

        if classicCount == 0xffff || classicDirectorySize == 0xffff_ffff || classicDirectoryOffset == 0xffff_ffff {
            let absoluteEndRecordOffset = fileSize - tailSize + UInt64(endRecordOffset)
            guard absoluteEndRecordOffset >= 20 else {
                throw ZipArchiveError.invalidArchive("missing Zip64 locator")
            }
            try file.seek(toOffset: absoluteEndRecordOffset - 20)
            let locator = try file.read(upToCount: 20) ?? Data()
            guard locator.count == 20, locator.u32(0) == 0x07064b50 else {
                throw ZipArchiveError.invalidArchive("missing Zip64 locator")
            }

            let zip64EndOffset = locator.u64(8)
            try file.seek(toOffset: zip64EndOffset)
            let zip64End = try file.read(upToCount: 56) ?? Data()
            guard zip64End.count >= 56, zip64End.u32(0) == 0x06064b50 else {
                throw ZipArchiveError.invalidArchive("bad Zip64 EOCD")
            }
            entryCount = zip64End.u64(32)
            directorySize = zip64End.u64(40)
            directoryOffset = zip64End.u64(48)
        }

        guard directoryOffset <= fileSize,
              directorySize <= fileSize - directoryOffset,
              entryCount <= 1_000_000,
              directorySize <= UInt64(Int.max) else {
            throw ZipArchiveError.invalidArchive("central directory bounds")
        }

        try file.seek(toOffset: directoryOffset)
        let directory = try file.read(upToCount: Int(directorySize)) ?? Data()
        entries = try Self.parseCentralDirectory(directory, entryCount: entryCount)
    }

    private static func findEndRecord(in tail: Data) -> Int? {
        guard tail.count >= 22 else {
            return nil
        }
        for offset in stride(from: tail.count - 22, through: 0, by: -1) {
            guard tail.u32(offset) == 0x06054b50 else {
                continue
            }
            let commentLength = Int(tail.u16(offset + 20))
            guard offset + 22 + commentLength == tail.count else {
                continue
            }
            return offset
        }
        return nil
    }

    private static func parseCentralDirectory(_ data: Data, entryCount: UInt64) throws -> [ZipEntry] {
        var entries: [ZipEntry] = []
        entries.reserveCapacity(Int(entryCount))
        var offset = 0

        for _ in 0..<entryCount {
            guard offset + 46 <= data.count, data.u32(offset) == 0x02014b50 else {
                throw ZipArchiveError.invalidArchive("bad central directory record")
            }
            let flags = data.u16(offset + 8)
            let method = data.u16(offset + 10)
            let dosTime = data.u16(offset + 12)
            let dosDate = data.u16(offset + 14)
            let crc = data.u32(offset + 16)
            var compressedSize = UInt64(data.u32(offset + 20))
            var uncompressedSize = UInt64(data.u32(offset + 24))
            let nameLength = Int(data.u16(offset + 28))
            let extraLength = Int(data.u16(offset + 30))
            let commentLength = Int(data.u16(offset + 32))
            let externalAttributes = data.u32(offset + 38)
            var localOffset = UInt64(data.u32(offset + 42))
            let recordEnd = offset + 46 + nameLength + extraLength + commentLength
            guard recordEnd <= data.count else {
                throw ZipArchiveError.invalidArchive("truncated name or extra field")
            }

            let nameData = data.subdata(in: (offset + 46)..<(offset + 46 + nameLength))
            let name = String(data: nameData, encoding: .utf8) ?? String(decoding: nameData, as: UTF8.self)
            let extraStart = offset + 46 + nameLength
            let extraEnd = extraStart + extraLength
            var zip64UncompressedSize: UInt64?
            var zip64CompressedSize: UInt64?
            var zip64LocalOffset: UInt64?
            var extraOffset = extraStart

            while extraOffset + 4 <= extraEnd {
                let identifier = data.u16(extraOffset)
                let fieldLength = Int(data.u16(extraOffset + 2))
                extraOffset += 4
                guard extraOffset + fieldLength <= extraEnd else {
                    throw ZipArchiveError.invalidArchive("bad extra field")
                }
                if identifier == 1 {
                    var valueOffset = extraOffset
                    let fieldEnd = extraOffset + fieldLength
                    if uncompressedSize == 0xffff_ffff, valueOffset + 8 <= fieldEnd {
                        zip64UncompressedSize = data.u64(valueOffset)
                        valueOffset += 8
                    }
                    if compressedSize == 0xffff_ffff, valueOffset + 8 <= fieldEnd {
                        zip64CompressedSize = data.u64(valueOffset)
                        valueOffset += 8
                    }
                    if localOffset == 0xffff_ffff, valueOffset + 8 <= fieldEnd {
                        zip64LocalOffset = data.u64(valueOffset)
                    }
                }
                extraOffset += fieldLength
            }

            if uncompressedSize == 0xffff_ffff {
                guard let zip64UncompressedSize else {
                    throw ZipArchiveError.invalidArchive("missing Zip64 size")
                }
                uncompressedSize = zip64UncompressedSize
            }
            if compressedSize == 0xffff_ffff {
                guard let zip64CompressedSize else {
                    throw ZipArchiveError.invalidArchive("missing Zip64 compressed size")
                }
                compressedSize = zip64CompressedSize
            }
            if localOffset == 0xffff_ffff {
                guard let zip64LocalOffset else {
                    throw ZipArchiveError.invalidArchive("missing Zip64 offset")
                }
                localOffset = zip64LocalOffset
            }

            let isDirectory = name.hasSuffix("/") || (externalAttributes >> 16) & 0xf000 == 0x4000
            entries.append(
                ZipEntry(
                    path: name,
                    uncompressedSize: uncompressedSize,
                    compressedSize: compressedSize,
                    modificationDate: Self.dosDate(time: dosTime, day: dosDate),
                    isDirectory: isDirectory,
                    method: method,
                    isEncrypted: flags & 1 != 0,
                    crc32: crc,
                    localOffset: localOffset,
                    externalAttributes: externalAttributes
                )
            )
            offset = recordEnd
        }
        return entries
    }
    /// Returns the immediate children of an in-archive directory path.
    public func children(of path: String = "") -> [ZipEntry] {
        let prefix = path.isEmpty ? "" : path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/"
        var children: [String: ZipEntry] = [:]
        var syntheticPaths = Set<String>()
        for entry in entries where entry.path.hasPrefix(prefix) {
            let remainder = String(entry.path.dropFirst(prefix.count))
            guard !remainder.isEmpty else {
                continue
            }
            let component = remainder.split(separator: "/").first.map(String.init) ?? remainder
            let childPath = prefix + component
            let isDirectEntry = remainder == component || remainder == component + "/"
            if isDirectEntry {
                children[component] = entry
                syntheticPaths.remove(component)
            } else if children[component] == nil || syntheticPaths.contains(component) {
                children[component] = ZipEntry(
                    path: childPath + "/",
                    uncompressedSize: 0,
                    compressedSize: 0,
                    modificationDate: nil,
                    isDirectory: true,
                    method: 0,
                    isEncrypted: false,
                    crc32: 0,
                    localOffset: 0,
                    externalAttributes: 0
                )
                syntheticPaths.insert(component)
            }
        }
        return children.values.sorted {
            $0.path.localizedStandardCompare($1.path) == .orderedAscending
        }
    }
    /// Extracts selected entries or all archive entries into a destination directory.
    public func extract(
        _ selected: [ZipEntry]? = nil,
        to destination: URL,
        conflict: ArchiveConflictPolicy = .fail,
        progress: (@Sendable (String, UInt64, UInt64) -> Void)? = nil
    ) throws -> ArchiveExtractionResult {
        let chosenEntries = selected ?? entries
        var extracted: [String] = []
        var skipped: [String] = []
        let requestedBase = destination.standardizedFileURL
        var destinationInfo = stat()
        if lstat(requestedBase.path, &destinationInfo) == 0,
           (destinationInfo.st_mode & S_IFMT) == S_IFLNK {
            throw ZipArchiveError.unsafePath(requestedBase.path)
        }
        let base = try Self.canonicalDestination(requestedBase)
        let rootDescriptor = try Self.openDirectoryPath(base.path)
        defer { _ = close(rootDescriptor) }

        for entry in chosenEntries {
            try Task.checkCancellation()
            let relativePath = try Self.safeRelative(entry.path)
            guard !entry.isSymlink else {
                throw ZipArchiveError.unsafePath(entry.path)
            }
            if entry.isEncrypted {
                throw ZipArchiveError.encrypted(entry.path)
            }
            if !entry.isDirectory && entry.method != 0 && entry.method != 8 {
                throw ZipArchiveError.unsupportedMethod(entry.method)
            }

            let components = relativePath.split(separator: "/").map(String.init)
            guard let leaf = components.last else { continue }
            let parentDescriptor = try Self.openDirectoryPath(
                Array(components.dropLast()),
                relativeTo: rootDescriptor
            )
            defer { _ = close(parentDescriptor) }

            if entry.isDirectory {
                let directoryDescriptor = try Self.openOrCreateDirectory(leaf, at: parentDescriptor)
                _ = close(directoryDescriptor)
                continue
            }

            var existing = stat()
            let exists = fstatat(parentDescriptor, leaf, &existing, AT_SYMLINK_NOFOLLOW) == 0
            if exists {
                guard (existing.st_mode & S_IFMT) != S_IFLNK else {
                    throw ZipArchiveError.unsafePath(entry.path)
                }
                switch conflict {
                case .skip:
                    skipped.append(entry.path)
                    continue
                case .fail:
                    throw ZipArchiveError.conflict(base.appendingPathComponent(relativePath))
                case .replace:
                    break
                }
            } else if errno != ENOENT {
                throw ZipArchiveError.io(String(cString: strerror(errno)))
            }

            let stagedName = ".wscommander-extract-\(UUID().uuidString)"
            var outputDescriptor = openat(parentDescriptor, stagedName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard outputDescriptor >= 0 else {
                throw ZipArchiveError.io(String(cString: strerror(errno)))
            }
            var stageExists = true
            let staged = StagedEntry.identity(of: outputDescriptor)
            StagedEntry.created(staged)
            defer {
                if outputDescriptor >= 0 { _ = close(outputDescriptor) }
                // Removed while its name still holds the file created here.
                if stageExists, staged != nil, StagedEntry.identity(named: stagedName, in: parentDescriptor) == staged {
                    _ = unlinkat(parentDescriptor, stagedName, 0)
                }
            }
            try extractEntry(entry, to: outputDescriptor, progress: progress)
            guard fsync(outputDescriptor) == 0 else {
                throw ZipArchiveError.io(String(cString: strerror(errno)))
            }
            guard close(outputDescriptor) == 0 else {
                outputDescriptor = -1
                throw ZipArchiveError.io(String(cString: strerror(errno)))
            }
            outputDescriptor = -1
            let flags = exists ? 0 : UInt32(RENAME_EXCL)
            guard renameatx_np(parentDescriptor, stagedName, parentDescriptor, leaf, flags) == 0 else {
                throw ZipArchiveError.io(String(cString: strerror(errno)))
            }
            stageExists = false
            extracted.append(entry.path)
        }
        return ArchiveExtractionResult(extracted: extracted, skipped: skipped)
    }
    private static func canonicalDestination(_ requested: URL) throws -> URL {
        var cursor = requested
        var missingComponents: [String] = []
        var info = stat()

        while lstat(cursor.path, &info) != 0 {
            guard errno == ENOENT else {
                throw ZipArchiveError.io(String(cString: strerror(errno)))
            }
            missingComponents.append(cursor.lastPathComponent)
            let parent = cursor.deletingLastPathComponent()
            guard parent != cursor else {
                throw ZipArchiveError.unsafePath(requested.path)
            }
            cursor = parent
        }

        guard (info.st_mode & S_IFMT) == S_IFDIR else {
            throw ZipArchiveError.unsafePath(cursor.path)
        }
        var resolvedPath = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard realpath(cursor.path, &resolvedPath) != nil else {
            throw ZipArchiveError.io(String(cString: strerror(errno)))
        }
        var result = URL(fileURLWithPath: String(cString: resolvedPath), isDirectory: true)
        for component in missingComponents.reversed() {
            result.appendPathComponent(component, isDirectory: true)
        }
        return result
    }

    private static func openDirectoryPath(_ path: String) throws -> Int32 {
        var descriptor = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard descriptor >= 0 else {
            throw ZipArchiveError.io(String(cString: strerror(errno)))
        }
        for component in path.split(separator: "/").map(String.init) {
            do {
                let next = try openOrCreateDirectory(component, at: descriptor)
                _ = close(descriptor)
                descriptor = next
            } catch {
                _ = close(descriptor)
                throw error
            }
        }
        return descriptor
    }

    private static func openDirectoryPath(_ components: [String], relativeTo parent: Int32) throws -> Int32 {
        let duplicate = dup(parent)
        guard duplicate >= 0 else {
            throw ZipArchiveError.io(String(cString: strerror(errno)))
        }
        var descriptor = duplicate
        for component in components {
            do {
                let next = try openOrCreateDirectory(component, at: descriptor)
                _ = close(descriptor)
                descriptor = next
            } catch {
                _ = close(descriptor)
                throw error
            }
        }
        return descriptor
    }

    private static func openOrCreateDirectory(_ name: String, at parent: Int32) throws -> Int32 {
        var descriptor = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        if descriptor >= 0 { return descriptor }
        let openError = errno
        guard openError == ENOENT else {
            throw ZipArchiveError.unsafePath(name)
        }
        let made = mkdirat(parent, name, 0o755) == 0
        if !made && errno != EEXIST {
            throw ZipArchiveError.io(String(cString: strerror(errno)))
        }
        descriptor = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard descriptor >= 0 else {
            throw ZipArchiveError.unsafePath(name)
        }
        // A folder this call made is the extraction's; one that was there is whoever's it was.
        if made { StagedEntry.created(StagedEntry.identity(of: descriptor)) }
        return descriptor
    }
    /// Writes the data of `entry` to `outputDescriptor`. No more is written than the entry's
    /// size in the central directory, which is what the listing showed: a stream that holds
    /// more ends the extraction before the piece that goes past it is written. In an
    /// automation API operation every piece is asked for before it is written
    /// (`ExpansionBudget`): that size is the archive's claim, and a small archive can claim
    /// any size.
    private func extractEntry(
        _ entry: ZipEntry,
        to outputDescriptor: Int32,
        progress: (@Sendable (String, UInt64, UInt64) -> Void)?
    ) throws {
        let lease = ExpansionBudget.outputLease(for: url)
        let archive = try FileHandle(forReadingFrom: url)
        defer { try? archive.close() }
        try archive.seek(toOffset: entry.localOffset)
        let localHeader = try archive.read(upToCount: 30) ?? Data()
        guard localHeader.count == 30, localHeader.u32(0) == 0x04034b50 else {
            throw ZipArchiveError.invalidArchive("bad local header")
        }
        let dataOffset = entry.localOffset + 30 + UInt64(localHeader.u16(26)) + UInt64(localHeader.u16(28))
        let archiveSize = try archive.seekToEnd()
        guard dataOffset <= archiveSize, entry.compressedSize <= archiveSize - dataOffset else {
            throw ZipArchiveError.invalidArchive("entry bounds")
        }

        let inputDescriptor = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard inputDescriptor >= 0 else {
            throw ZipArchiveError.io(String(cString: strerror(errno)))
        }
        defer { _ = close(inputDescriptor) }
        guard lseek(inputDescriptor, off_t(dataOffset), SEEK_SET) >= 0 else {
            throw ZipArchiveError.io(String(cString: strerror(errno)))
        }



        let bufferSize = 64 * 1024
        let inputBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        let outputBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer {
            inputBuffer.deallocate()
            outputBuffer.deallocate()
        }

        var crc: UInt32 = 0xffff_ffff
        var uncompressedBytes: UInt64 = 0
        var compressedRemaining = entry.compressedSize
        if entry.method == 0 {
            while compressedRemaining > 0 {
                try Task.checkCancellation()
                let request = Int(min(UInt64(bufferSize), compressedRemaining))
                let count = try Self.readChunk(inputDescriptor, into: inputBuffer, count: request)
                guard count > 0 else {
                    throw ZipArchiveError.invalidArchive("truncated stored data")
                }
                let raw = UnsafeRawBufferPointer(start: inputBuffer, count: count)
                crc = CRC32.update(crc, raw)
                try Self.admit(count, after: uncompressedBytes, of: entry, into: outputDescriptor, lease: lease)
                try Self.writeAll(outputDescriptor, bytes: raw)
                compressedRemaining -= UInt64(count)
                uncompressedBytes += UInt64(count)
                progress?(entry.path, uncompressedBytes, entry.uncompressedSize)
            }
        } else {
            try extractDeflate(
                entry,
                inputDescriptor: inputDescriptor,
                outputDescriptor: outputDescriptor,
                inputBuffer: inputBuffer,
                outputBuffer: outputBuffer,
                bufferSize: bufferSize,
                compressedRemaining: &compressedRemaining,
                uncompressedBytes: &uncompressedBytes,
                crc: &crc,
                lease: lease,
                progress: progress
            )
        }

        guard uncompressedBytes == entry.uncompressedSize else {
            throw ZipArchiveError.invalidArchive("uncompressed size mismatch")
        }
        guard crc ^ 0xffff_ffff == entry.crc32 else {
            throw ZipArchiveError.crcMismatch(entry.path)
        }
    }

    private func extractDeflate(
        _ entry: ZipEntry,
        inputDescriptor: Int32,
        outputDescriptor: Int32,
        inputBuffer: UnsafeMutablePointer<UInt8>,
        outputBuffer: UnsafeMutablePointer<UInt8>,
        bufferSize: Int,
        compressedRemaining: inout UInt64,
        uncompressedBytes: inout UInt64,
        crc: inout UInt32,
        lease: ExpansionBudget.Lease?,
        progress: (@Sendable (String, UInt64, UInt64) -> Void)?
    ) throws {
        var stream = compression_stream(
            dst_ptr: outputBuffer,
            dst_size: bufferSize,
            src_ptr: UnsafePointer(inputBuffer),
            src_size: 0,
            state: nil
        )
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) != COMPRESSION_STATUS_ERROR else {
            throw ZipArchiveError.invalidArchive("cannot initialize deflate decoder")
        }
        defer { compression_stream_destroy(&stream) }

        var ended = false
        while !ended {
            try Task.checkCancellation()
            if stream.src_size == 0 && compressedRemaining > 0 {
                let request = Int(min(UInt64(bufferSize), compressedRemaining))
                let count = try Self.readChunk(inputDescriptor, into: inputBuffer, count: request)
                guard count > 0 else {
                    throw ZipArchiveError.invalidArchive("truncated deflate data")
                }
                stream.src_ptr = UnsafePointer(inputBuffer)
                stream.src_size = count
                compressedRemaining -= UInt64(count)
            }

            let previousSourceSize = stream.src_size
            stream.dst_ptr = outputBuffer
            stream.dst_size = bufferSize
            let flags = compressedRemaining == 0 ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
            let status = compression_stream_process(&stream, flags)
            let produced = bufferSize - stream.dst_size
            if produced > 0 {
                let raw = UnsafeRawBufferPointer(start: outputBuffer, count: produced)
                crc = CRC32.update(crc, raw)
                try Self.admit(produced, after: uncompressedBytes, of: entry, into: outputDescriptor, lease: lease)
                try Self.writeAll(outputDescriptor, bytes: raw)
                uncompressedBytes += UInt64(produced)
                progress?(entry.path, uncompressedBytes, entry.uncompressedSize)
            }
            if status == COMPRESSION_STATUS_ERROR {
                throw ZipArchiveError.invalidArchive("deflate failure")
            }
            if status == COMPRESSION_STATUS_END {
                guard compressedRemaining == 0 && stream.src_size == 0 else {
                    throw ZipArchiveError.invalidArchive("trailing deflate data")
                }
                ended = true
            } else if stream.src_size == previousSourceSize && produced == 0 {
                throw ZipArchiveError.invalidArchive("truncated deflate stream")
            }
        }
    }

    /// Asked before `count` more bytes of `entry` are written, after `written`: they must lie
    /// within the size the entry states, and, with a lease, within the budget.
    private static func admit(_ count: Int, after written: UInt64, of entry: ZipEntry, into descriptor: Int32,
                              lease: ExpansionBudget.Lease?) throws {
        guard UInt64(count) <= entry.uncompressedSize - min(entry.uncompressedSize, written) else {
            throw ZipArchiveError.invalidArchive("uncompressed size mismatch")
        }
        try lease?.admit(count, into: descriptor)
    }

    private static func readChunk(
        _ descriptor: Int32,
        into buffer: UnsafeMutablePointer<UInt8>,
        count: Int
    ) throws -> Int {
        while true {
            let result = read(descriptor, buffer, count)
            if result >= 0 {
                return result
            }
            if errno != EINTR {
                throw ZipArchiveError.io(String(cString: strerror(errno)))
            }
        }
    }

    private static func writeAll(_ descriptor: Int32, bytes: UnsafeRawBufferPointer) throws {
        var written = 0
        while written < bytes.count {
            guard let base = bytes.baseAddress else {
                throw ZipArchiveError.io("Missing output buffer.")
            }
            let result = write(descriptor, base.advanced(by: written), bytes.count - written)
            if result > 0 {
                written += result
            } else if result < 0 && errno == EINTR {
                continue
            } else {
                throw ZipArchiveError.io(String(cString: strerror(errno)))
            }
        }
    }
    private static func safeRelative(_ path: String) throws -> String {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        let isUnsafe = path.hasPrefix("/")
            || path.contains("\\")
            || path.contains("\0")
            || components.contains("..")
        guard !isUnsafe else {
            throw ZipArchiveError.unsafePath(path)
        }
        return path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private static func dosDate(time: UInt16, day: UInt16) -> Date? {
        var components = DateComponents()
        components.year = 1980 + Int(day >> 9)
        components.month = Int((day >> 5) & 15)
        components.day = Int(day & 31)
        components.hour = Int(time >> 11)
        components.minute = Int((time >> 5) & 63)
        components.second = Int(time & 31) * 2
        return Calendar(identifier: .gregorian).date(from: components)
    }
}

extension ZipArchive: ArchiveReader {}

public enum ZipArchiveWriter {
    /// Creates a Zip64 archive. Symbolic links are skipped and included in the result.
    public static func create(
        from sources: [URL],
        at output: URL,
        method: ArchiveCompressionMethod = .deflate,
        includeSubdirectories: Bool = true,
        progress: (@Sendable (String, UInt64, UInt64) -> Void)? = nil
    ) throws -> ArchiveCreationResult {
        var files: [(url: URL, path: String, isDirectory: Bool)] = []
        var skippedSymlinks: [String] = []

        for source in sources {
            let root = source.standardizedFileURL
            var rootInfo = stat()
            guard lstat(root.path, &rootInfo) == 0 else {
                throw ZipArchiveError.io(String(cString: strerror(errno)))
            }
            if (rootInfo.st_mode & S_IFMT) == S_IFLNK {
                skippedSymlinks.append(root.path)
                continue
            }

            if (rootInfo.st_mode & S_IFMT) == S_IFDIR {
                let enumerator = includeSubdirectories
                    ? FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [])
                    : nil
                guard !includeSubdirectories || enumerator != nil else {
                    throw ZipArchiveError.io(String(localized: "Cannot enumerate \(root.path)", bundle: .main, comment: "ZIP archive error."))
                }
                let resolvedRoot = root.resolvingSymlinksInPath().path
                files.append((root, root.lastPathComponent + "/", true))

                while let item = enumerator?.nextObject() as? URL {
                    try Task.checkCancellation()
                    var itemInfo = stat()
                    guard lstat(item.path, &itemInfo) == 0 else {
                        continue
                    }
                    if (itemInfo.st_mode & S_IFMT) == S_IFLNK {
                        skippedSymlinks.append(item.path)
                        enumerator?.skipDescendants()
                        continue
                    }
                    let itemPath = item.resolvingSymlinksInPath().path
                    guard itemPath.hasPrefix(resolvedRoot + "/") else {
                        continue
                    }
                    let relativePath = String(itemPath.dropFirst(resolvedRoot.count + 1))
                    let isDirectory = (itemInfo.st_mode & S_IFMT) == S_IFDIR
                    let archivePath = root.lastPathComponent + "/" + relativePath + (isDirectory ? "/" : "")
                    files.append((item, archivePath, isDirectory))
                }
            } else {
                files.append((root, root.lastPathComponent, false))
            }
        }

        let outputDescriptor = open(output.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard outputDescriptor >= 0 else {
            if errno == EEXIST {
                throw ArchiveError.conflict(output.path)
            }
            throw ZipArchiveError.io(String(cString: strerror(errno)))
        }
        let handle = FileHandle(fileDescriptor: outputDescriptor, closeOnDealloc: true)
        let created = StagedEntry.identity(of: outputDescriptor)
        StagedEntry.created(created)
        var completed = false
        defer {
            // An unfinished archive is removed while its name still holds the file created here.
            if !completed { StagedEntry.unlink(output, createdBy: outputDescriptor) }
            try? handle.close()
        }

        var centralDirectory: [Data] = []
        var added: [String] = []
        let workerCount = max(1, min(ProcessInfo.processInfo.activeProcessorCount, 8))
        var nextFile = 0
        while nextFile < files.count {
            // Plan a window of entries in archive order; small DEFLATE files in it are encoded in parallel.
            var window: [PlannedZipEntry] = []
            var windowBytes: UInt64 = 0
            while nextFile < files.count && windowBytes < Self.parallelWindowBytes && window.count < Self.parallelWindowEntries {
                let (file, name, isDirectory) = files[nextFile]
                nextFile += 1
                try Task.checkCancellation()
                let nameData = Data(name.utf8)
                guard nameData.count <= 65_535 else {
                    throw ZipArchiveError.invalidArchive("filename too long")
                }
                var fileInfo = stat()
                guard lstat(file.path, &fileInfo) == 0 else {
                    throw ZipArchiveError.io(String(cString: strerror(errno)))
                }
                guard (fileInfo.st_mode & S_IFMT) != S_IFLNK else {
                    skippedSymlinks.append(file.path)
                    continue
                }
                let isRegularFile = !isDirectory
                guard !isRegularFile || (fileInfo.st_mode & S_IFMT) == S_IFREG else {
                    continue
                }
                let expectedSize = isRegularFile ? UInt64(max(0, fileInfo.st_size)) : 0
                let parallel = isRegularFile && method == .deflate && expectedSize <= Self.parallelFileLimit
                if parallel { windowBytes += expectedSize }
                window.append(PlannedZipEntry(
                    url: file, name: name, nameData: nameData, isDirectory: isDirectory,
                    info: fileInfo, expectedSize: expectedSize, parallel: parallel
                ))
            }

            let encoded = Self.encodeInParallel(window, workerCount: workerCount)
            try Task.checkCancellation()

            for (index, entry) in window.enumerated() {
                try Task.checkCancellation()
                let name = entry.name
                let nameData = entry.nameData
                let isDirectory = entry.isDirectory
                let isRegularFile = !isDirectory
                let expectedSize = entry.expectedSize
                let localHeaderOffset = try handle.offset()
                let compressionMethod: UInt16 = method == .deflate && isRegularFile ? 8 : 0
                let timestamp = Self.dosTimestamp(
                    Date(timeIntervalSince1970: TimeInterval(entry.info.st_mtimespec.tv_sec))
                )
                var localHeader = Data()
                localHeader.put32(0x04034b50)
                localHeader.put16(45)
                localHeader.put16(0x808)
                localHeader.put16(compressionMethod)
                localHeader.put16(timestamp.time)
                localHeader.put16(timestamp.date)
                localHeader.put32(0)
                localHeader.put32(0xffff_ffff)
                localHeader.put32(0xffff_ffff)
                localHeader.put16(UInt16(nameData.count))
                localHeader.put16(20)
                localHeader.append(nameData)
                localHeader.put16(1)
                localHeader.put16(16)
                localHeader.put64(0)
                localHeader.put64(0)
                try handle.write(contentsOf: localHeader)

                var crc: UInt32 = 0xffff_ffff
                var uncompressedSize: UInt64 = 0
                var compressedSize: UInt64 = 0
                if let result = encoded[index] {
                    let body = try result.get()
                    try body.data.withUnsafeBytes { try writeAllToDescriptor(outputDescriptor, bytes: $0) }
                    crc = body.crc
                    uncompressedSize = body.uncompressedSize
                    compressedSize = UInt64(body.data.count)
                    progress?(name, uncompressedSize, expectedSize)
                } else if isRegularFile {
                    let inputDescriptor = try Self.openValidated(entry)
                    defer { _ = close(inputDescriptor) }
                    let totals = try Self.encode(
                        inputDescriptor,
                        deflate: compressionMethod == 8,
                        checkCancellation: { try Task.checkCancellation() },
                        emit: { try writeAllToDescriptor(outputDescriptor, bytes: $0) },
                        progress: { progress?(name, $0, expectedSize) }
                    )
                    crc = totals.crc
                    uncompressedSize = totals.uncompressedSize
                    compressedSize = totals.compressedSize
                }
                crc ^= 0xffff_ffff
                let descriptor = Self.dataDescriptor(
                    crc: crc,
                    compressedSize: compressedSize,
                    uncompressedSize: uncompressedSize
                )
                try handle.write(contentsOf: descriptor)
                let centralEntry = Self.centralDirectoryEntry(
                    name: nameData,
                    method: compressionMethod,
                    isDirectory: isDirectory,
                    timestamp: timestamp,
                    crc: crc,
                    compressedSize: compressedSize,
                    uncompressedSize: uncompressedSize,
                    localOffset: localHeaderOffset
                )
                centralDirectory.append(centralEntry)
                added.append(name)
            }
        }
        try Task.checkCancellation()
        let centralDirectoryOffset = try handle.offset()
        for entry in centralDirectory {
            try Task.checkCancellation()
            try handle.write(contentsOf: entry)
        }
        let centralDirectoryEnd = try handle.offset()
        let centralDirectorySize = centralDirectoryEnd - centralDirectoryOffset

        var zip64EndRecord = Data()
        zip64EndRecord.put32(0x06064b50)
        zip64EndRecord.put64(44)
        zip64EndRecord.put16(45)
        zip64EndRecord.put16(45)
        zip64EndRecord.put32(0)
        zip64EndRecord.put32(0)
        zip64EndRecord.put64(UInt64(centralDirectory.count))
        zip64EndRecord.put64(UInt64(centralDirectory.count))
        zip64EndRecord.put64(centralDirectorySize)
        zip64EndRecord.put64(centralDirectoryOffset)
        try Task.checkCancellation()
        try handle.write(contentsOf: zip64EndRecord)

        var locator = Data()
        locator.put32(0x07064b50)
        locator.put32(0)
        locator.put64(centralDirectoryEnd)
        locator.put32(1)
        try Task.checkCancellation()
        try handle.write(contentsOf: locator)

        var endRecord = Data()
        endRecord.put32(0x06054b50)
        endRecord.put16(0)
        endRecord.put16(0)
        endRecord.put16(0xffff)
        endRecord.put16(0xffff)
        endRecord.put32(0xffff_ffff)
        endRecord.put32(0xffff_ffff)
        endRecord.put16(0)
        try Task.checkCancellation()
        try handle.write(contentsOf: endRecord)

        try Task.checkCancellation()
        completed = true
        return ArchiveCreationResult(added: added, skippedSymlinks: skippedSymlinks, created: created)
    }

    /// Regular files up to this size are DEFLATE-encoded into memory by parallel workers.
    private static let parallelFileLimit: UInt64 = 4 * 1024 * 1024
    /// Upper bound (plus at most one file) of uncompressed bytes encoded in memory per window.
    private static let parallelWindowBytes: UInt64 = 64 * 1024 * 1024
    private static let parallelWindowEntries = 4096

    private struct PlannedZipEntry {
        let url: URL
        let name: String
        let nameData: Data
        let isDirectory: Bool
        /// `lstat` taken while planning; the opened descriptor must still match it.
        let info: stat
        let expectedSize: UInt64
        let parallel: Bool
    }

    /// An entry body already compressed in memory; `crc` is still pre-inverted.
    private struct EncodedZipEntry {
        let data: Data
        let crc: UInt32
        let uncompressedSize: UInt64
    }

    /// Per-window results shared by the parallel encoders; each slot is written once.
    private final class ParallelEncodingState: @unchecked Sendable {
        private let lock = NSLock()
        private var results: [Int: Result<EncodedZipEntry, Error>] = [:]
        private var next = 0
        private var cancelled = false

        func claim(_ count: Int) -> Int? {
            lock.lock(); defer { lock.unlock() }
            guard next < count else { return nil }
            next += 1
            return next - 1
        }

        func store(_ result: Result<EncodedZipEntry, Error>, at index: Int) {
            lock.lock(); defer { lock.unlock() }
            results[index] = result
        }

        /// Worker threads other than the caller have no task context, so the caller's
        /// observation of `Task.isCancelled` is shared with them here.
        func checkCancellation() throws {
            lock.lock(); defer { lock.unlock() }
            if Task.isCancelled { cancelled = true }
            if cancelled { throw CancellationError() }
        }

        func take() -> [Int: Result<EncodedZipEntry, Error>] {
            lock.lock(); defer { lock.unlock() }
            return results
        }
    }

    /// Encodes the window's parallel-eligible entries; keys are window indices.
    private static func encodeInParallel(
        _ window: [PlannedZipEntry],
        workerCount: Int
    ) -> [Int: Result<EncodedZipEntry, Error>] {
        let jobs = window.indices.filter { window[$0].parallel }
        guard !jobs.isEmpty else { return [:] }
        let state = ParallelEncodingState()
        DispatchQueue.concurrentPerform(iterations: min(workerCount, jobs.count)) { _ in
            while let job = state.claim(jobs.count) {
                let index = jobs[job]
                let entry = window[index]
                state.store(Result {
                    try state.checkCancellation()
                    let inputDescriptor = try openValidated(entry)
                    defer { _ = close(inputDescriptor) }
                    var data = Data(capacity: Int(entry.expectedSize) + 64)
                    let totals = try encode(
                        inputDescriptor,
                        deflate: true,
                        checkCancellation: { try state.checkCancellation() },
                        emit: { data.append(contentsOf: $0) },
                        progress: { _ in }
                    )
                    return EncodedZipEntry(data: data, crc: totals.crc, uncompressedSize: totals.uncompressedSize)
                }, at: index)
            }
        }
        return state.take()
    }

    /// Opens a planned regular file, rejecting it if it is no longer the file that was `lstat`ed.
    private static func openValidated(_ entry: PlannedZipEntry) throws -> Int32 {
        let inputDescriptor = open(entry.url.path, O_RDONLY | O_NOFOLLOW)
        guard inputDescriptor >= 0 else {
            throw ZipArchiveError.io(String(cString: strerror(errno)))
        }
        var openedInfo = stat()
        guard fstat(inputDescriptor, &openedInfo) == 0,
              (openedInfo.st_mode & S_IFMT) == S_IFREG,
              openedInfo.st_dev == entry.info.st_dev,
              openedInfo.st_ino == entry.info.st_ino else {
            _ = close(inputDescriptor)
            throw ZipArchiveError.io(String(localized: "Source changed while creating archive.", bundle: .main, comment: "ZIP archive error."))
        }
        return inputDescriptor
    }

    /// Streams a file through CRC32 and optional DEFLATE with bounded buffers, handing output to `emit`.
    /// The returned `crc` is pre-inverted, like the running value callers start at `0xffff_ffff`.
    private static func encode(
        _ inputDescriptor: Int32,
        deflate: Bool,
        checkCancellation: () throws -> Void,
        emit: (UnsafeRawBufferPointer) throws -> Void,
        progress: (UInt64) -> Void
    ) throws -> (crc: UInt32, uncompressedSize: UInt64, compressedSize: UInt64) {
        var crc: UInt32 = 0xffff_ffff
        var uncompressedSize: UInt64 = 0
        var compressedSize: UInt64 = 0
        let bufferSize = 65_536
        let inputBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        let outputBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer {
            inputBuffer.deallocate()
            outputBuffer.deallocate()
        }
        var stream = compression_stream(
            dst_ptr: outputBuffer,
            dst_size: bufferSize,
            src_ptr: UnsafePointer(inputBuffer),
            src_size: 0,
            state: nil
        )
        if deflate {
            guard compression_stream_init(&stream, COMPRESSION_STREAM_ENCODE, COMPRESSION_ZLIB) != COMPRESSION_STATUS_ERROR else {
                throw ZipArchiveError.invalidArchive("cannot initialize deflate encoder")
            }
        }
        defer {
            if deflate {
                compression_stream_destroy(&stream)
            }
        }

        var endReached = false
        var streamEnded = false
        while !endReached || (deflate && !streamEnded) {
            try checkCancellation()
            if !endReached && stream.src_size == 0 {
                let count = try readChunkFromDescriptor(
                    inputDescriptor,
                    into: inputBuffer,
                    count: bufferSize
                )
                endReached = count == 0
                if count > 0 {
                    let inputBytes = UnsafeRawBufferPointer(start: inputBuffer, count: count)
                    crc = CRC32.update(crc, inputBytes)
                    uncompressedSize += UInt64(count)
                }

                if !deflate {
                    if count > 0 {
                        let inputBytes = UnsafeRawBufferPointer(start: inputBuffer, count: count)
                        try emit(inputBytes)
                        compressedSize += UInt64(count)
                    }
                    progress(uncompressedSize)
                    continue
                }
                stream.src_ptr = UnsafePointer(inputBuffer)
                stream.src_size = count
            }

            if deflate {
                stream.dst_ptr = outputBuffer
                stream.dst_size = bufferSize
                let flags = endReached ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
                let status = compression_stream_process(&stream, flags)
                let produced = bufferSize - stream.dst_size
                if produced > 0 {
                    let outputBytes = UnsafeRawBufferPointer(start: outputBuffer, count: produced)
                    try emit(outputBytes)
                    compressedSize += UInt64(produced)
                }
                if status == COMPRESSION_STATUS_ERROR {
                    throw ZipArchiveError.invalidArchive("deflate encoding failed")
                }
                streamEnded = status == COMPRESSION_STATUS_END
                if !streamEnded && stream.src_size == 0 && endReached && produced == 0 {
                    throw ZipArchiveError.invalidArchive("deflate encoder stalled")
                }
            }
            progress(uncompressedSize)
        }
        return (crc, uncompressedSize, compressedSize)
    }

    private static func dataDescriptor(
        crc: UInt32,
        compressedSize: UInt64,
        uncompressedSize: UInt64
    ) -> Data {
        var descriptor = Data()
        descriptor.put32(0x08074b50)
        descriptor.put32(crc)
        descriptor.put64(compressedSize)
        descriptor.put64(uncompressedSize)
        return descriptor
    }

    private static func centralDirectoryEntry(
        name: Data,
        method: UInt16,
        isDirectory: Bool,
        timestamp: (time: UInt16, date: UInt16),
        crc: UInt32,
        compressedSize: UInt64,
        uncompressedSize: UInt64,
        localOffset: UInt64,
        flags: UInt16 = 0x808,
        externalAttributes: UInt32? = nil
    ) -> Data {
        var entry = Data()
        entry.put32(0x02014b50)
        entry.put16(45)
        entry.put16(45)
        entry.put16(flags)
        entry.put16(method)
        entry.put16(timestamp.time)
        entry.put16(timestamp.date)
        entry.put32(crc)
        entry.put32(0xffff_ffff)
        entry.put32(0xffff_ffff)
        entry.put16(UInt16(name.count))
        entry.put16(28)
        entry.put16(0)
        entry.put16(0)
        entry.put16(0)
        entry.put32(externalAttributes ?? (isDirectory ? 0x10 : 0))
        entry.put32(0xffff_ffff)
        entry.append(name)
        entry.put16(1)
        entry.put16(24)
        entry.put64(uncompressedSize)
        entry.put64(compressedSize)
        entry.put64(localOffset)
        return entry
    }

    private static func dosTimestamp(_ date: Date) -> (time: UInt16, date: UInt16) {
        let components = Calendar(identifier: .gregorian)
            .dateComponents(in: TimeZone.current, from: date)
        let year = min(2107, max(1980, components.year ?? 1980))
        let month = min(12, max(1, components.month ?? 1))
        let day = min(31, max(1, components.day ?? 1))
        let hour = min(23, max(0, components.hour ?? 0))
        let minute = min(59, max(0, components.minute ?? 0))
        let second = min(59, max(0, components.second ?? 0))
        let time = UInt16((hour << 11) | (minute << 5) | (second / 2))
        let dosDate = UInt16(((year - 1980) << 9) | (month << 5) | day)
        return (time, dosDate)
    }
}

extension ZipArchiveWriter: ArchiveWriter {
    public static func create(
        from sources: [URL],
        at stagedURL: URL,
        options: ArchivePackOptions,
        progress: (@Sendable (String, UInt64, UInt64) -> Void)?
    ) throws -> ArchiveCreationResult {
        guard options.format == .zip else {
            throw ArchiveProviderError.unsupportedFormat(options.format.rawValue)
        }
        return try create(from: sources, at: stagedURL, method: options.compressionMethod,
                          includeSubdirectories: options.includeSubdirectories, progress: progress)
    }
}

private func readChunkFromDescriptor(
    _ descriptor: Int32,
    into buffer: UnsafeMutablePointer<UInt8>,
    count: Int
) throws -> Int {
    while true {
        let result = read(descriptor, buffer, count)
        if result >= 0 {
            return result
        }
        if errno != EINTR {
            throw ZipArchiveError.io(String(cString: strerror(errno)))
        }
    }
}

private func writeAllToDescriptor(_ descriptor: Int32, bytes: UnsafeRawBufferPointer) throws {
    var written = 0
    while written < bytes.count {
        guard let baseAddress = bytes.baseAddress else {
            throw ZipArchiveError.io("Missing output buffer.")
        }
        let result = write(
            descriptor,
            baseAddress.advanced(by: written),
            bytes.count - written
        )
        if result > 0 {
            written += result
        } else if result < 0 && errno == EINTR {
            continue
        } else {
            throw ZipArchiveError.io(String(cString: strerror(errno)))
        }
    }
}

enum CRC32 {
    /// Advances a pre-inverted running CRC (callers start at `0xffff_ffff` and invert at the end)
    /// using zlib's hardware-accelerated `crc32_z`, which works on non-inverted values.
    static func update(_ crc: UInt32, _ bytes: UnsafeRawBufferPointer) -> UInt32 {
        guard let base = bytes.baseAddress, !bytes.isEmpty else { return crc }
        let updated = zlib.crc32_z(uLong(crc ^ 0xffff_ffff), base.assumingMemoryBound(to: Bytef.self), z_size_t(bytes.count))
        return UInt32(truncatingIfNeeded: updated) ^ 0xffff_ffff
    }
}
private extension Data {
    func u16(_ offset: Int) -> UInt16 {
        UInt16(self[offset]) | UInt16(self[offset + 1]) << 8
    }

    func u32(_ offset: Int) -> UInt32 {
        UInt32(u16(offset)) | UInt32(u16(offset + 2)) << 16
    }

    func u64(_ offset: Int) -> UInt64 {
        UInt64(u32(offset)) | UInt64(u32(offset + 4)) << 32
    }

    mutating func put16(_ value: UInt16) {
        append(UInt8(value & 0xff))
        append(UInt8(value >> 8))
    }

    mutating func put32(_ value: UInt32) {
        put16(UInt16(value & 0xffff))
        put16(UInt16(value >> 16))
    }

    mutating func put64(_ value: UInt64) {
        put32(UInt32(value & 0xffff_ffff))
        put32(UInt32(value >> 32))
    }
}
extension ZipArchiveWriter {
    private struct RewriteEntry {
        let archiveURL: URL
        let entry: ZipEntry
        let path: String
    }

    static func rewrite(
        archiveURL: URL,
        at stagedURL: URL,
        plan: ArchiveMutationPlan,
        progress: (@Sendable (String, UInt64, UInt64) -> Void)?
    ) throws -> ArchiveCreationResult {
        let workingDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("wscommander-zip-rewrite-\(UUID().uuidString)", isDirectory: true)
        return try ArchiveMutator.working(in: workingDirectory, on: stagedURL) { work in
            try work.recording { try rewrite(archiveURL: archiveURL, at: stagedURL, plan: plan, workingDirectory: workingDirectory, progress: progress) }
        }
    }

    /// `workingDirectory` is the caller's work folder; what is created in it is recorded there.
    private static func rewrite(
        archiveURL: URL,
        at stagedURL: URL,
        plan: ArchiveMutationPlan,
        workingDirectory: URL,
        progress: (@Sendable (String, UInt64, UInt64) -> Void)?
    ) throws -> ArchiveCreationResult {
        let original = try ZipArchive(url: archiveURL)
        if let encrypted = original.entries.first(where: \.isEncrypted) {
            throw ArchiveError.encrypted(encrypted.path)
        }

        var handles: [String: FileHandle] = [:]
        let originalHandle = try FileHandle(forReadingFrom: archiveURL)
        handles[archiveURL.standardizedFileURL.path] = originalHandle
        defer { for handle in handles.values { try? handle.close() } }

        var entries: [RewriteEntry] = []
        for entry in original.entries {
            guard !ArchiveMutationPaths.isRemoved(entry.path, paths: plan.removals) else { continue }
            entries.append(RewriteEntry(
                archiveURL: archiveURL,
                entry: entry,
                path: ArchiveMutationPaths.renamed(entry.path, by: plan.renames)
            ))
        }

        var skippedSymlinks: [String] = []
        var additionBytes: Int64 = 0
        for addition in plan.additions {
            try Task.checkCancellation()
            let temporaryArchive = workingDirectory
                .appendingPathComponent("\(UUID().uuidString).zip")
            let creation = try create(
                from: [addition.source],
                at: temporaryArchive,
                method: .deflate,
                includeSubdirectories: addition.includeSubdirectories,
                progress: progress
            )
            skippedSymlinks.append(contentsOf: creation.skippedSymlinks)
            // Read back from the file that was created, not from whatever has its name by now.
            let handle = try StagedEntry.openCreated(temporaryArchive, creation.created)
            let addedArchive = try ZipArchive(url: temporaryArchive)
            guard StagedEntry.identity(at: temporaryArchive) == creation.created else { throw LocalFileOperations.stagedEntryKept(at: temporaryArchive.path) }
            handles[temporaryArchive.standardizedFileURL.path] = handle
            for addedEntry in addedArchive.entries {
                let path = ArchiveMutationPaths.addedPath(addedEntry.path, source: addition.source, destination: addition.path)
                guard !ArchiveMutationPaths.isRemoved(path, paths: addition.excludedPaths) else { continue }
                if !addedEntry.isDirectory && !addedEntry.isSymlink {
                    additionBytes = FileOperationProgress.addingBytes(additionBytes, Int64(clamping: addedEntry.uncompressedSize))
                }
                entries.append(RewriteEntry(archiveURL: temporaryArchive, entry: addedEntry, path: path))
            }
        }

        for directory in plan.directories {
            try Task.checkCancellation()
            let root = workingDirectory.appendingPathComponent("directory-\(UUID().uuidString)", isDirectory: true)
            let emptyDirectory = root.appendingPathComponent("empty-directory", isDirectory: true)
            try StagedEntry.createFolders(to: emptyDirectory, below: workingDirectory)
            let temporaryArchive = root.appendingPathComponent("directory.zip")
            let creation = try create(from: [emptyDirectory], at: temporaryArchive, method: .store,
                                      includeSubdirectories: false, progress: nil)
            let handle = try StagedEntry.openCreated(temporaryArchive, creation.created)
            let addedArchive = try ZipArchive(url: temporaryArchive)
            guard StagedEntry.identity(at: temporaryArchive) == creation.created else { throw LocalFileOperations.stagedEntryKept(at: temporaryArchive.path) }
            handles[temporaryArchive.standardizedFileURL.path] = handle
            for addedEntry in addedArchive.entries {
                entries.append(RewriteEntry(
                    archiveURL: temporaryArchive,
                    entry: addedEntry,
                    path: directory.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/"
                ))
            }
        }

        var uniquePaths = Set<String>()
        for entry in entries {
            guard uniquePaths.insert(entry.path).inserted else {
                throw ArchiveError.conflict(entry.path)
            }
        }

        let descriptor = open(stagedURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw CorePOSIXError(code: errno, path: stagedURL.path) }
        let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        let created = StagedEntry.identity(of: descriptor)
        var completed = false
        defer {
            // An unfinished archive is removed while its name still holds the file created here.
            if !completed { StagedEntry.unlink(stagedURL, createdBy: descriptor) }
            try? output.close()
        }

        var centralDirectory: [Data] = []
        var writtenPaths: [String] = []
        for rewriteEntry in entries {
            try Task.checkCancellation()
            guard let input = handles[rewriteEntry.archiveURL.standardizedFileURL.path] else {
                throw ZipArchiveError.io("Missing archive input handle.")
            }
            let localOffset = try output.offset()
            let flags = try copyLocalRecord(from: input, entry: rewriteEntry.entry, path: rewriteEntry.path, to: output)
            let name = Data(rewriteEntry.path.utf8)
            let timestamp = dosTimestamp(rewriteEntry.entry.modificationDate ?? Date(timeIntervalSince1970: 0))
            centralDirectory.append(centralDirectoryEntry(
                name: name,
                method: rewriteEntry.entry.method,
                isDirectory: rewriteEntry.entry.isDirectory,
                timestamp: timestamp,
                crc: rewriteEntry.entry.crc32,
                compressedSize: rewriteEntry.entry.compressedSize,
                uncompressedSize: rewriteEntry.entry.uncompressedSize,
                localOffset: localOffset,
                flags: flags,
                externalAttributes: rewriteEntry.entry.externalAttributes
            ))
            writtenPaths.append(rewriteEntry.path)
            progress?(rewriteEntry.path, rewriteEntry.entry.uncompressedSize, rewriteEntry.entry.uncompressedSize)
        }

        let centralOffset = try output.offset()
        for record in centralDirectory {
            try Task.checkCancellation()
            try output.write(contentsOf: record)
        }
        let centralEnd = try output.offset()
        try writeEndRecords(count: UInt64(centralDirectory.count), offset: centralOffset,
                            size: centralEnd - centralOffset, to: output)
        try output.synchronize()
        completed = true
        return ArchiveCreationResult(added: writtenPaths, skippedSymlinks: skippedSymlinks, created: created,
                                     additionBytes: additionBytes)
    }

    private static func copyLocalRecord(
        from input: FileHandle,
        entry: ZipEntry,
        path: String,
        to output: FileHandle
    ) throws -> UInt16 {
        let header = try readRange(input, offset: entry.localOffset, count: 30)
        guard header.u32(0) == 0x04034b50 else {
            throw ZipArchiveError.invalidArchive("bad local header")
        }
        let originalFlags = header.u16(6)
        guard originalFlags & 1 == 0 else { throw ArchiveError.encrypted(entry.path) }
        let originalNameLength = Int(header.u16(26))
        let extraLength = Int(header.u16(28))
        let nameOffset = entry.localOffset.addingReportingOverflow(30)
        guard !nameOffset.overflow else { throw ZipArchiveError.invalidArchive("local header offset overflow") }
        let extraOffset = nameOffset.partialValue.addingReportingOverflow(UInt64(originalNameLength))
        guard !extraOffset.overflow else { throw ZipArchiveError.invalidArchive("local name offset overflow") }
        let originalName = try readRange(input, offset: nameOffset.partialValue, count: originalNameLength)
        let extra = try readRange(input, offset: extraOffset.partialValue, count: extraLength)
        let newName = Data(path.utf8)
        guard newName.count <= Int(UInt16.max) else {
            throw ZipArchiveError.invalidArchive("filename too long")
        }
        let rewrittenName = originalName != newName
        var flags = originalFlags
        var localHeader = header
        if rewrittenName {
            flags |= 0x0800
            localHeader[6] = UInt8(flags & 0xff)
            localHeader[7] = UInt8(flags >> 8)
            localHeader[26] = UInt8(newName.count & 0xff)
            localHeader[27] = UInt8((newName.count >> 8) & 0xff)
            try output.write(contentsOf: localHeader)
            try output.write(contentsOf: newName)
            try output.write(contentsOf: extra)
        } else {
            try output.write(contentsOf: header)
            try output.write(contentsOf: originalName)
            try output.write(contentsOf: extra)
        }

        let dataOffsetResult = extraOffset.partialValue.addingReportingOverflow(UInt64(extraLength))
        guard !dataOffsetResult.overflow else { throw ZipArchiveError.invalidArchive("compressed data offset overflow") }
        let dataOffset = dataOffsetResult.partialValue
        let dataEnd = dataOffset.addingReportingOverflow(entry.compressedSize)
        guard !dataEnd.overflow else { throw ZipArchiveError.invalidArchive("compressed data bounds overflow") }
        let sourceSize = try input.seekToEnd()
        guard dataEnd.partialValue <= sourceSize else { throw ZipArchiveError.invalidArchive("entry bounds") }
        try copyRange(input, offset: dataOffset, count: entry.compressedSize, to: output)
        let descriptorOffset = dataEnd.partialValue
        if originalFlags & 0x0008 != 0 {
            let descriptorPrefix = try readRange(input, offset: descriptorOffset, count: 4)
            let hasSignature = descriptorPrefix.u32(0) == 0x08074b50
            let zip64 = header.u32(18) == UInt32.max || header.u32(22) == UInt32.max
                || entry.compressedSize > UInt64(UInt32.max) || entry.uncompressedSize > UInt64(UInt32.max)
            let descriptorSize: UInt64 = UInt64((hasSignature ? 4 : 0) + 4 + (zip64 ? 16 : 8))
            let descriptorEnd = descriptorOffset.addingReportingOverflow(descriptorSize)
            guard !descriptorEnd.overflow, descriptorEnd.partialValue <= sourceSize else {
                throw ZipArchiveError.invalidArchive("truncated data descriptor")
            }
            try copyRange(input, offset: descriptorOffset, count: descriptorSize, to: output)
        }
        return flags
    }

    private static func readRange(_ handle: FileHandle, offset: UInt64, count: Int) throws -> Data {
        try handle.seek(toOffset: offset)
        let data = try handle.read(upToCount: count) ?? Data()
        guard data.count == count else { throw ZipArchiveError.invalidArchive("truncated local record") }
        return data
    }

    private static func copyRange(_ input: FileHandle, offset: UInt64, count: UInt64, to output: FileHandle) throws {
        try input.seek(toOffset: offset)
        var remaining = count
        while remaining > 0 {
            try Task.checkCancellation()
            let requested = Int(min(UInt64(256 * 1024), remaining))
            let chunk = try input.read(upToCount: requested) ?? Data()
            guard !chunk.isEmpty else { throw ZipArchiveError.invalidArchive("truncated compressed data") }
            try output.write(contentsOf: chunk)
            remaining -= UInt64(chunk.count)
        }
    }


    private static func writeEndRecords(count: UInt64, offset: UInt64, size: UInt64, to output: FileHandle) throws {
        let endOffset = try output.offset()
        var zip64 = Data()
        zip64.put32(0x06064b50)
        zip64.put64(44)
        zip64.put16(45)
        zip64.put16(45)
        zip64.put32(0)
        zip64.put32(0)
        zip64.put64(count)
        zip64.put64(count)
        zip64.put64(size)
        zip64.put64(offset)
        try output.write(contentsOf: zip64)

        var locator = Data()
        locator.put32(0x07064b50)
        locator.put32(0)
        locator.put64(endOffset)
        locator.put32(1)
        try output.write(contentsOf: locator)

        var endRecord = Data()
        endRecord.put32(0x06054b50)
        endRecord.put16(0)
        endRecord.put16(0)
        endRecord.put16(0xffff)
        endRecord.put16(0xffff)
        endRecord.put32(UInt32.max)
        endRecord.put32(UInt32.max)
        endRecord.put16(0)
        try output.write(contentsOf: endRecord)
    }
}
