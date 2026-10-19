import Foundation

public enum DirectorySort: String, Codable, Equatable, Sendable {
    case nameAscending
    case nameDescending
}

public struct FileEntry: Equatable, Sendable, Identifiable {
    public let url: URL
    public let name: String
    public let isDirectory: Bool
    public let size: Int64
    public let modifiedAt: Date?

    public var id: String { url.path }

    public init(url: URL, name: String, isDirectory: Bool, size: Int64, modifiedAt: Date?) {
        self.url = url
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.modifiedAt = modifiedAt
    }
}

public struct DirectoryView: Sendable {
    public let entries: [FileEntry]

    public init(entries: [FileEntry], sort: DirectorySort, filter: String, showHiddenFiles: Bool = true) {
        let visible = entries.filter { entry in
            (showHiddenFiles || !entry.name.hasPrefix(".")) &&
            (filter.isEmpty || entry.name.range(of: filter, options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX")) != nil)
        }
        self.entries = visible.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            let comparison = lhs.name.compare(rhs.name, options: [.caseInsensitive, .numeric], locale: Locale(identifier: "en_US_POSIX"))
            if comparison == .orderedSame { return lhs.url.path < rhs.url.path }
            return sort == .nameAscending ? comparison == .orderedAscending : comparison == .orderedDescending
        }
    }
}

public protocol DirectoryListing: Sendable {
    func list(_ directory: URL) async throws -> [FileEntry]
}

public struct LocalDirectoryListing: DirectoryListing {
    public init() {}

    public func list(_ directory: URL) async throws -> [FileEntry] {
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey]
            let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys, options: [])
            var result: [FileEntry] = []
            result.reserveCapacity(urls.count)
            for url in urls {
                try Task.checkCancellation()
                let values = try url.resourceValues(forKeys: Set(keys))
                result.append(FileEntry(url: url, name: url.lastPathComponent, isDirectory: values.isDirectory ?? false, size: Int64(values.fileSize ?? 0), modifiedAt: nil))
            }
            return result
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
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
    public var sort: DirectorySort
    public var windowWidth: Double
    public var windowHeight: Double
    public var windowX: Double
    public var windowY: Double
    public var showHiddenFiles: Bool
    public var recentPaths: [String]

    public init(leftPath: String, rightPath: String, sort: DirectorySort = .nameAscending, windowX: Double = 0, windowY: Double = 0, windowWidth: Double = 1100, windowHeight: Double = 680, showHiddenFiles: Bool = false, recentPaths: [String] = [], leftTabPaths: [String]? = nil, rightTabPaths: [String]? = nil, leftActiveTabIndex: Int = 0, rightActiveTabIndex: Int = 0) {
        self.leftTabPaths = Self.validPaths(leftTabPaths, fallback: leftPath)
        self.rightTabPaths = Self.validPaths(rightTabPaths, fallback: rightPath)
        self.leftActiveTabIndex = min(max(leftActiveTabIndex, 0), self.leftTabPaths.count - 1)
        self.rightActiveTabIndex = min(max(rightActiveTabIndex, 0), self.rightTabPaths.count - 1)
        self.sort = sort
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
    private let currentVersion = 4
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
        if version == 4 {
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
        return WorkspaceState(
            leftPath: left, rightPath: right,
            sort: DirectorySort(rawValue: dictionary["sort"] as? String ?? "") ?? .nameAscending,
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
            "sort": state.sort.rawValue,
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
