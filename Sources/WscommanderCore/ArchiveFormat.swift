import Foundation

/// An archive or compressed-stream container recognized from its contents.
public enum ArchiveFormat: String, Sendable, CaseIterable {
    case zip
    case tar
    case tarGzip
    case tarXZ
    case tarBzip2
    case gzip
    case xz
    case bzip2
    case sevenZip
    case rar
    case rar5
    case iso9660
    case cab
    case lzh
    case xar
    case cpio
    case ar

    /// Detects a format from leading bytes, using a filename extension only when bytes are ambiguous.
    public static func detect(data: Data, fileExtension: String = "") -> ArchiveFormat? {
        let bytes = [UInt8](data.prefix(32_774))
        let extensionHint = fileExtension.lowercased()
        func starts(_ signature: [UInt8]) -> Bool {
            bytes.count >= signature.count && bytes.starts(with: signature)
        }
        if starts([0x50, 0x4b, 0x03, 0x04]) || starts([0x50, 0x4b, 0x05, 0x06]) || starts([0x50, 0x4b, 0x07, 0x08]) {
            return .zip
        }
        if starts([0x1f, 0x8b]) {
            return ["tgz", "tar.gz"].contains(extensionHint) ? .tarGzip : .gzip
        }
        if starts([0xfd, 0x37, 0x7a, 0x58, 0x5a, 0x00]) {
            return ["txz", "tar.xz"].contains(extensionHint) ? .tarXZ : .xz
        }
        if starts([0x42, 0x5a, 0x68]) {
            return ["tbz", "tbz2", "tar.bz2"].contains(extensionHint) ? .tarBzip2 : .bzip2
        }
        if starts([0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c]) { return .sevenZip }
        if starts([0x52, 0x61, 0x72, 0x21, 0x1a, 0x07, 0x01, 0x00]) { return .rar5 }
        if starts([0x52, 0x61, 0x72, 0x21, 0x1a, 0x07, 0x00]) { return .rar }
        if bytes.count >= 262, Array(bytes[257..<262]) == Array("ustar".utf8) { return .tar }
        if starts([0x30, 0x37, 0x30, 0x37, 0x30, 0x31])
            || starts([0x30, 0x37, 0x30, 0x37, 0x30, 0x32])
            || starts([0x30, 0x37, 0x30, 0x37, 0x30, 0x37]) { return .cpio }
        if starts([0x21, 0x3c, 0x61, 0x72, 0x63, 0x68, 0x3e, 0x0a]) { return .ar }
        if starts([0x78, 0x61, 0x72, 0x21]) { return .xar }
        if starts([0x4d, 0x53, 0x43, 0x46]) { return .cab }
        if bytes.count >= 0x8006, String(bytes: bytes[0x8001..<0x8006], encoding: .ascii) == "CD001" { return .iso9660 }
        if bytes.count >= 7, String(bytes: bytes[2..<7], encoding: .ascii)?.hasPrefix("-lh") == true { return .lzh }

        switch extensionHint.trimmingCharacters(in: CharacterSet(charactersIn: ".")) {
        case "zip": return .zip
        case "tar": return .tar
        case "gz", "gzip": return .gzip
        case "tgz", "tar.gz": return .tarGzip
        case "xz": return .xz
        case "txz", "tar.xz": return .tarXZ
        case "bz2": return .bzip2
        case "tbz", "tbz2", "tar.bz2": return .tarBzip2
        case "7z": return .sevenZip
        case "rar": return .rar
        case "iso": return .iso9660
        case "cab": return .cab
        case "lzh", "lha": return .lzh
        case "xar": return .xar
        case "cpio": return .cpio
        case "ar", "a": return .ar
        default: return nil
        }
    }

    /// Detects an archive by reading its signature range and consulting the extension as a tiebreaker.
    public static func detect(at url: URL) throws -> ArchiveFormat? {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let prefix = try handle.read(upToCount: 32_774) ?? Data()
        let name = url.lastPathComponent.lowercased()
        let extensionHint = [".tar.gz", ".tar.xz", ".tar.bz2"].first(where: { name.hasSuffix($0) })
            .map { String($0.dropFirst()) } ?? url.pathExtension.lowercased()
        return detect(data: prefix, fileExtension: extensionHint)
    }

    public static func isArchiveFilename(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        return [".zip", ".tar", ".tar.gz", ".tgz", ".tar.xz", ".txz", ".tar.bz2",
                ".tbz", ".tbz2", ".gz", ".xz", ".bz2", ".7z", ".rar", ".iso", ".cab",
                ".lzh", ".lha", ".xar", ".cpio", ".ar"]
            .contains(where: name.hasSuffix)
    }

    public var isWritable: Bool {
        switch self {
        case .zip, .tar, .tarGzip, .tarXZ, .tarBzip2: true
        case .gzip, .xz, .bzip2, .sevenZip, .rar, .rar5, .iso9660, .cab, .lzh, .xar, .cpio, .ar: false
        }
    }
}

/// Compression method requested from an archive writer.
public enum ArchiveCompressionMethod: Sendable {
    /// Stores source bytes without compression.
    case store
    /// Compresses source bytes with DEFLATE.
    case deflate
}
/// Errors shared by archive readers that are not specific to ZIP records.
public enum ArchiveError: Error, LocalizedError, Sendable {
    case encrypted(String)
    case invalidArchive(String)
    case conflict(String)

    public var errorDescription: String? {
        switch self {
        case .encrypted(let path):
            "Encrypted archive content is not supported: \(path)"
        case .invalidArchive(let message):
            "Invalid archive: \(message)"
        case .conflict(let path):
            "Archive output already exists: \(path)"
        }
    }
}

/// A read-only view of archive metadata with safe extraction into a caller-owned staging directory.
public protocol ArchiveReader: Sendable {
    associatedtype Entry: Sendable

    var entries: [Entry] { get }
    func children(of path: String) -> [Entry]
    func extract(
        _ selected: [Entry]?,
        to destination: URL,
        conflict: ArchiveConflictPolicy,
        progress: (@Sendable (String, UInt64, UInt64) -> Void)?
    ) throws -> ArchiveExtractionResult
}

/// A writer that creates an archive at a caller-provided staged URL.
public protocol ArchiveWriter {
    associatedtype Options: Sendable

    static func create(
        from sources: [URL],
        at stagedURL: URL,
        options: Options,
        progress: (@Sendable (String, UInt64, UInt64) -> Void)?
    ) throws -> ArchiveCreationResult
}
