import Foundation
import Darwin

public enum SortColumn: String, Codable, Equatable, Sendable {
    case name
    case `extension`
    case size
    case date
    case attributes

}
public enum DirectorySort: String, Codable, Equatable, Sendable, CaseIterable {
    case nameAscending, nameDescending
    case extensionAscending, extensionDescending
    case sizeAscending, sizeDescending
    case dateAscending, dateDescending
    case attributesAscending, attributesDescending

    public var ascending: Bool {
        switch self {
        case .nameAscending, .extensionAscending, .sizeAscending, .dateAscending, .attributesAscending: true
        case .nameDescending, .extensionDescending, .sizeDescending, .dateDescending, .attributesDescending: false
        }
    }

    public var column: SortColumn {
        switch self {
        case .nameAscending, .nameDescending: .name
        case .extensionAscending, .extensionDescending: .extension
        case .sizeAscending, .sizeDescending: .size
        case .dateAscending, .dateDescending: .date
        case .attributesAscending, .attributesDescending: .attributes
        }
    }

    public func toggled(for column: SortColumn) -> DirectorySort {
        let ascending = self.column == column ? !self.ascending : true
        return switch (column, ascending) {
        case (.extension, true): .extensionAscending
        case (.extension, false): .extensionDescending
        case (.size, true): .sizeAscending
        case (.size, false): .sizeDescending
        case (.date, true): .dateAscending
        case (.date, false): .dateDescending
        case (.attributes, true): .attributesAscending
        case (.attributes, false): .attributesDescending
        case (_, true): .nameAscending
        case (_, false): .nameDescending
        }
    }
}

public struct FileEntry: Equatable, Sendable, Identifiable {
    public let url: URL
    public let name: String
    public let isDirectory: Bool
    public let size: Int64
    public let modifiedAt: Date?
    public let attributes: String

    public var id: String { url.path }

    public init(url: URL, name: String, isDirectory: Bool, size: Int64, modifiedAt: Date?, attributes: String = "") {
        self.url = url
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.modifiedAt = modifiedAt
        self.attributes = attributes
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
            case .name:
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
                                    size: fileStat.st_size, seconds: fileStat.st_mtimespec.tv_sec, nanoseconds: fileStat.st_mtimespec.tv_nsec))
        }
        return result
    }

    private static func bulkList(_ directory: URL) throws -> [FileEntry] {
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }

        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = UInt32(ATTR_CMN_RETURNED_ATTRS) | UInt32(ATTR_CMN_NAME) | UInt32(ATTR_CMN_OBJTYPE) |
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
                if returned.commonattr & UInt32(ATTR_CMN_OBJTYPE) != 0 {
                    objectType = field.loadUnaligned(as: fsobj_type_t.self)
                    field = field.advanced(by: MemoryLayout<fsobj_type_t>.size)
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
                                        attributes: attributes))
                cursor = recordEnd
            }
        }
        return result
    }

    private static func isDirectoryTarget(fd: Int32, name: String) -> Bool {
        var targetStat = stat()
        return fstatat(fd, name, &targetStat, 0) == 0 && targetStat.st_mode & S_IFMT == S_IFDIR
    }

    private static func makeEntry(url: URL, name: String, mode: mode_t, flags: UInt32, size: off_t,
                                  seconds: Int, nanoseconds: Int) -> FileEntry {
        let isDirectory = mode & S_IFMT == S_IFDIR
        let hidden = name.hasPrefix(".") || flags & UInt32(UF_HIDDEN) != 0
        let symbolicLink = mode & S_IFMT == S_IFLNK
        let attributes = "\((isDirectory ? "d" : "-"))\((mode & S_IRUSR != 0) ? "r" : "-")\((mode & S_IWUSR != 0) ? "w" : "-")\((mode & S_IXUSR != 0) ? "x" : "-")\(hidden ? "h" : "")\(symbolicLink ? "l" : "")"
        return FileEntry(url: url, name: name, isDirectory: isDirectory, size: isDirectory ? 0 : Int64(size),
                         modifiedAt: Date(timeIntervalSince1970: TimeInterval(seconds) + TimeInterval(nanoseconds) / 1_000_000_000),
                         attributes: attributes)
    }
}

public enum FileNamePattern {
    public struct Matcher {
        private let expressions: [NSRegularExpression]

        public init(patterns: String) {
            expressions = patterns.split(separator: ";").compactMap { part in
                let pattern = part.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !pattern.isEmpty else { return nil }
                let expression = pattern.reduce(into: "^") { result, character in
                    switch character {
                    case "*": result += ".*"
                    case "?": result += "."
                    default: result += NSRegularExpression.escapedPattern(for: String(character))
                    }
                } + "$"
                return try? NSRegularExpression(pattern: expression, options: [.caseInsensitive])
            }
        }

        public func matches(_ name: String) -> Bool {
            let range = NSRange(name.startIndex..<name.endIndex, in: name)
            return expressions.contains { $0.firstMatch(in: name, range: range) != nil }
        }
    }

}
public enum NavigationAction: Sendable {
    case open(URL)
    case up
    case home
    case back
    case forward
}

public struct NavigationPlan: Sendable {
    public let destination: URL
    fileprivate let origin: URL
    fileprivate let revision: UInt64
    fileprivate let intent: Intent

    fileprivate enum Intent: Sendable {
        case open
        case backward
        case forward
    }
}

public struct PaneNavigation: Sendable {
    public private(set) var location: URL
    private let home: URL
    private var history: [URL]
    private var historyIndex: Int
    private var revision: UInt64 = 0
    public private(set) var recentLocations: [URL]

    public init(location: URL, home: URL) {
        let start = location.standardizedFileURL
        self.location = start
        self.home = home.standardizedFileURL
        self.history = [start]
        self.historyIndex = 0
        self.recentLocations = [start]
    }

    public func prepare(_ action: NavigationAction) throws -> NavigationPlan? {
        let destination: URL
        let intent: NavigationPlan.Intent
        switch action {
        case .open(let url):
            guard url.isFileURL else { throw NavigationError.notAFileURL }
            destination = url.standardizedFileURL
            intent = .open
        case .up:
            destination = location.deletingLastPathComponent().standardizedFileURL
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

    @discardableResult
    public mutating func commit(_ plan: NavigationPlan) throws -> URL {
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

    public mutating func restoreRecentLocations(_ urls: [URL]) {
        recentLocations = Array(urls.suffix(20))
        if !recentLocations.contains(location) { recentLocations.append(location) }
        if recentLocations.count > 20 { recentLocations.removeFirst(recentLocations.count - 20) }
        revision &+= 1
    }
}
public struct PaneTabs: Sendable {
    public private(set) var navigations: [PaneNavigation]
    public private(set) var activeIndex: Int
    private let home: URL

    public init(paths: [String], activeIndex: Int, home: URL) {
        let validPaths = paths.isEmpty ? [home.path] : paths
        navigations = validPaths.map { PaneNavigation(location: URL(fileURLWithPath: $0, isDirectory: true), home: home) }
        self.activeIndex = min(max(activeIndex, 0), navigations.count - 1)
        self.home = home
    }

    public var activeNavigation: PaneNavigation {
        get { navigations[activeIndex] }
        set { navigations[activeIndex] = newValue }
    }

    @discardableResult
    public mutating func createTab(at location: URL) -> Int {
        navigations.append(PaneNavigation(location: location, home: home))
        activeIndex = navigations.count - 1
        return activeIndex
    }

    @discardableResult
    public mutating func switchToTab(at index: Int) -> Bool {
        guard navigations.indices.contains(index) else { return false }
        guard activeIndex != index else { return true }
        activeIndex = index
        return true
    }

    @discardableResult
    public mutating func closeActiveTab() -> Bool {
        guard navigations.count > 1 else { return false }
        navigations.remove(at: activeIndex)
        activeIndex = min(activeIndex, navigations.count - 1)
        return true
    }
    public mutating func restoreRecentLocations(_ urls: [URL]) {
        for index in navigations.indices {
            var navigation = navigations[index]
            navigation.restoreRecentLocations(urls)
            navigations[index] = navigation
        }
    }
}

public struct WorkspaceState: Codable, Equatable, Sendable {
    public var leftTabPaths: [String]
    public var rightTabPaths: [String]
    public var leftActiveTabIndex: Int
    public var rightActiveTabIndex: Int
    public var leftPath: String {
        get { leftTabPaths[leftActiveTabIndex] }
        set { leftTabPaths[leftActiveTabIndex] = newValue }
    }
    public var rightPath: String {
        get { rightTabPaths[rightActiveTabIndex] }
        set { rightTabPaths[rightActiveTabIndex] = newValue }
    }
    public var leftSort: DirectorySort
    public var rightSort: DirectorySort
    public var windowWidth: Double
    public var windowHeight: Double
    public var windowX: Double
    public var windowY: Double
    public var showHiddenFiles: Bool
    public var recentPaths: [String]

    public init(leftPath: String, rightPath: String, leftSort: DirectorySort = .nameAscending, rightSort: DirectorySort = .nameAscending, windowX: Double = 0, windowY: Double = 0, windowWidth: Double = 1100, windowHeight: Double = 680, showHiddenFiles: Bool = false, recentPaths: [String] = [], leftTabPaths: [String]? = nil, rightTabPaths: [String]? = nil, leftActiveTabIndex: Int = 0, rightActiveTabIndex: Int = 0) {
        self.leftTabPaths = Self.validPaths(leftTabPaths, fallback: leftPath)
        self.rightTabPaths = Self.validPaths(rightTabPaths, fallback: rightPath)
        self.leftActiveTabIndex = min(max(leftActiveTabIndex, 0), self.leftTabPaths.count - 1)
        self.rightActiveTabIndex = min(max(rightActiveTabIndex, 0), self.rightTabPaths.count - 1)
        self.leftSort = leftSort
        self.rightSort = rightSort
        self.windowX = windowX
        self.windowY = windowY
        self.windowWidth = windowWidth
        self.windowHeight = windowHeight
        self.showHiddenFiles = showHiddenFiles
        self.recentPaths = recentPaths
        self.leftPath = leftPath
        self.rightPath = rightPath
    }

    private static func validPaths(_ paths: [String]?, fallback: String) -> [String] {
        guard let paths, !paths.isEmpty, paths.allSatisfy({ !$0.isEmpty }) else { return [fallback] }
        return paths
    }
}

public struct WorkspaceStore: Sendable {
    private let fileURL: URL
    private let currentVersion = 5
    public init(fileURL: URL) { self.fileURL = fileURL }

    public func load() throws -> WorkspaceState {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return WorkspaceState(leftPath: FileManager.default.homeDirectoryForCurrentUser.path, rightPath: FileManager.default.homeDirectoryForCurrentUser.path)
        }
        let data = try Data(contentsOf: fileURL)
        let object = try JSONSerialization.jsonObject(with: data)
        guard let dictionary = object as? [String: Any], let version = dictionary["version"] as? Int else { throw WorkspaceStoreError.invalidDocument }
        guard (1...currentVersion).contains(version) else { throw WorkspaceStoreError.unsupportedVersion(version) }
        guard let left = dictionary["leftPath"] as? String, let right = dictionary["rightPath"] as? String else { throw WorkspaceStoreError.invalidDocument }
        let leftTabs: [String]
        let rightTabs: [String]
        let leftIndex: Int
        let rightIndex: Int
        if version >= 4 {
            guard let storedLeftTabs = dictionary["leftTabPaths"] as? [String],
                  !storedLeftTabs.isEmpty, storedLeftTabs.allSatisfy({ !$0.isEmpty }),
                  let storedRightTabs = dictionary["rightTabPaths"] as? [String],
                  !storedRightTabs.isEmpty, storedRightTabs.allSatisfy({ !$0.isEmpty }),
                  let storedLeftIndex = dictionary["leftActiveTabIndex"] as? Int,
                  let storedRightIndex = dictionary["rightActiveTabIndex"] as? Int else { throw WorkspaceStoreError.invalidDocument }
            leftTabs = storedLeftTabs
            rightTabs = storedRightTabs
            leftIndex = storedLeftIndex
            rightIndex = storedRightIndex
            guard leftTabs.indices.contains(leftIndex), rightTabs.indices.contains(rightIndex),
                  leftTabs[leftIndex] == left, rightTabs[rightIndex] == right else { throw WorkspaceStoreError.invalidDocument }
        } else {
            leftTabs = [left]
            rightTabs = [right]
            leftIndex = 0
            rightIndex = 0
        }
        let leftSort: DirectorySort
        let rightSort: DirectorySort
        if version == 5 {
            guard let leftRaw = dictionary["leftSort"] as? String,
                  let rightRaw = dictionary["rightSort"] as? String,
                  let storedLeftSort = DirectorySort(rawValue: leftRaw),
                  let storedRightSort = DirectorySort(rawValue: rightRaw) else { throw WorkspaceStoreError.invalidDocument }
            leftSort = storedLeftSort
            rightSort = storedRightSort
        } else {
            let legacySort = DirectorySort(rawValue: dictionary["sort"] as? String ?? "") ?? .nameAscending
            leftSort = legacySort
            rightSort = legacySort
        }
        return WorkspaceState(
            leftPath: left, rightPath: right,
            leftSort: leftSort,
            rightSort: rightSort,
            windowX: (dictionary["windowX"] as? NSNumber)?.doubleValue ?? 0,
            windowY: (dictionary["windowY"] as? NSNumber)?.doubleValue ?? 0,
            windowWidth: (dictionary["windowWidth"] as? NSNumber)?.doubleValue ?? 1100,
            windowHeight: (dictionary["windowHeight"] as? NSNumber)?.doubleValue ?? 680,
            showHiddenFiles: dictionary["showHiddenFiles"] as? Bool ?? false,
            recentPaths: dictionary["recentPaths"] as? [String] ?? [],
            leftTabPaths: leftTabs,
            rightTabPaths: rightTabs,
            leftActiveTabIndex: leftIndex,
            rightActiveTabIndex: rightIndex
        )
    }

    public func save(_ state: WorkspaceState) throws {
        let document: [String: Any] = [
            "version": currentVersion,
            "leftPath": state.leftPath,
            "rightPath": state.rightPath,
            "leftTabPaths": state.leftTabPaths,
            "rightTabPaths": state.rightTabPaths,
            "leftActiveTabIndex": state.leftActiveTabIndex,
            "rightActiveTabIndex": state.rightActiveTabIndex,
            "leftSort": state.leftSort.rawValue,
            "rightSort": state.rightSort.rawValue,
            "windowX": state.windowX,
            "windowY": state.windowY,
            "windowWidth": state.windowWidth,
            "windowHeight": state.windowHeight,
            "showHiddenFiles": state.showHiddenFiles,
            "recentPaths": state.recentPaths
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
        case .notAFileURL: return "Only local file locations can be opened."
        case .stalePlan: return "This navigation request was superseded by a newer location."
        }
    }
}
