import Foundation
import Darwin

public enum SortColumn: String, Codable, Equatable, Sendable, CaseIterable {
    case name, `extension`, size, date, attributes, location, created, accessed, dateAdded, kind, permissions
    case owner, group, finderTags, dimensions, duration, version, itemCount, iCloudStatus
}

public enum DirectorySort: String, Codable, Equatable, Sendable, CaseIterable {
    case nameAscending, nameDescending, extensionAscending, extensionDescending, sizeAscending, sizeDescending
    case dateAscending, dateDescending, attributesAscending, attributesDescending, locationAscending, locationDescending
    case createdAscending, createdDescending, accessedAscending, accessedDescending, dateAddedAscending, dateAddedDescending
    case kindAscending, kindDescending, permissionsAscending, permissionsDescending, ownerAscending, ownerDescending
    case groupAscending, groupDescending, finderTagsAscending, finderTagsDescending, dimensionsAscending, dimensionsDescending
    case durationAscending, durationDescending, versionAscending, versionDescending, itemCountAscending, itemCountDescending
    case iCloudStatusAscending, iCloudStatusDescending

    public var ascending: Bool {
        switch self {
        case .nameAscending, .extensionAscending, .sizeAscending, .dateAscending, .attributesAscending,
             .locationAscending, .createdAscending, .accessedAscending, .dateAddedAscending, .kindAscending,
             .permissionsAscending, .ownerAscending, .groupAscending, .finderTagsAscending, .dimensionsAscending,
             .durationAscending, .versionAscending, .itemCountAscending, .iCloudStatusAscending: true
        default: false
        }
    }

    public var column: SortColumn {
        switch self {
        case .nameAscending, .nameDescending: .name
        case .extensionAscending, .extensionDescending: .extension
        case .sizeAscending, .sizeDescending: .size
        case .dateAscending, .dateDescending: .date
        case .attributesAscending, .attributesDescending: .attributes
        case .locationAscending, .locationDescending: .location
        case .createdAscending, .createdDescending: .created
        case .accessedAscending, .accessedDescending: .accessed
        case .dateAddedAscending, .dateAddedDescending: .dateAdded
        case .kindAscending, .kindDescending: .kind
        case .permissionsAscending, .permissionsDescending: .permissions
        case .ownerAscending, .ownerDescending: .owner
        case .groupAscending, .groupDescending: .group
        case .finderTagsAscending, .finderTagsDescending: .finderTags
        case .dimensionsAscending, .dimensionsDescending: .dimensions
        case .durationAscending, .durationDescending: .duration
        case .versionAscending, .versionDescending: .version
        case .itemCountAscending, .itemCountDescending: .itemCount
        case .iCloudStatusAscending, .iCloudStatusDescending: .iCloudStatus
        }
    }

    public func toggled(for column: SortColumn) -> DirectorySort {
        let isAscending = self.column == column ? !ascending : true
        return switch (column, isAscending) {
        case (.extension, true): .extensionAscending
        case (.extension, false): .extensionDescending
        case (.size, true): .sizeAscending
        case (.size, false): .sizeDescending
        case (.date, true): .dateAscending
        case (.date, false): .dateDescending
        case (.attributes, true): .attributesAscending
        case (.attributes, false): .attributesDescending
        case (.location, true): .locationAscending
        case (.location, false): .locationDescending
        case (.created, true): .createdAscending
        case (.created, false): .createdDescending
        case (.accessed, true): .accessedAscending
        case (.accessed, false): .accessedDescending
        case (.dateAdded, true): .dateAddedAscending
        case (.dateAdded, false): .dateAddedDescending
        case (.kind, true): .kindAscending
        case (.kind, false): .kindDescending
        case (.permissions, true): .permissionsAscending
        case (.permissions, false): .permissionsDescending
        case (.owner, true): .ownerAscending
        case (.owner, false): .ownerDescending
        case (.group, true): .groupAscending
        case (.group, false): .groupDescending
        case (.finderTags, true): .finderTagsAscending
        case (.finderTags, false): .finderTagsDescending
        case (.dimensions, true): .dimensionsAscending
        case (.dimensions, false): .dimensionsDescending
        case (.duration, true): .durationAscending
        case (.duration, false): .durationDescending
        case (.version, true): .versionAscending
        case (.version, false): .versionDescending
        case (.itemCount, true): .itemCountAscending
        case (.itemCount, false): .itemCountDescending
        case (.iCloudStatus, true): .iCloudStatusAscending
        case (.iCloudStatus, false): .iCloudStatusDescending
        case (_, true): .nameAscending
        case (_, false): .nameDescending
        }
    }
}

/// Captured with the listing, before any asynchronous inspector work can be scheduled.
public struct LocalListingIdentity: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let birthSeconds: Int
    let birthNanoseconds: Int

    init(device: dev_t, inode: ino_t, birth: timespec) {
        self.device = device
        self.inode = inode
        birthSeconds = birth.tv_sec
        birthNanoseconds = birth.tv_nsec
    }

    init(_ info: stat) {
        self.init(device: info.st_dev, inode: info.st_ino, birth: info.st_birthtimespec)
    }
}

public struct FileEntry: Equatable, Sendable, Identifiable {
    public let url: URL
    public let name: String
    public let isDirectory: Bool
    public let size: Int64
    public let modifiedAt: Date?
    public let attributes: String
    public let localIdentity: LocalListingIdentity?

    public var id: String { url.path }

    public init(url: URL, name: String, isDirectory: Bool, size: Int64, modifiedAt: Date?, attributes: String = "",
                localIdentity: LocalListingIdentity? = nil) {
        self.url = url
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.modifiedAt = modifiedAt
        self.attributes = attributes
        self.localIdentity = localIdentity
    }
}

public struct DirectoryView: Sendable {
    public let entries: [FileEntry]

    public init(entries: [FileEntry], sort: DirectorySort, filter: String, showHiddenFiles: Bool = true) {
        let visible = entries.filter { entry in
            (showHiddenFiles || !entry.name.hasPrefix(".")) &&
            (filter.isEmpty || entry.name.range(of: filter, options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX")) != nil)
        }
        let locale = Locale.current
        let decorated = visible.map { entry -> (entry: FileEntry, fileExtension: String) in
            let suffix: String
            if let dot = entry.name.lastIndex(of: "."), dot != entry.name.startIndex {
                suffix = String(entry.name[entry.name.index(after: dot)...])
            } else {
                suffix = ""
            }
            return (entry, suffix)
        }
        self.entries = decorated.sorted { left, right in
            let lhs = left.entry
            let rhs = right.entry
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            let comparison: ComparisonResult
            switch sort.column {
            case .extension:
                comparison = left.fileExtension.compare(right.fileExtension, options: [.caseInsensitive, .numeric], locale: locale)
            case .size:
                comparison = lhs.size == rhs.size ? .orderedSame : (lhs.size < rhs.size ? .orderedAscending : .orderedDescending)
            case .attributes:
                comparison = lhs.attributes.compare(rhs.attributes, options: [.caseInsensitive], locale: locale)
            case .date:
                comparison = lhs.modifiedAt == rhs.modifiedAt ? .orderedSame : ((lhs.modifiedAt ?? .distantPast) < (rhs.modifiedAt ?? .distantPast) ? .orderedAscending : .orderedDescending)
            default:
                comparison = lhs.name.compare(rhs.name, options: [.caseInsensitive, .numeric], locale: locale)
            }
            if comparison == .orderedSame { return lhs.url.path < rhs.url.path }
            return sort.ascending ? comparison == .orderedAscending : comparison == .orderedDescending
        }.map(\.entry)
    }
}

public protocol DirectoryListing: Sendable {
    func list(_ directory: URL) async throws -> [FileEntry]
}

public struct LocalDirectoryListing: DirectoryListing {
    private static let bufferSize = 256 * 1024

    public init() {}

    public func list(_ directory: URL) async throws -> [FileEntry] {
        // A caller that is already cancelled gets no listing: the detached task below could
        // otherwise finish a short one before the cancellation reaches it.
        try Task.checkCancellation()
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            do {
                return try Self.bulkList(directory)
            } catch let error as POSIXError where error.code == .ENOTSUP {
                return try Self.fileManagerList(directory)
            }
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private static func fileManagerList(_ directory: URL) throws -> [FileEntry] {
        let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [])
        var result: [FileEntry] = []
        result.reserveCapacity(urls.count)
        for url in urls {
            try Task.checkCancellation()
            var fileStat = stat()
            guard lstat(url.path, &fileStat) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            result.append(makeEntry(url: url, name: url.lastPathComponent, mode: fileStat.st_mode, flags: fileStat.st_flags,
                                    identity: LocalListingIdentity(fileStat), size: fileStat.st_size, seconds: fileStat.st_mtimespec.tv_sec, nanoseconds: fileStat.st_mtimespec.tv_nsec))
        }
        return result
    }

    private static func bulkList(_ directory: URL) throws -> [FileEntry] {
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }

        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = UInt32(ATTR_CMN_RETURNED_ATTRS) | UInt32(ATTR_CMN_NAME) | UInt32(ATTR_CMN_DEVID) |
            UInt32(ATTR_CMN_OBJTYPE) | UInt32(ATTR_CMN_CRTIME) |
            UInt32(ATTR_CMN_MODTIME) | UInt32(ATTR_CMN_ACCESSMASK) | UInt32(ATTR_CMN_FLAGS) |
            UInt32(ATTR_CMN_FILEID) | UInt32(ATTR_CMN_ERROR)
        attributes.fileattr = UInt32(ATTR_FILE_DATALENGTH)

        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 16)
        defer { buffer.deallocate() }
        var result: [FileEntry] = []
        while true {
            try Task.checkCancellation()
            let count = getattrlistbulk(fd, &attributes, buffer, bufferSize, 0)
            if count < 0 {
                let code = errno
                if code == ENOTSUP { throw POSIXError(.ENOTSUP) }
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
            if count == 0 { break }

            var cursor = buffer
            for _ in 0..<count {
                let recordLength = Int(cursor.loadUnaligned(as: UInt32.self))
                guard recordLength >= MemoryLayout<UInt32>.size + MemoryLayout<attribute_set_t>.size,
                      recordLength <= bufferSize else { throw POSIXError(.EIO) }
                let recordEnd = cursor.advanced(by: recordLength)
                var field = cursor.advanced(by: MemoryLayout<UInt32>.size)
                let returned = field.loadUnaligned(as: attribute_set_t.self)
                field = field.advanced(by: MemoryLayout<attribute_set_t>.size)

                var name: String?
                var device: dev_t?
                var birth: timespec?
                var identity: LocalListingIdentity?
                var objectType: fsobj_type_t = 0
                var mode: UInt32 = 0
                var flags: UInt32 = 0
                var seconds: Int64 = 0
                var nanoseconds: Int64 = 0
                var size: Int64 = 0
                var entryError: Int32 = 0

                if returned.commonattr & UInt32(ATTR_CMN_NAME) != 0 {
                    let reference = field.loadUnaligned(as: attrreference_t.self)
                    let nameStart = field.advanced(by: Int(reference.attr_dataoffset))
                    let nameLength = Int(reference.attr_length)
                    guard nameLength > 0, nameStart >= field, nameStart.advanced(by: nameLength) <= recordEnd else {
                        throw POSIXError(.EIO)
                    }
                    let bytes = UnsafeBufferPointer(start: nameStart.assumingMemoryBound(to: UInt8.self), count: nameLength)
                    name = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
                    field = field.advanced(by: MemoryLayout<attrreference_t>.size)
                }
                if returned.commonattr & UInt32(ATTR_CMN_DEVID) != 0 {
                    device = field.loadUnaligned(as: dev_t.self)
                    field = field.advanced(by: MemoryLayout<dev_t>.size)
                }
                if returned.commonattr & UInt32(ATTR_CMN_OBJTYPE) != 0 {
                    objectType = field.loadUnaligned(as: fsobj_type_t.self)
                    field = field.advanced(by: MemoryLayout<fsobj_type_t>.size)
                }
                if returned.commonattr & UInt32(ATTR_CMN_CRTIME) != 0 {
                    birth = field.loadUnaligned(as: timespec.self)
                    field = field.advanced(by: MemoryLayout<timespec>.size)
                }
                if returned.commonattr & UInt32(ATTR_CMN_MODTIME) != 0 {
                    let time = field.loadUnaligned(as: timespec.self)
                    seconds = Int64(time.tv_sec)
                    nanoseconds = Int64(time.tv_nsec)
                    field = field.advanced(by: MemoryLayout<timespec>.size)
                }
                if returned.commonattr & UInt32(ATTR_CMN_ACCESSMASK) != 0 {
                    mode = field.loadUnaligned(as: UInt32.self)
                    field = field.advanced(by: MemoryLayout<UInt32>.size)
                }
                if returned.commonattr & UInt32(ATTR_CMN_FLAGS) != 0 {
                    flags = field.loadUnaligned(as: UInt32.self)
                    field = field.advanced(by: MemoryLayout<UInt32>.size)
                }
                if returned.commonattr & UInt32(ATTR_CMN_FILEID) != 0 {
                    if let device, let birth {
                        identity = LocalListingIdentity(device: device, inode: field.loadUnaligned(as: ino_t.self), birth: birth)
                    }
                    field = field.advanced(by: MemoryLayout<UInt64>.size)
                }
                if returned.commonattr & UInt32(ATTR_CMN_ERROR) != 0 {
                    entryError = field.loadUnaligned(as: Int32.self)
                    field = field.advanced(by: MemoryLayout<Int32>.size)
                }
                if returned.fileattr & UInt32(ATTR_FILE_DATALENGTH) != 0 {
                    size = field.loadUnaligned(as: Int64.self)
                }
                guard field <= recordEnd, let name else { throw POSIXError(.EIO) }
                if entryError != 0 {
                    throw POSIXError(POSIXErrorCode(rawValue: entryError) ?? .EIO)
                }
                let directoryType = objectType == VDIR.rawValue
                let symbolicLink = objectType == VLNK.rawValue
                // URLResourceValues.isDirectory follows symlink targets; preserve that behavior
                // for symlinks while bulk metadata reports the link object's own type.
                let isDirectory = directoryType || (symbolicLink && isDirectoryTarget(fd: fd, name: name))
                let url = directory.appendingPathComponent(name, isDirectory: isDirectory)
                let hidden = name.hasPrefix(".") || flags & UInt32(UF_HIDDEN) != 0
                let attributes = "\((directoryType ? "d" : "-"))\((mode & UInt32(S_IRUSR) != 0) ? "r" : "-")\((mode & UInt32(S_IWUSR) != 0) ? "w" : "-")\((mode & UInt32(S_IXUSR) != 0) ? "x" : "-")\(hidden ? "h" : "")\(symbolicLink ? "l" : "")"
                result.append(FileEntry(url: url, name: name, isDirectory: isDirectory,
                                        size: directoryType ? 0 : size,
                                        modifiedAt: Date(timeIntervalSince1970: TimeInterval(seconds) + TimeInterval(nanoseconds) / 1_000_000_000),
                                        attributes: attributes, localIdentity: identity))
                cursor = recordEnd
            }
        }
        return result
    }

    private static func isDirectoryTarget(fd: Int32, name: String) -> Bool {
        var targetStat = stat()
        return fstatat(fd, name, &targetStat, 0) == 0 && targetStat.st_mode & S_IFMT == S_IFDIR
    }

    private static func makeEntry(url: URL, name: String, mode: mode_t, flags: UInt32, identity: LocalListingIdentity, size: off_t,
                                  seconds: Int, nanoseconds: Int) -> FileEntry {
        let isDirectory = mode & S_IFMT == S_IFDIR
        let hidden = name.hasPrefix(".") || flags & UInt32(UF_HIDDEN) != 0
        let symbolicLink = mode & S_IFMT == S_IFLNK
        let attributes = "\((isDirectory ? "d" : "-"))\((mode & S_IRUSR != 0) ? "r" : "-")\((mode & S_IWUSR != 0) ? "w" : "-")\((mode & S_IXUSR != 0) ? "x" : "-")\(hidden ? "h" : "")\(symbolicLink ? "l" : "")"
        return FileEntry(url: url, name: name, isDirectory: isDirectory, size: isDirectory ? 0 : Int64(size),
                         modifiedAt: Date(timeIntervalSince1970: TimeInterval(seconds) + TimeInterval(nanoseconds) / 1_000_000_000),
                         attributes: attributes, localIdentity: identity)
    }
}

public enum FileNamePattern {
    /// Case-insensitive `*`/`?` wildcard matcher for `;`-separated patterns.
    public struct Matcher: Sendable {
        private struct Pattern: Sendable {
            /// Lowercased ASCII bytes, or `nil` when the pattern contains non-ASCII characters.
            let ascii: [UInt8]?
            let characters: [Character]
        }

        private let patterns: [Pattern]

        public init(patterns: String) {
            self.patterns = patterns.split(separator: ";").compactMap { part in
                let pattern = part.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !pattern.isEmpty else { return nil }
                let lowered = pattern.lowercased()
                let isASCII = pattern.utf8.allSatisfy { $0 < 0x80 }
                return Pattern(ascii: isASCII ? Array(lowered.utf8) : nil, characters: Array(lowered))
            }
        }

        public func matches(_ name: String) -> Bool {
            guard !patterns.isEmpty else { return false }
            var name = name
            let asciiResult: Bool? = name.withUTF8 { bytes in
                guard Self.isASCII(bytes) else { return nil }
                var unicodeCandidate = false
                for pattern in patterns {
                    guard let ascii = pattern.ascii else { unicodeCandidate = true; continue }
                    if ascii.withUnsafeBufferPointer({ Self.asciiGlob($0, bytes) }) { return true }
                }
                return unicodeCandidate ? nil : false
            }
            if let asciiResult { return asciiResult }
            let characters = Array(name.lowercased())
            return patterns.contains { Self.characterGlob($0.characters, characters) }
        }

        private static func isASCII(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
            var index = 0
            let count = bytes.count
            if let base = bytes.baseAddress {
                let raw = UnsafeRawPointer(base)
                while index + 8 <= count {
                    if raw.loadUnaligned(fromByteOffset: index, as: UInt64.self) & 0x8080_8080_8080_8080 != 0 { return false }
                    index += 8
                }
            }
            while index < count {
                if bytes[index] >= 0x80 { return false }
                index += 1
            }
            return true
        }

        @inline(__always)
        private static func foldASCII(_ byte: UInt8) -> UInt8 {
            byte &- 0x41 < 26 ? byte | 0x20 : byte
        }

        /// Iterative glob with single-star backtracking; `pattern` is already lowercased.
        private static func asciiGlob(_ pattern: UnsafeBufferPointer<UInt8>, _ name: UnsafeBufferPointer<UInt8>) -> Bool {
            var p = 0, n = 0
            var star = -1, starName = 0
            while n < name.count {
                if p < pattern.count {
                    let token = pattern[p]
                    if token == UInt8(ascii: "*") {
                        star = p; starName = n; p += 1
                        continue
                    }
                    if token == UInt8(ascii: "?") || token == foldASCII(name[n]) {
                        p += 1; n += 1
                        continue
                    }
                }
                guard star >= 0 else { return false }
                p = star + 1; starName += 1; n = starName
            }
            while p < pattern.count && pattern[p] == UInt8(ascii: "*") { p += 1 }
            return p == pattern.count
        }

        private static func characterGlob(_ pattern: [Character], _ name: [Character]) -> Bool {
            var p = 0, n = 0
            var star = -1, starName = 0
            while n < name.count {
                if p < pattern.count {
                    let token = pattern[p]
                    if token == "*" {
                        star = p; starName = n; p += 1
                        continue
                    }
                    if token == "?" || token == name[n] {
                        p += 1; n += 1
                        continue
                    }
                }
                guard star >= 0 else { return false }
                p = star + 1; starName += 1; n = starName
            }
            while p < pattern.count && pattern[p] == "*" { p += 1 }
            return p == pattern.count
        }
    }

}
public enum NavigationAction: Sendable {
    case openLocation(PaneLocation)
    case up
    case home
    case back
    case forward
}

public struct NavigationPlan: Sendable {
    public let destination: PaneLocation
    fileprivate let origin: PaneLocation
    fileprivate let revision: UInt64
    fileprivate let intent: Intent
    fileprivate enum Intent: Sendable { case open, backward, forward }
}

public struct PaneNavigation: Sendable {
    public private(set) var location: PaneLocation
    private let home: PaneLocation
    private var history: [PaneLocation]
    private var historyIndex: Int
    private var revision: UInt64 = 0
    public private(set) var recentLocations: [PaneLocation]

    public init(location: PaneLocation, home: PaneLocation) {
        self.location = location
        self.home = home
        self.history = [location]
        self.historyIndex = 0
        self.recentLocations = [location]
    }

    public func prepare(_ action: NavigationAction) throws -> NavigationPlan? {
        let destination: PaneLocation
        let intent: NavigationPlan.Intent
        switch action {
        case .openLocation(let location):
            destination = location
            intent = .open
        case .up:
            destination = Self.parent(of: location) ?? location
            guard destination != location else { return nil }
            intent = .open
        case .home:
            destination = home
            intent = .open
        case .back:
            guard historyIndex > 0 else { return nil }
            destination = history[historyIndex - 1]
            intent = .backward
        case .forward:
            guard historyIndex + 1 < history.count else { return nil }
            destination = history[historyIndex + 1]
            intent = .forward
        }
        return NavigationPlan(destination: destination, origin: location, revision: revision, intent: intent)
    }

    private static func parent(of location: PaneLocation) -> PaneLocation? {
        switch location {
        case .local(let url):
            let parent = url.deletingLastPathComponent().standardizedFileURL
            return parent == url.standardizedFileURL ? nil : .local(parent)
        case .archive(let url, let inner):
            let components = inner.split(separator: "/")
            return components.isEmpty
                ? (NestedArchiveCache.containingLocation(for: url) ?? .local(url.deletingLastPathComponent()))
                : .archive(archiveURL: url, innerPath: components.dropLast().joined(separator: "/"))
        case .remote(let profileID, let path):
            let normalized = RemotePaneLocationProvider.normalize(path)
            guard normalized != "/" else { return nil }
            return .remote(profileID: profileID, path: (normalized as NSString).deletingLastPathComponent)
        }
    }

    @discardableResult
    public mutating func commit(_ plan: NavigationPlan) throws -> PaneLocation {
        guard plan.revision == revision, plan.origin == location else { throw NavigationError.stalePlan }
        switch plan.intent {
        case .open:
            if plan.destination != location {
                history = Array(history.prefix(historyIndex + 1))
                history.append(plan.destination)
                historyIndex = history.count - 1
                location = plan.destination
                recentLocations.removeAll { $0 == plan.destination }
                recentLocations.append(plan.destination)
                if recentLocations.count > 20 { recentLocations.removeFirst(recentLocations.count - 20) }
            }
        case .backward:
            guard historyIndex > 0, history[historyIndex - 1] == plan.destination else { throw NavigationError.stalePlan }
            historyIndex -= 1
            location = plan.destination
        case .forward:
            guard historyIndex + 1 < history.count, history[historyIndex + 1] == plan.destination else { throw NavigationError.stalePlan }
            historyIndex += 1
            location = plan.destination
        }
        revision &+= 1
        return location
    }

    public mutating func restoreRecentLocations(_ locations: [PaneLocation]) {
        recentLocations = Array(locations.suffix(20))
        if !recentLocations.contains(location) { recentLocations.append(location) }
        if recentLocations.count > 20 { recentLocations.removeFirst(recentLocations.count - 20) }
        revision &+= 1
    }

}

public enum PaneViewMode: String, Codable, CaseIterable, Sendable {
    case full
    case brief
    case thumbnails
}

public struct PaneTabs: Sendable {
    public private(set) var navigations: [PaneNavigation]
    public private(set) var activeIndex: Int
    public private(set) var viewModes: [PaneViewMode]
    /// Stable per-tab identities that follow tabs through creation, closing, and reordering.
    public private(set) var ids: [UUID]
    private let home: PaneLocation

    public init(locations: [PaneLocation], activeIndex: Int, home: PaneLocation,
                viewModes: [PaneViewMode]? = nil) {
        let values = locations.isEmpty ? [home] : locations
        navigations = values.map { PaneNavigation(location: $0, home: home) }
        self.activeIndex = min(max(activeIndex, 0), navigations.count - 1)
        self.home = home
        self.viewModes = viewModes?.count == values.count ? viewModes! : Array(repeating: .full, count: values.count)
        ids = values.map { _ in UUID() }
    }
    public var activeID: UUID { ids[activeIndex] }
    public var activeNavigation: PaneNavigation {
        get { navigations[activeIndex] }
        set { navigations[activeIndex] = newValue }
    }
    public var activeViewMode: PaneViewMode {
        get { viewModes[activeIndex] }
        set { viewModes[activeIndex] = newValue }
    }
    @discardableResult public mutating func createTab(at location: PaneLocation) -> Int {
        let inheritedViewMode = activeViewMode
        navigations.append(PaneNavigation(location: location, home: home))
        viewModes.append(inheritedViewMode)
        ids.append(UUID())
        activeIndex = navigations.count - 1
        return activeIndex
    }
    @discardableResult public mutating func switchToTab(at index: Int) -> Bool {
        guard navigations.indices.contains(index) else { return false }
        activeIndex = index
        return true
    }
    @discardableResult public mutating func closeActiveTab() -> Bool {
        guard navigations.count > 1 else { return false }
        navigations.remove(at: activeIndex)
        viewModes.remove(at: activeIndex)
        ids.remove(at: activeIndex)
        activeIndex = min(activeIndex, navigations.count - 1)
        return true
    }
    @discardableResult public mutating func moveTab(from source: Int, to destination: Int) -> Bool {
        guard navigations.indices.contains(source), navigations.indices.contains(destination), source != destination else { return false }
        let oldActiveIndex = activeIndex
        let movedNavigation = navigations.remove(at: source)
        let movedViewMode = viewModes.remove(at: source)
        let movedID = ids.remove(at: source)
        navigations.insert(movedNavigation, at: destination)
        viewModes.insert(movedViewMode, at: destination)
        ids.insert(movedID, at: destination)
        if source == oldActiveIndex { activeIndex = destination }
        else if source < oldActiveIndex && destination >= oldActiveIndex { activeIndex -= 1 }
        else if source > oldActiveIndex && destination <= oldActiveIndex { activeIndex += 1 }
        return true
    }
    public mutating func restoreRecentLocations(_ locations: [PaneLocation]) {
        for index in navigations.indices { var nav = navigations[index]; nav.restoreRecentLocations(locations); navigations[index] = nav }
    }
}

public struct WorkspaceState: Codable, Equatable, Sendable {
    public var leftTabLocations: [PaneLocation]
    public var rightTabLocations: [PaneLocation]
    public var leftTabViewModes: [PaneViewMode]
    public var rightTabViewModes: [PaneViewMode]
    public var leftActiveTabIndex: Int
    public var rightActiveTabIndex: Int
    public var leftLocation: PaneLocation {
        get { leftTabLocations[leftActiveTabIndex] }
        set { leftTabLocations[leftActiveTabIndex] = newValue }
    }
    public var rightLocation: PaneLocation {
        get { rightTabLocations[rightActiveTabIndex] }
        set { rightTabLocations[rightActiveTabIndex] = newValue }
    }
    public var leftSort: DirectorySort
    public var rightSort: DirectorySort
    public var windowWidth: Double
    public var windowHeight: Double
    public var windowX: Double
    public var windowY: Double
    public var showHiddenFiles: Bool
    public var recentLocations: [PaneLocation]

    public init(leftLocation: PaneLocation, rightLocation: PaneLocation, leftTabLocations: [PaneLocation]? = nil,
                rightTabLocations: [PaneLocation]? = nil, leftTabViewModes: [PaneViewMode]? = nil,
                rightTabViewModes: [PaneViewMode]? = nil, leftSort: DirectorySort = .nameAscending,
                rightSort: DirectorySort = .nameAscending, windowX: Double = 0, windowY: Double = 0,
                windowWidth: Double = 1100, windowHeight: Double = 680, showHiddenFiles: Bool = false,
                recentLocations: [PaneLocation] = [], leftActiveTabIndex: Int = 0, rightActiveTabIndex: Int = 0) {
        self.leftTabLocations = leftTabLocations.flatMap { $0.isEmpty ? nil : $0 } ?? [leftLocation]
        self.rightTabLocations = rightTabLocations.flatMap { $0.isEmpty ? nil : $0 } ?? [rightLocation]
        if let leftTabViewModes, leftTabViewModes.count == self.leftTabLocations.count {
            self.leftTabViewModes = leftTabViewModes
        } else {
            self.leftTabViewModes = Array(repeating: .full, count: self.leftTabLocations.count)
        }
        if let rightTabViewModes, rightTabViewModes.count == self.rightTabLocations.count {
            self.rightTabViewModes = rightTabViewModes
        } else {
            self.rightTabViewModes = Array(repeating: .full, count: self.rightTabLocations.count)
        }
        self.leftActiveTabIndex = min(max(leftActiveTabIndex, 0), self.leftTabLocations.count - 1)
        self.rightActiveTabIndex = min(max(rightActiveTabIndex, 0), self.rightTabLocations.count - 1)
        self.leftSort = leftSort
        self.rightSort = rightSort
        self.windowX = windowX
        self.windowY = windowY
        self.windowWidth = windowWidth
        self.windowHeight = windowHeight
        self.showHiddenFiles = showHiddenFiles
        self.recentLocations = recentLocations
    }
}

public struct WorkspaceStore: Sendable {
    private let fileURL: URL
    private let currentVersion = 7
    public init(fileURL: URL) { self.fileURL = fileURL }
    public func load() throws -> WorkspaceState {
        let home = URL(fileURLWithPath: FileManager.default.homeDirectoryForCurrentUser.path, isDirectory: true)
        return try load(defaultLocation: .local(home))
    }
    public func load(defaultLocation: PaneLocation) throws -> WorkspaceState {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return WorkspaceState(leftLocation: defaultLocation, rightLocation: defaultLocation)
        }
        let data = try Data(contentsOf: fileURL)
        guard let dictionary = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = dictionary["version"] as? Int else { throw WorkspaceStoreError.invalidDocument }
        guard (1...currentVersion).contains(version) else { throw WorkspaceStoreError.unsupportedVersion(version) }

        let leftLocations: [PaneLocation]
        let rightLocations: [PaneLocation]
        let leftIndex: Int
        let rightIndex: Int
        let recents: [PaneLocation]
        let leftTabViewModes: [PaneViewMode]
        let rightTabViewModes: [PaneViewMode]
        if version >= 6 {
            guard let leftData = try? JSONSerialization.data(withJSONObject: dictionary["leftTabLocations"] ?? NSNull()),
                  let rightData = try? JSONSerialization.data(withJSONObject: dictionary["rightTabLocations"] ?? NSNull()),
                  let recentData = try? JSONSerialization.data(withJSONObject: dictionary["recentLocations"] ?? NSNull()),
                  let left = try? JSONDecoder().decode([PaneLocation].self, from: leftData),
                  let right = try? JSONDecoder().decode([PaneLocation].self, from: rightData),
                  let recent = try? JSONDecoder().decode([PaneLocation].self, from: recentData),
                  !left.isEmpty, !right.isEmpty,
                  let li = dictionary["leftActiveTabIndex"] as? Int,
                  let ri = dictionary["rightActiveTabIndex"] as? Int,
                  left.indices.contains(li), right.indices.contains(ri) else { throw WorkspaceStoreError.invalidDocument }
            leftLocations = left
            rightLocations = right
            leftIndex = li
            rightIndex = ri
            recents = recent
            if version == 7 {
                guard let leftModesData = try? JSONSerialization.data(withJSONObject: dictionary["leftTabViewModes"] ?? NSNull()),
                      let rightModesData = try? JSONSerialization.data(withJSONObject: dictionary["rightTabViewModes"] ?? NSNull()),
                      let leftModes = try? JSONDecoder().decode([PaneViewMode].self, from: leftModesData),
                      let rightModes = try? JSONDecoder().decode([PaneViewMode].self, from: rightModesData),
                      leftModes.count == left.count, rightModes.count == right.count else {
                    throw WorkspaceStoreError.invalidDocument
                }
                leftTabViewModes = leftModes
                rightTabViewModes = rightModes
            } else {
                leftTabViewModes = Array(repeating: .full, count: left.count)
                rightTabViewModes = Array(repeating: .full, count: right.count)
            }
        } else {
            guard let left = dictionary["leftPath"] as? String,
                  let right = dictionary["rightPath"] as? String else { throw WorkspaceStoreError.invalidDocument }
            let leftTabs: [String]
            let rightTabs: [String]
            if version >= 4 {
                guard let l = dictionary["leftTabPaths"] as? [String], !l.isEmpty, l.allSatisfy({ !$0.isEmpty }),
                      let r = dictionary["rightTabPaths"] as? [String], !r.isEmpty, r.allSatisfy({ !$0.isEmpty }),
                      let li = dictionary["leftActiveTabIndex"] as? Int,
                      let ri = dictionary["rightActiveTabIndex"] as? Int,
                      l.indices.contains(li), r.indices.contains(ri),
                      l[li] == left, r[ri] == right else { throw WorkspaceStoreError.invalidDocument }
                leftTabs = l
                rightTabs = r
                leftIndex = li
                rightIndex = ri
            } else {
                leftTabs = [left]
                rightTabs = [right]
                leftIndex = 0
                rightIndex = 0
            }
            leftLocations = leftTabs.map { .local(URL(fileURLWithPath: $0, isDirectory: true)) }
            rightLocations = rightTabs.map { .local(URL(fileURLWithPath: $0, isDirectory: true)) }
            recents = (dictionary["recentPaths"] as? [String] ?? []).map { .local(URL(fileURLWithPath: $0, isDirectory: true)) }
            leftTabViewModes = Array(repeating: .full, count: leftLocations.count)
            rightTabViewModes = Array(repeating: .full, count: rightLocations.count)
        }

        let leftSort: DirectorySort
        let rightSort: DirectorySort
        if version >= 5 {
            guard let leftRaw = dictionary["leftSort"] as? String,
                  let rightRaw = dictionary["rightSort"] as? String,
                  let left = DirectorySort(rawValue: leftRaw),
                  let right = DirectorySort(rawValue: rightRaw) else { throw WorkspaceStoreError.invalidDocument }
            leftSort = left
            rightSort = right
        } else {
            let legacy = DirectorySort(rawValue: dictionary["sort"] as? String ?? "") ?? .nameAscending
            leftSort = legacy
            rightSort = legacy
        }
        return WorkspaceState(
            leftLocation: leftLocations[leftIndex], rightLocation: rightLocations[rightIndex],
            leftTabLocations: leftLocations, rightTabLocations: rightLocations,
            leftTabViewModes: leftTabViewModes, rightTabViewModes: rightTabViewModes,
            leftSort: leftSort, rightSort: rightSort,
            windowX: (dictionary["windowX"] as? NSNumber)?.doubleValue ?? 0,
            windowY: (dictionary["windowY"] as? NSNumber)?.doubleValue ?? 0,
            windowWidth: (dictionary["windowWidth"] as? NSNumber)?.doubleValue ?? 1100,
            windowHeight: (dictionary["windowHeight"] as? NSNumber)?.doubleValue ?? 680,
            showHiddenFiles: dictionary["showHiddenFiles"] as? Bool ?? false,
            recentLocations: recents,
            leftActiveTabIndex: leftIndex, rightActiveTabIndex: rightIndex
        )
    }
    public func save(_ state: WorkspaceState) throws {
        let encoder = JSONEncoder()
        let leftLocations = state.leftTabLocations.map(NestedArchiveCache.persistedLocation)
        let rightLocations = state.rightTabLocations.map(NestedArchiveCache.persistedLocation)
        let recentLocations = state.recentLocations.map(NestedArchiveCache.persistedLocation)
        let left = try JSONSerialization.jsonObject(with: encoder.encode(leftLocations))
        let right = try JSONSerialization.jsonObject(with: encoder.encode(rightLocations))
        let recents = try JSONSerialization.jsonObject(with: encoder.encode(recentLocations))
        let leftModes = try JSONSerialization.jsonObject(with: encoder.encode(state.leftTabViewModes))
        let rightModes = try JSONSerialization.jsonObject(with: encoder.encode(state.rightTabViewModes))
        let document: [String: Any] = [
            "version": currentVersion,
            "leftTabLocations": left,
            "rightTabLocations": right,
            "leftTabViewModes": leftModes,
            "rightTabViewModes": rightModes,
            "leftActiveTabIndex": state.leftActiveTabIndex,
            "rightActiveTabIndex": state.rightActiveTabIndex,
            "leftSort": state.leftSort.rawValue,
            "rightSort": state.rightSort.rawValue,
            "windowX": state.windowX,
            "windowY": state.windowY,
            "windowWidth": state.windowWidth,
            "windowHeight": state.windowHeight,
            "showHiddenFiles": state.showHiddenFiles,
            "recentLocations": recents
        ]
        let data = try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }
}

public enum WorkspaceStoreError: Error, Equatable {
    case invalidDocument
    case unsupportedVersion(Int)
}

public enum NavigationError: Error, Equatable, LocalizedError {
    case notAFileURL
    case stalePlan

    public var errorDescription: String? {
        switch self {
        case .notAFileURL: return String(localized: "Only local file locations can be opened.", bundle: .main, comment: "Error shown when attempting to open a non-file URL as a pane location.")
        case .stalePlan: return String(localized: "This navigation request was superseded by a newer location.", bundle: .main, comment: "Error shown when a navigation request is superseded.")
        }
    }
}
public struct PaneListingSnapshot: Sendable {
    public let location: PaneLocation
    public let entries: [PaneEntry]
    public let capabilities: PaneCapabilities
    public let connectionState: PaneConnectionState
    public let generation: UInt64

    public init(location: PaneLocation, entries: [PaneEntry] = [], capabilities: PaneCapabilities = [],
                connectionState: PaneConnectionState = .notApplicable, generation: UInt64 = 0) {
        self.location = location
        self.entries = entries
        self.capabilities = capabilities
        self.connectionState = connectionState
        self.generation = generation
    }
}

public struct PaneListingRequest: Sendable {
    public let id: UInt64
    public let destination: PaneLocation
    /// Name of the entry that should receive the cursor once this listing commits.
    public let cursorTargetName: String?
    fileprivate let plan: NavigationPlan?
}

/// Coordinates the pure part of a pane listing transaction. Provider I/O and task cancellation belong to the caller.
public struct PaneListingModel: Sendable {
    public private(set) var navigation: PaneNavigation
    public private(set) var snapshot: PaneListingSnapshot
    private var nextRequestID: UInt64 = 0
    private var activeRequest: PaneListingRequest?

    public init(navigation: PaneNavigation) {
        self.navigation = navigation
        snapshot = PaneListingSnapshot(location: navigation.location)
    }

    public mutating func begin(_ action: NavigationAction, selecting cursorTargetName: String? = nil) throws -> PaneListingRequest? {
        guard let plan = try navigation.prepare(action) else { return nil }
        return begin(destination: plan.destination, plan: plan, cursorTargetName: cursorTargetName)
    }

    /// Restarts the listing. An in-flight request is taken over with its destination and, unless a new one is given,
    /// its cursor target.
    public mutating func beginRefresh(selecting cursorTargetName: String? = nil) -> PaneListingRequest {
        let cursorTargetName = cursorTargetName ?? activeRequest?.cursorTargetName
        if let plan = activeRequest?.plan {
            return begin(destination: plan.destination, plan: plan, cursorTargetName: cursorTargetName)
        }
        return begin(destination: navigation.location, plan: nil, cursorTargetName: cursorTargetName)
    }

    private mutating func begin(destination: PaneLocation, plan: NavigationPlan?, cursorTargetName: String?) -> PaneListingRequest {
        nextRequestID &+= 1
        let request = PaneListingRequest(id: nextRequestID, destination: destination,
                                         cursorTargetName: cursorTargetName, plan: plan)
        activeRequest = request
        return request
    }
    public mutating func begin(_ plan: NavigationPlan, selecting cursorTargetName: String? = nil) -> PaneListingRequest {
        begin(destination: plan.destination, plan: plan, cursorTargetName: cursorTargetName)
    }

    public mutating func cancel(_ request: PaneListingRequest) {
        if activeRequest?.id == request.id { activeRequest = nil }
    }
    /// Commits only the newest request. A failed or stale navigation plan preserves the prior location and snapshot.
    @discardableResult
    public mutating func commit(_ request: PaneListingRequest, listing: PaneListing) -> Bool {
        guard activeRequest?.id == request.id else {
            return false
        }
        guard request.destination == (request.plan?.destination ?? navigation.location) else {
            return false
        }
        var updatedNavigation = navigation
        if let plan = request.plan {
            do { try updatedNavigation.commit(plan) }
            catch {
                activeRequest = nil
                return false
            }
        }
        navigation = updatedNavigation
        activeRequest = nil
        snapshot = PaneListingSnapshot(location: navigation.location, entries: listing.entries,
                                       capabilities: listing.capabilities, connectionState: listing.connectionState,
                                       generation: snapshot.generation &+ 1)
        return true
    }

    public mutating func setNavigation(_ navigation: PaneNavigation) {
        self.navigation = navigation
        activeRequest = nil
        snapshot = PaneListingSnapshot(location: navigation.location, generation: snapshot.generation)
    }
}

public enum MarqueeSelectionMode: Sendable {
    case replace
    case extend
    case toggle
}

public struct PaneSelectionModel: Sendable {
    public private(set) var selectedIDs: Set<PaneEntryID> = []
    public private(set) var cursorID: PaneEntryID?

    public init(selectedIDs: Set<PaneEntryID> = [], cursorID: PaneEntryID? = nil) {
        self.selectedIDs = selectedIDs
        self.cursorID = cursorID
    }

    public mutating func reconcile(entries: [PaneEntry], preserveSelection: Bool) {
        let available = Set(entries.lazy.filter { $0.name != ".." }.map(\.id))
        if preserveSelection { selectedIDs.formIntersection(available) }
        else { selectedIDs.removeAll(keepingCapacity: true) }
        if let cursorID, !entries.contains(where: { $0.id == cursorID }) {
            self.cursorID = entries.first?.id
        }
    }

    public mutating func setSelection(_ ids: Set<PaneEntryID>, entries: [PaneEntry], extending: Bool = false) {
        let available = Set(entries.lazy.filter { $0.name != ".." }.map(\.id))
        selectedIDs = (extending ? selectedIDs.union(ids) : ids).intersection(available)
    }

    public mutating func toggle(_ id: PaneEntryID) {
        if !selectedIDs.insert(id).inserted { selectedIDs.remove(id) }
    }

    public mutating func replaceSelection(with ids: Set<PaneEntryID>) {
        selectedIDs = ids
    }

    public mutating func setCursor(_ id: PaneEntryID?) {
        cursorID = id
    }

    /// Clears all marked items while keeping the current cursor position intact.
    public mutating func clearMarks() {
        selectedIDs.removeAll()
    }

    /// Marks or unmarks the specified entry identifiers without altering marks outside the set.
    public mutating func setMarked<S: Sequence>(_ marked: Bool, for ids: S, entries: [PaneEntry]) where S.Element == PaneEntryID {
        let validIDs = Set(entries.lazy.filter { $0.name != ".." }.map(\.id))
        let targetIDs = validIDs.intersection(ids)
        if marked {
            selectedIDs.formUnion(targetIDs)
        } else {
            selectedIDs.subtract(targetIDs)
        }
    }

    /// Moves the cursor to `id` (if nil or present in `entries`) without modifying existing marks.
    public mutating func moveCursor(to id: PaneEntryID?, in entries: [PaneEntry]) {
        guard let id else {
            cursorID = nil
            return
        }
        if entries.contains(where: { $0.id == id }) {
            cursorID = id
        }
    }

    /// Extends or applies a contiguous mark change across `[from...to]` and moves the cursor to `to`,
    /// preserving any marks outside that range.
    @discardableResult
    public mutating func shiftMoveCursor(
        from originID: PaneEntryID?,
        to targetID: PaneEntryID,
        markState: Bool? = nil,
        in entries: [PaneEntry]
    ) -> Bool {
        guard let toIndex = entries.firstIndex(where: { $0.id == targetID }) else {
            return false
        }
        let fromIndex = originID.flatMap { origin in entries.firstIndex(where: { $0.id == origin }) } ?? toIndex
        let lower = min(fromIndex, toIndex)
        let upper = max(fromIndex, toIndex)
        let resolvedMark: Bool
        if let markState {
            resolvedMark = markState
        } else if entries[toIndex].name == "..", entries[fromIndex].name != ".." {
            resolvedMark = !selectedIDs.contains(entries[fromIndex].id)
        } else {
            resolvedMark = !selectedIDs.contains(targetID)
        }
        let rangeIDs = entries[lower...upper].compactMap { $0.name == ".." ? nil : $0.id }
        if resolvedMark {
            selectedIDs.formUnion(rangeIDs)
        } else {
            selectedIDs.subtract(rangeIDs)
        }
        cursorID = targetID
        return resolvedMark
    }

    /// Recomputes marked entries from a drag-session baseline across the clamped inclusive row range
    /// `[startRow...endRow]`, allowing drag reversals to shrink the swept selection cleanly.
    public mutating func applyBrushRange(
        baseMarks: Set<PaneEntryID>,
        from startRow: Int,
        to endRow: Int,
        markState: Bool,
        in entries: [PaneEntry]
    ) {
        guard !entries.isEmpty else {
            selectedIDs = []
            return
        }
        let clampedStart = min(max(0, startRow), entries.count - 1)
        let clampedEnd = min(max(0, endRow), entries.count - 1)
        let validAvailable = Set(entries.lazy.filter { $0.name != ".." }.map(\.id))
        var updated = baseMarks.intersection(validAvailable)
        let lower = min(clampedStart, clampedEnd)
        let upper = max(clampedStart, clampedEnd)
        let rangeIDs = entries[lower...upper].compactMap { $0.name == ".." ? nil : $0.id }
        if markState {
            updated.formUnion(rangeIDs)
        } else {
            updated.subtract(rangeIDs)
        }
        selectedIDs = updated
        if entries.indices.contains(endRow) {
            cursorID = entries[endRow].id
        }
    }

    /// Applies a rectangular marquee selection against `baseMarks` using `mode`, ignoring `..` entries.
    public mutating func applyMarqueeSelection(
        baseMarks: Set<PaneEntryID>,
        intersectingRows: IndexSet,
        cursorRow: Int?,
        mode: MarqueeSelectionMode,
        in entries: [PaneEntry]
    ) {
        let validAvailable = Set(entries.lazy.filter { $0.name != ".." }.map(\.id))
        let marqueeIDs = Set(intersectingRows.compactMap { row -> PaneEntryID? in
            guard entries.indices.contains(row), entries[row].name != ".." else { return nil }
            return entries[row].id
        })
        let preservedBase = baseMarks.intersection(validAvailable)
        switch mode {
        case .replace:
            selectedIDs = marqueeIDs
        case .extend:
            selectedIDs = preservedBase.union(marqueeIDs)
        case .toggle:
            selectedIDs = preservedBase.symmetricDifference(marqueeIDs)
        }
        if let cursorRow, entries.indices.contains(cursorRow) {
            cursorID = entries[cursorRow].id
        }
    }

    /// Returns marked entries, or falls back to the focused cursor entry (excluding `..`) when nothing is marked.
    public func effectiveSelectedEntries(in entries: [PaneEntry]) -> [PaneEntry] {
        let marked = selectedEntries(in: entries)
        if !marked.isEmpty {
            return marked
        }
        guard let cursorID,
              let cursorEntry = entries.first(where: { $0.id == cursorID && $0.name != ".." })
        else {
            return []
        }
        return [cursorEntry]
    }

    public func selectedEntries(in entries: [PaneEntry]) -> [PaneEntry] {
        entries.filter { selectedIDs.contains($0.id) && $0.name != ".." }
    }

    /// Chooses the next surviving entry at or after `previousCursorIndex` when selected item(s)
    /// disappear from the same folder (for example after deletion or moving out), falling back
    /// to the nearest surviving entry before `previousCursorIndex`, or `nil` when no real entry remains.
    public static func neighborEntryID(
        afterRemovalFrom previousEntries: [PaneEntry],
        previousCursorIndex: Int,
        remainingEntries: [PaneEntry]
    ) -> PaneEntryID? {
        guard !previousEntries.isEmpty, !remainingEntries.isEmpty else { return nil }
        let remainingIDs = Set(remainingEntries.lazy.filter { $0.name != ".." }.map(\.id))
        guard !remainingIDs.isEmpty else { return nil }
        let clampedCursor = min(max(previousCursorIndex, 0), previousEntries.count - 1)
        if clampedCursor + 1 < previousEntries.count {
            for entry in previousEntries[(clampedCursor + 1)...] where remainingIDs.contains(entry.id) {
                return entry.id
            }
        }
        if clampedCursor > 0 {
            for entry in previousEntries[..<clampedCursor].reversed() where remainingIDs.contains(entry.id) {
                return entry.id
            }
        }
        if remainingIDs.contains(previousEntries[clampedCursor].id) {
            return previousEntries[clampedCursor].id
        }
        return remainingEntries.first(where: { $0.name != ".." })?.id
    }
}

public struct PathCompletionItem: Equatable, Sendable {
    public let displayPath: String
    public let url: URL
    public let name: String

    public init(displayPath: String, url: URL, name: String) {
        self.displayPath = displayPath
        self.url = url
        self.name = name
    }
}

public struct PathCompletionQuery: Equatable, Sendable {
    public let directoryURL: URL
    public let displayPrefix: String
    public let fragment: String
    public let includeHidden: Bool

    public init(directoryURL: URL, displayPrefix: String, fragment: String, includeHidden: Bool) {
        self.directoryURL = directoryURL
        self.displayPrefix = displayPrefix
        self.fragment = fragment
        self.includeHidden = includeHidden
    }
}

public enum PathAutocomplete {
    /// Parses a user-typed local path (starting with `/` or `~`) into the parent directory to list
    /// and the partial child directory name to match.
    public static func parse(input: String, homeDirectory: String, showHiddenFiles: Bool) -> PathCompletionQuery? {
        let trimmed = input.trimmingCharacters(in: .newlines)
        guard !trimmed.isEmpty else { return nil }
        let normalizedHome = homeDirectory.hasSuffix("/") && homeDirectory.count > 1
            ? String(homeDirectory.dropLast()) : homeDirectory

        if trimmed == "~" {
            return PathCompletionQuery(
                directoryURL: URL(fileURLWithPath: normalizedHome, isDirectory: true),
                displayPrefix: "~/",
                fragment: "",
                includeHidden: showHiddenFiles
            )
        }

        let usesTilde: Bool
        let expanded: String
        if trimmed.hasPrefix("~/") {
            usesTilde = true
            expanded = normalizedHome + String(trimmed.dropFirst(1))
        } else if trimmed.hasPrefix("/") {
            usesTilde = false
            expanded = trimmed
        } else {
            return nil
        }

        let parentPath: String
        let fragment: String
        let displayParent: String
        if expanded.hasSuffix("/") {
            parentPath = expanded
            fragment = ""
            displayParent = trimmed
        } else if let slashIndex = expanded.lastIndex(of: "/") {
            parentPath = slashIndex == expanded.startIndex ? "/" : String(expanded[...slashIndex])
            fragment = String(expanded[expanded.index(after: slashIndex)...])
            if usesTilde, let trimmedSlash = trimmed.lastIndex(of: "/") {
                displayParent = String(trimmed[...trimmedSlash])
            } else {
                displayParent = parentPath
            }
        } else {
            return nil
        }

        let includeHidden = showHiddenFiles || fragment.hasPrefix(".")
        return PathCompletionQuery(
            directoryURL: URL(fileURLWithPath: parentPath, isDirectory: true),
            displayPrefix: displayParent,
            fragment: fragment,
            includeHidden: includeHidden
        )
    }

    /// Filters and sorts matching subdirectory names for `query`.
    public static func match(
        directoryNames: [String],
        for query: PathCompletionQuery,
        limit: Int = 50
    ) -> [PathCompletionItem] {
        let fragment = query.fragment
        let lowerFragment = fragment.lowercased()
        var exactCase: [String] = []
        var caseInsensitive: [String] = []

        for name in directoryNames {
            guard !name.isEmpty, name != ".", name != ".." else { continue }
            if !query.includeHidden, name.hasPrefix(".") { continue }
            if fragment.isEmpty || name.hasPrefix(fragment) {
                exactCase.append(name)
            } else if name.lowercased().hasPrefix(lowerFragment) {
                caseInsensitive.append(name)
            }
        }

        exactCase.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        caseInsensitive.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        let ordered = (exactCase + caseInsensitive).prefix(limit)

        return ordered.map { name in
            let childURL = query.directoryURL.appendingPathComponent(name, isDirectory: true)
            let display = query.displayPrefix + name + "/"
            return PathCompletionItem(displayPath: display, url: childURL, name: name)
        }
    }

    /// Lists subdirectory names (including symlinks pointing to directories) inside `directoryURL`.
    public static func listSubdirectories(in directoryURL: URL) -> [String] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else { return [] }
        var names: [String] = []
        names.reserveCapacity(urls.count)
        for url in urls {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isDirectory == true {
                names.append(url.lastPathComponent)
            } else if values?.isSymbolicLink == true {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                    names.append(url.lastPathComponent)
                }
            }
        }
        return names
    }
}

public struct LocationPickerFilterEntry: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case item
        case header
        case separator
    }

    public let id: String
    public let kind: Kind
    public let title: String
    public let searchableText: String

    public init(id: String, kind: Kind, title: String, searchableText: String = "") {
        self.id = id
        self.kind = kind
        self.title = title
        self.searchableText = searchableText
    }
}

public enum LocationPickerFilter {
    /// Filters location-picker rows using whitespace-separated tokens matched case- and diacritic-insensitively,
    /// pruning empty section headers and deduplicating or trimming section separators.
    public static func filter(
        _ entries: [LocationPickerFilterEntry],
        query: String
    ) -> [LocationPickerFilterEntry] {
        let tokens = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        guard !tokens.isEmpty else { return entries }

        var result: [LocationPickerFilterEntry] = []
        var pendingSeparator: LocationPickerFilterEntry?
        var pendingHeader: LocationPickerFilterEntry?

        for entry in entries {
            switch entry.kind {
            case .separator:
                pendingSeparator = entry
                pendingHeader = nil
            case .header:
                pendingHeader = entry
            case .item:
                let haystack = "\(entry.title) \(entry.searchableText)"
                let matches = tokens.allSatisfy { token in
                    haystack.range(
                        of: token,
                        options: [.caseInsensitive, .diacriticInsensitive]
                    ) != nil
                }
                guard matches else { continue }
                if !result.isEmpty, let separator = pendingSeparator {
                    result.append(separator)
                }
                pendingSeparator = nil
                if let header = pendingHeader {
                    result.append(header)
                    pendingHeader = nil
                }
                result.append(entry)
            }
        }
        return result
    }
}
