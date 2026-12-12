import Darwin
import Foundation
import UniformTypeIdentifiers

/// A snapshot for a single local inspector. Actions never re-resolve the pane selection.
public struct LocalItemInfo: Sendable {
    public let url: URL
    public let attributes: FileAttributeSnapshot
    public let owner: String
    public let group: String
    public let dateAdded: Date?
    public let contentType: UTType?
    public let renameSource: InteractiveRenameSource?
    private let version: LocalFileOperations.EntryVersion

    public var isRegularFile: Bool { version.isRegularFile }
    public var isDirectory: Bool { version.info.st_mode & S_IFMT == S_IFDIR }
    public var bytes: Int64 { version.info.st_size }
    public var allocated: Int64 { version.info.st_blocks * 512 }
    public let canChangeFlags: Bool

    public init(entry: PaneEntry, allowingRename: Bool, replacing previous: LocalItemInfo? = nil) async throws {
        guard case .local(let url) = entry.reference,
              let version = try LocalFileOperations().entryVersion(at: url) else { throw CorePOSIXError(ENOENT) }
        if let previous, !previous.version.matchesIdentity(version) { throw CorePOSIXError(ESTALE) }
        let kind: PaneEntryKind = switch version.info.st_mode & S_IFMT {
        case S_IFDIR: .directory
        case S_IFLNK: .symbolicLink
        default: .file
        }
        guard kind == entry.kind, entry.localIdentity.map({ $0 == LocalListingIdentity(version.info) }) ?? true else {
            throw CorePOSIXError(ESTALE)
        }
        // Providers without a stable identity can supply metadata, never edit authority.
        let identified = entry.localIdentity != nil
        if version.isRegularFile {
            if let size = entry.size, size != UInt64(clamping: version.info.st_size) { throw CorePOSIXError(ESTALE) }
            let time = version.info.st_mtimespec
            let modified = Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1_000_000_000)
            if let listed = entry.modifiedAt, listed != modified { throw CorePOSIXError(ESTALE) }
        }
        self.url = url
        self.version = version
        attributes = try FileAttributesEditing.read(url)
        let names = try? FileManager.default.attributesOfItem(atPath: url.path)
        owner = names?[.ownerAccountName] as? String ?? String(version.info.st_uid)
        group = names?[.groupOwnerAccountName] as? String ?? String(version.info.st_gid)
        let resources = attributes.isSymbolicLink ? nil : try? url.resourceValues(forKeys: [.addedToDirectoryDateKey, .contentTypeKey])
        dateAdded = resources?.addedToDirectoryDate
        contentType = resources?.contentType
        canChangeFlags = identified && FileAttributesEditing.canChangeFlags(at: url, expected: version)
        if identified, allowingRename, !attributes.isLocked, !attributes.isSymbolicLink,
           version.info.st_flags & UInt32(SF_IMMUTABLE) == 0,
           FileManager.default.isWritableFile(atPath: url.deletingLastPathComponent().path) {
            let source = try? await InteractiveRenameSource(capturing: entry)
            if let captured = source?.localVersion, !version.matches(captured) { throw CorePOSIXError(ESTALE) }
            renameSource = source
        } else {
            renameSource = nil
        }
        try requireUnchanged()
    }

    public func changeFlags(hidden: Bool? = nil, locked: Bool? = nil) throws {
        guard canChangeFlags else { throw CorePOSIXError(EPERM) }
        try FileAttributesEditing.changeFlags(at: url, expected: version, hidden: hidden, locked: locked)
    }

    public func digest(_ algorithm: ChecksumAlgorithm) throws -> String {
        try requireUnchanged()
        let digest = try FileChecksums.digest(url, algorithm: algorithm)
        try requireUnchanged()
        return digest
    }

    private func requireUnchanged() throws {
        guard let current = try LocalFileOperations().entryVersion(at: url),
              version.matches(current) else { throw CorePOSIXError(ESTALE) }
    }
}

/// Recursive totals plus the distinct permission modes and tags of the selected roots.
public struct LocalSelectionInfo: Sendable {
    public private(set) var bytes: UInt64 = 0
    public private(set) var allocated: UInt64 = 0
    public private(set) var contents = 0
    public private(set) var incomplete = false
    public private(set) var modes = Set<UInt16>()
    public private(set) var tags = Set<String>()

    public init(_ entries: [PaneEntry]) {
        // Branch View can mark both a folder and its descendants. Compare whole
        // components byte-for-byte, without folding case or Unicode spellings.
        var directories = Set<Data>()
        for entry in entries where entry.kind == .directory {
            guard !Task.isCancelled else { return }
            if case .local(let url) = entry.reference { directories.insert(Data(url.path.utf8)) }
        }
        for entry in entries {
            guard !Task.isCancelled else { return }
            guard case .local(let url) = entry.reference else { continue }
            var st = stat()
            guard lstat(url.path, &st) == 0,
                  entry.localIdentity.map({ $0 == LocalListingIdentity(st) }) ?? true else {
                incomplete = true
                continue
            }
            if entries.count > 1 {
                if let attributes = try? FileAttributesEditing.read(url) {
                    modes.insert(attributes.permissions)
                    tags.formUnion(attributes.tags ?? [])
                } else { incomplete = true }
            }
            if Self.isCovered(url.path, by: directories) { continue }
            if entry.kind == .directory {
                guard let folder = DirectorySizeCalculator.recursiveSummary(
                    of: url, expected: LocalListingIdentity(st), isCancelled: { Task.isCancelled }
                ) else { return }
                contents += folder.itemCount
                incomplete = incomplete || folder.incomplete
                add(folder.bytes, folder.allocated)
            } else {
                add(st.st_size, st.st_blocks * 512)
            }
        }
    }

    static func isCovered(_ path: String, by directories: Set<Data>) -> Bool {
        guard !directories.isEmpty else { return false }
        let bytes = path.utf8
        if path != "/", directories.contains(Data([47])) { return true }
        for slash in bytes.indices where bytes[slash] == 47 && slash != bytes.startIndex {
            if directories.contains(Data(bytes[..<slash])) { return true }
        }
        return false
    }

    private mutating func add(_ size: Int64, _ allocation: Int64) {
        let (total, overflow) = bytes.addingReportingOverflow(UInt64(clamping: size))
        let (disk, diskOverflow) = allocated.addingReportingOverflow(UInt64(clamping: allocation))
        if overflow || diskOverflow { incomplete = true; return }
        bytes = total
        allocated = disk
    }
}
