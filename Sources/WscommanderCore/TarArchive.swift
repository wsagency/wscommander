import Darwin
import Foundation

public enum TarArchiveError: Error, LocalizedError, Sendable {
    case invalidArchive(String)
    case unsafePath(String)
    case unsupportedEntry(String)
    case conflict(String)
    case io(String)

    public var errorDescription: String? {
        switch self {
        case .invalidArchive(let reason): String(localized: "Invalid TAR archive: \(reason)", bundle: .main, comment: "TAR archive error.")
        case .unsafePath(let path): String(localized: "Unsafe TAR entry path: \(path)", bundle: .main, comment: "TAR archive error.")
        case .unsupportedEntry(let path): String(localized: "Unsupported TAR entry: \(path)", bundle: .main, comment: "TAR archive error.")
        case .conflict(let path): String(localized: "Duplicate TAR entry: \(path)", bundle: .main, comment: "TAR archive error.")
        case .io(let message): message
        }
    }
}

public struct TarEntry: Sendable, Equatable {
    public let path: String
    public let size: UInt64
    public let modificationDate: Date?
    public let isDirectory: Bool
    public let isSymlink: Bool
    public let dataOffset: UInt64
    public let linkTarget: String?
    public let linkType: UInt8?

    public init(
        path: String,
        size: UInt64,
        modificationDate: Date?,
        isDirectory: Bool,
        isSymlink: Bool,
        dataOffset: UInt64,
        linkTarget: String? = nil,
        linkType: UInt8? = nil
    ) {
        self.path = path
        self.size = size
        self.modificationDate = modificationDate
        self.isDirectory = isDirectory
        self.isSymlink = isSymlink
        self.dataOffset = dataOffset
        self.linkTarget = linkTarget
        self.linkType = linkType
    }
}

/// A random-access index over an uncompressed POSIX TAR archive.
public struct TarArchive: Sendable {
    public let url: URL
    public let entries: [TarEntry]
    private let archiveSize: UInt64

    /// The most a GNU long name or long link record may hold. It is read into memory whole,
    /// and no file system takes a path of this length (`PATH_MAX` is 1024).
    static let longNameLimit: UInt64 = 1024 * 1024
    /// The most a PAX extended header may hold. It is read into memory whole; this leaves
    /// room for the extended attributes that tar on other systems stores there.
    static let paxHeaderLimit: UInt64 = 8 * 1024 * 1024
    /// The PAX records the reader uses.
    private static let paxKeys: Set<String> = ["path", "linkpath", "size", "mtime"]
    /// The longest path, or link target, an entry may have, in bytes. No system that writes
    /// TAR archives has a file with a longer one: `PATH_MAX` is 1024 on macOS and 4096 on
    /// Linux, the largest among them. A longer one cannot be created here either, and it is
    /// refused when it is read, before anything is kept of it: a record a global PAX header
    /// gives once counts for every entry that follows it.
    static let pathLimit = 4096
    /// The most all paths and link targets of an index may hold together, in bytes. The index
    /// is kept in memory, and an entry costs the archive 512 bytes while its path can be eight
    /// times that; in a compressed archive those 512 bytes are a few. 256 MiB is a million
    /// entries, the most a decompressed archive may have, with paths of 255 bytes, the
    /// longest name a folder takes, on average.
    static let indexPathBytesLimit = 256 * 1024 * 1024

    public init(url: URL) throws {
        self.url = url
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        archiveSize = try handle.seekToEnd()
        entries = try Self.readEntries(from: handle, size: archiveSize)
    }

    /// Indexes the TAR in a file the caller holds open. `url` only names it; nothing is read
    /// by that path, and the entries are extracted through the same descriptor
    /// (`extract(_:from:to:conflict:progress:)`).
    /// `entryLimit` bounds the index, which is held in memory: a file that was decompressed
    /// for this can hold many more headers than the archive it came from has bytes.
    init(reading handle: FileHandle, url: URL, entryLimit: Int? = nil, indexPathBytesLimit: Int = TarArchive.indexPathBytesLimit) throws {
        self.url = url
        archiveSize = try handle.seekToEnd()
        entries = try Self.readEntries(from: handle, size: archiveSize, entryLimit: entryLimit, indexPathBytesLimit: indexPathBytesLimit)
    }

    public func children(of path: String) -> [TarEntry] {
        let prefix = path.isEmpty ? "" : path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/"
        var immediate: [String: TarEntry] = [:]
        for entry in entries where entry.path.hasPrefix(prefix) {
            let remainder = String(entry.path.dropFirst(prefix.count))
            guard !remainder.isEmpty else { continue }
            let component = remainder.split(separator: "/").first.map(String.init) ?? remainder
            let childPath = prefix + component
            if remainder == component || remainder == component + "/" {
                immediate[component] = entry
            } else if immediate[component] == nil {
                immediate[component] = TarEntry(path: childPath + "/", size: 0, modificationDate: nil,
                                                isDirectory: true, isSymlink: false, dataOffset: 0)
            }
        }
        return immediate.values.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    public func extract(
        _ selected: [TarEntry]?,
        to destination: URL,
        conflict: ArchiveConflictPolicy,
        progress: (@Sendable (String, UInt64, UInt64) -> Void)?
    ) throws -> ArchiveExtractionResult {
        let sourceDescriptor = open(url.path, O_RDONLY | O_CLOEXEC)
        guard sourceDescriptor >= 0 else { throw CorePOSIXError(code: errno, path: url.path) }
        defer { _ = close(sourceDescriptor) }
        return try extract(selected, from: sourceDescriptor, to: destination, conflict: conflict,
                           lease: ExpansionBudget.outputLease(for: url), progress: progress)
    }

    /// Extracts from the archive file `sourceDescriptor` holds open, which is the file the
    /// entries were indexed from. With `lease`, every piece is asked for before it is written
    /// (`ExpansionBudget`): what is extracted is a copy of the archive's data, on the volume
    /// of `destination`.
    func extract(
        _ selected: [TarEntry]?,
        from sourceDescriptor: Int32,
        to destination: URL,
        conflict: ArchiveConflictPolicy,
        lease: ExpansionBudget.Lease?,
        progress: (@Sendable (String, UInt64, UInt64) -> Void)?
    ) throws -> ArchiveExtractionResult {
        let chosen = selected ?? entries
        try ArchiveStagingDirectory.prepare(destination)
        let root = destination.standardizedFileURL
        var extracted: [String] = []
        var skipped: [String] = []
        var seen = Set<String>()

        for entry in chosen {
            try Task.checkCancellation()
            let path = try Self.safeRelative(entry.path)
            guard !path.isEmpty else { continue }
            guard seen.insert(path).inserted else { throw TarArchiveError.conflict(path) }
            guard !entry.isSymlink else { throw TarArchiveError.unsupportedEntry(entry.path) }
            let target = root.appendingPathComponent(path)
            guard target.standardizedFileURL.path == root.path || target.standardizedFileURL.path.hasPrefix(root.path + "/") else {
                throw TarArchiveError.unsafePath(entry.path)
            }
            if entry.isDirectory {
                try StagedEntry.createFolders(to: target, below: root)
                extracted.append(entry.path)
                progress?(entry.path, entry.size, entry.size)
                continue
            }
            let parent = target.deletingLastPathComponent()
            try StagedEntry.createFolders(to: parent, below: root)
            var existing = stat()
            if lstat(target.path, &existing) == 0 {
                switch conflict {
                case .skip:
                    skipped.append(entry.path)
                    continue
                case .replace:
                    try FileManager.default.removeItem(at: target)
                case .fail:
                    throw TarArchiveError.conflict(entry.path)
                }
            } else if errno != ENOENT {
                throw CorePOSIXError(code: errno, path: target.path)
            }
            let outputDescriptor = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard outputDescriptor >= 0 else { throw CorePOSIXError(code: errno, path: target.path) }
            defer { _ = close(outputDescriptor) }
            StagedEntry.created(StagedEntry.identity(of: outputDescriptor))
            do {
                try Self.copyData(from: sourceDescriptor, offset: entry.dataOffset, size: entry.size,
                                  to: outputDescriptor, path: entry.path, lease: lease, progress: progress)
            } catch {
                // Removed while its name still holds the file created here.
                StagedEntry.unlink(target, createdBy: outputDescriptor)
                throw error
            }
            // The time is set through the descriptor that created the file. Its path may hold
            // another entry by now, a symbolic link among them, whose time a call by path would change.
            if let date = entry.modificationDate {
                let whole = date.timeIntervalSince1970.rounded(.down)
                let modified = timespec(tv_sec: Int(whole), tv_nsec: Int((date.timeIntervalSince1970 - whole) * 1_000_000_000))
                var times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)), modified]
                _ = futimens(outputDescriptor, &times)
            }
            extracted.append(entry.path)
        }
        return ArchiveExtractionResult(extracted: extracted, skipped: skipped)
    }

    private static func readEntries(from handle: FileHandle, size: UInt64, entryLimit: Int? = nil,
                                    indexPathBytesLimit: Int = TarArchive.indexPathBytesLimit) throws -> [TarEntry] {
        var result: [TarEntry] = []
        var pathBytes = 0
        var offset: UInt64 = 0
        var pendingLongName: String?
        var globalPAX: [String: String] = [:]
        var localPAX: [String: String] = [:]
        while offset + 512 <= size {
            try Task.checkCancellation()
            try handle.seek(toOffset: offset)
            guard let block = try handle.read(upToCount: 512), block.count == 512 else { break }
            if block.allSatisfy({ $0 == 0 }) { break }
            try validateChecksum(block)
            let headerName = field(block, 0, 100)
            let prefix = field(block, 345, 155)
            let headerPath = prefix.isEmpty ? headerName : prefix + "/" + headerName
            let rawSize = try number(block, 124, 12)
            let dataOffset = offset + 512
            let type = block[156]
            var effectivePAX = globalPAX
            effectivePAX.merge(localPAX, uniquingKeysWith: { _, local in local })
            // A record that is read into memory whole is as long as its header says, and no
            // longer than its kind may be. A PAX `size` gives the length of an entry's data
            // in the archive in place of the header's field, so the next header follows that
            // data: two entries never share bytes, and an archive extracts to no more than it holds.
            let recordLimit: UInt64? = switch type {
            case 76, 75: longNameLimit
            case 120, 103: paxHeaderLimit
            default: nil
            }
            let dataSize = recordLimit == nil ? effectivePAX["size"].flatMap(UInt64.init) ?? rawSize : rawSize
            guard dataSize <= size - min(size, dataOffset) else { throw TarArchiveError.invalidArchive("entry extends past end of file") }
            if let recordLimit, dataSize > recordLimit {
                throw TarArchiveError.invalidArchive(type == 76 || type == 75 ? "long name record is too large" : "pax header is too large")
            }
            let paddedSize = ((dataSize + 511) / 512) * 512
            guard dataOffset <= size, paddedSize <= size - dataOffset else {
                throw TarArchiveError.invalidArchive("truncated entry data")
            }
            let metadata = recordLimit == nil ? Data() : try readData(from: handle, offset: dataOffset, size: dataSize)
            switch type {
            case 0, 48, 53, 50, 49, 55:
                var path = effectivePAX["path"] ?? pendingLongName ?? headerPath
                // Before a copy of it is made: a path that no file can have.
                try requirePossiblePath(path)
                if path.hasPrefix("./") { path.removeFirst(2) }
                let safePath = try safeRelative(path)
                if let entryLimit, result.count >= entryLimit {
                    throw TarArchiveError.invalidArchive("more than \(entryLimit) entries")
                }
                let directory = type == 53 || path.hasSuffix("/")
                let symlink = type == 50 || type == 49
                let linkTarget = symlink ? (effectivePAX["linkpath"] ?? field(block, 157, 100)) : nil
                // What the index keeps of this entry, with what it keeps of the others.
                pathBytes += safePath.utf8.count + (linkTarget?.utf8.count ?? 0)
                guard pathBytes <= indexPathBytesLimit else {
                    throw TarArchiveError.invalidArchive("the entry names are too long together")
                }
                // A PAX `mtime` (decimal, with a fraction) comes before the header's field.
                let mtime = effectivePAX["mtime"].flatMap { Double($0) } ?? headerTime(block)
                let date = mtime.flatMap { $0.isFinite && $0.magnitude < 9e18 ? Date(timeIntervalSince1970: $0) : nil }
                result.append(TarEntry(path: safePath + (directory && !safePath.isEmpty ? "/" : ""),
                                       size: directory || symlink ? 0 : dataSize,
                                       modificationDate: date,
                                       isDirectory: directory,
                                       isSymlink: symlink,
                                       dataOffset: dataOffset,
                                       linkTarget: linkTarget,
                                       linkType: symlink ? type : nil))
                pendingLongName = nil
                localPAX.removeAll(keepingCapacity: true)
            case 76:
                let name = metadata.prefix { $0 != 0 && $0 != 10 }
                guard name.count <= pathLimit else { throw TarArchiveError.invalidArchive("entry path is too long") }
                pendingLongName = String(data: name, encoding: .utf8)
            case 120:
                localPAX = try parsePAX(metadata)
            case 103:
                globalPAX.merge(try parsePAX(metadata), uniquingKeysWith: { _, new in new })
            default:
                if type != 75 { throw TarArchiveError.unsupportedEntry(headerPath) }
            }

            offset = dataOffset + paddedSize
        }
        return result
    }

    private static func field(_ data: Data, _ offset: Int, _ length: Int) -> String {
        guard offset + length <= data.count else { return "" }
        let bytes = data[offset..<(offset + length)].prefix { $0 != 0 }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func number(_ data: Data, _ offset: Int, _ length: Int) throws -> UInt64 {
        guard offset + length <= data.count else { throw TarArchiveError.invalidArchive("truncated numeric field") }
        let bytes = Array(data[offset..<(offset + length)])
        if bytes[0] & 0x80 != 0 { throw TarArchiveError.invalidArchive("base-256 numeric fields are unsupported") }
        let text = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return 0 }
        guard text.utf8.allSatisfy({ $0 >= 48 && $0 <= 55 }),
              let value = UInt64(text, radix: 8) else {
            throw TarArchiveError.invalidArchive("invalid octal field")
        }
        return value
    }

    /// The header's modification time in seconds since 1970. POSIX ustar writes octal digits.
    /// GNU tar writes a time that does not fit them as a big-endian binary number (base-256):
    /// the first byte is 0x80 for a positive number and 0xff for a negative one, in two's
    /// complement. Nil when the field holds neither.
    private static func headerTime(_ block: Data) -> Double? {
        let bytes = Array(block[136..<148])
        guard bytes[0] & 0x80 != 0 else {
            return (try? number(block, 136, 12)).map { Double($0) }
        }
        // The low eight bytes are the number; the ones above them only extend its sign.
        let negative = bytes[0] == 0xff
        guard negative || bytes[0] == 0x80, bytes[1..<4].allSatisfy({ $0 == (negative ? 0xff : 0) }),
              (bytes[4] & 0x80 != 0) == negative else { return nil }
        return Double(Int64(bitPattern: bytes[4...].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }))
    }

    private static func validateChecksum(_ block: Data) throws {
        let stored = try number(block, 148, 8)
        let sum = block.enumerated().reduce(UInt64(0)) { partial, element in
            partial + (element.offset >= 148 && element.offset < 156 ? 32 : UInt64(element.element))
        }
        guard stored == sum else { throw TarArchiveError.invalidArchive("header checksum mismatch") }
    }

    private static func readData(from handle: FileHandle, offset: UInt64, size: UInt64) throws -> Data {
        guard size <= UInt64(Int.max) else { throw TarArchiveError.invalidArchive("metadata record is too large") }
        try handle.seek(toOffset: offset)
        return try handle.read(upToCount: Int(size)) ?? Data()
    }

    private static func parsePAX(_ data: Data) throws -> [String: String] {
        var attributes: [String: String] = [:]
        var offset = 0
        while offset < data.count {
            guard let space = data[offset...].firstIndex(of: 32),
                  let length = Int(String(decoding: data[offset..<space], as: UTF8.self)),
                  length > 0, offset + length <= data.count else {
                throw TarArchiveError.invalidArchive("malformed pax record")
            }
            let payloadStart = space + 1
            let payloadEnd = offset + length - 1
            guard payloadStart < payloadEnd, let equals = data[payloadStart..<payloadEnd].firstIndex(of: 61) else {
                throw TarArchiveError.invalidArchive("malformed pax attribute")
            }
            let key = String(decoding: data[payloadStart..<equals], as: UTF8.self)
            // Only what the reader uses is kept: a global header's records stay for the whole archive.
            if paxKeys.contains(key) {
                // A path is refused here, before it is kept: every entry that follows a global
                // header would be given a copy of it.
                guard payloadEnd - (equals + 1) <= pathLimit || (key != "path" && key != "linkpath") else {
                    throw TarArchiveError.invalidArchive("entry path is too long")
                }
                attributes[key] = String(decoding: data[(equals + 1)..<payloadEnd], as: UTF8.self)
            }
            offset += length
        }
        return attributes
    }

    private static func requirePossiblePath(_ path: String) throws {
        guard path.utf8.count <= pathLimit else { throw TarArchiveError.invalidArchive("entry path is too long") }
    }

    private static func safeRelative(_ path: String) throws -> String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0"), !parts.contains("..") else {
            throw TarArchiveError.unsafePath(path)
        }
        return parts.filter { !$0.isEmpty && $0 != "." }.joined(separator: "/")
    }

    private static func copyData(from source: Int32, offset: UInt64, size: UInt64, to destination: Int32,
                                 path: String, lease: ExpansionBudget.Lease?,
                                 progress: (@Sendable (String, UInt64, UInt64) -> Void)?) throws {
        var copied: UInt64 = 0
        var buffer = [UInt8](repeating: 0, count: 256 * 1024)
        while copied < size {
            try Task.checkCancellation()
            let requested = min(UInt64(buffer.count), size - copied)
            let count = pread(source, &buffer, Int(requested), off_t(offset + copied))
            guard count > 0 else { throw TarArchiveError.io(String(localized: "Unexpected end of TAR entry: \(path)", bundle: .main, comment: "TAR archive error.")) }
            try lease?.admit(count, into: destination)
            var written = 0
            while written < count {
                let amount = buffer.withUnsafeBytes { bytes in
                    write(destination, bytes.baseAddress!.advanced(by: written), count - written)
                }
                guard amount > 0 else { throw CorePOSIXError(code: errno, path: path) }
                written += amount
            }
            copied += UInt64(count)
            progress?(path, copied, size)
        }
    }
}

extension TarArchive: ArchiveReader {}

