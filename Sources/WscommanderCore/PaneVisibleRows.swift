import Foundation

public struct PaneEntryStatistics: Sendable {
    public private(set) var entryCount = 0
    public private(set) var fileCount = 0
    public private(set) var folderCount = 0
    public private(set) var totalSize: Int64 = 0

    public init(entries: [PaneEntry] = [], recursiveSizes: [PaneEntryID: Int64] = [:]) {
        for entry in entries { add(entry, recursiveSize: recursiveSizes[entry.id] ?? 0) }
    }

    public mutating func add(_ entry: PaneEntry, recursiveSize: Int64) {
        guard entry.name != ".." else { return }
        entryCount += 1
        if entry.kind == .directory {
            folderCount += 1
            totalSize = saturatedAdd(totalSize, recursiveSize)
        } else {
            fileCount += 1
            totalSize = saturatedAdd(totalSize, Int64(clamping: entry.size ?? 0))
        }
    }

    public mutating func remove(_ entry: PaneEntry, recursiveSize: Int64) {
        guard entry.name != ".." else { return }
        entryCount = max(0, entryCount - 1)
        if entry.kind == .directory {
            folderCount = max(0, folderCount - 1)
            totalSize = max(0, totalSize - recursiveSize)
        } else {
            fileCount = max(0, fileCount - 1)
            totalSize = max(0, totalSize - Int64(clamping: entry.size ?? 0))
        }
    }

    private func saturatedAdd(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let (result, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? Int64.max : result
    }
}

public struct PaneVisibleRowsInput: Sendable {
    public let sourceEntries: [PaneEntry]
    public let showHiddenFiles: Bool
    public let showOnlySelected: Bool
    public let selectedIDs: Set<PaneEntryID>
    public let query: String
    public let sort: DirectorySort
    public let locale: Locale
    public let recursiveSizes: [PaneEntryID: Int64]
    public let metadataSortValues: [PaneEntryID: String]
    public let directoriesFirst: Bool
    public let sortCaseSensitive: Bool
    public let preserveInputOrder: Bool

    public init(sourceEntries: [PaneEntry], showHiddenFiles: Bool, showOnlySelected: Bool,
                selectedIDs: Set<PaneEntryID>, query: String, sort: DirectorySort, locale: Locale,
                recursiveSizes: [PaneEntryID: Int64], metadataSortValues: [PaneEntryID: String],
                directoriesFirst: Bool, sortCaseSensitive: Bool, preserveInputOrder: Bool) {
        self.sourceEntries = sourceEntries
        self.showHiddenFiles = showHiddenFiles
        self.showOnlySelected = showOnlySelected
        self.selectedIDs = selectedIDs
        self.query = query
        self.sort = sort
        self.locale = locale
        self.recursiveSizes = recursiveSizes
        self.metadataSortValues = metadataSortValues
        self.directoriesFirst = directoriesFirst
        self.sortCaseSensitive = sortCaseSensitive
        self.preserveInputOrder = preserveInputOrder
    }
}

public struct PaneVisibleRowsResult: Sendable {
    public let entries: [PaneEntry]
    public let statistics: PaneEntryStatistics
}

public enum PaneVisibleRows {
    public static func metadataSortColumn(for sort: DirectorySort) -> PaneColumn? {
        switch sort.column {
        case .name, .extension, .size, .date, .attributes: nil
        default: PaneColumn(rawValue: sort.column.rawValue)
        }
    }

    public static func prepare(_ input: PaneVisibleRowsInput) -> PaneVisibleRowsResult {
        var entries: [PaneEntry] = []
        entries.reserveCapacity(input.sourceEntries.count)
        for entry in input.sourceEntries {
            if Task.isCancelled { return PaneVisibleRowsResult(entries: [], statistics: PaneEntryStatistics()) }
            guard (input.showHiddenFiles || !entry.name.hasPrefix(".")),
                  (!input.showOnlySelected || input.selectedIDs.contains(entry.id)),
                  (input.query.isEmpty || entry.name.range(of: input.query, options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX")) != nil) else { continue }
            entries.append(entry)
        }
        if !input.preserveInputOrder {
            if input.sort.column == .extension {
                var decorated = entries.map { ($0, ($0.name as NSString).pathExtension) }
                decorated.sort {
                    compare($0.0, $1.0, sort: input.sort, locale: input.locale,
                            directoriesFirst: input.directoriesFirst, caseSensitive: input.sortCaseSensitive,
                            leftExtension: $0.1, rightExtension: $1.1)
                }
                entries = decorated.map(\.0)
            } else {
                entries.sort {
                    compare($0, $1, sort: input.sort, locale: input.locale,
                            directoriesFirst: input.directoriesFirst, caseSensitive: input.sortCaseSensitive,
                            leftSortValue: input.metadataSortValues[$0.id], rightSortValue: input.metadataSortValues[$1.id])
                }
            }
        }
        return PaneVisibleRowsResult(entries: entries,
                                     statistics: PaneEntryStatistics(entries: entries, recursiveSizes: input.recursiveSizes))
    }

    private static func compare(_ lhs: PaneEntry, _ rhs: PaneEntry, sort: DirectorySort,
                                locale: Locale, directoriesFirst: Bool, caseSensitive: Bool,
                                leftExtension: String? = nil, rightExtension: String? = nil,
                                leftSortValue: String? = nil, rightSortValue: String? = nil) -> Bool {
        if directoriesFirst && (lhs.kind == .directory) != (rhs.kind == .directory) { return lhs.kind == .directory }
        if metadataSortColumn(for: sort) != nil {
            switch (leftSortValue, rightSortValue) {
            case (nil, nil): return lhs.name < rhs.name
            case (nil, _?): return false
            case (_?, nil): return true
            default: break
            }
        }
        let options: String.CompareOptions = caseSensitive ? [.numeric] : [.caseInsensitive, .numeric]
        let comparison: ComparisonResult
        switch sort.column {
        case .name:
            comparison = lhs.name.compare(rhs.name, options: options, locale: locale)
        case .extension:
            comparison = (leftExtension ?? "").compare(rightExtension ?? "", options: options, locale: locale)
        case .size:
            let left = lhs.size ?? 0, right = rhs.size ?? 0
            comparison = left == right ? .orderedSame : (left < right ? .orderedAscending : .orderedDescending)
        case .date:
            let left = lhs.modifiedAt ?? .distantPast, right = rhs.modifiedAt ?? .distantPast
            comparison = left == right ? .orderedSame : (left < right ? .orderedAscending : .orderedDescending)
        case .attributes:
            comparison = (lhs.attributes ?? "").compare(rhs.attributes ?? "", options: caseSensitive ? [] : [.caseInsensitive], locale: locale)
        default:
            comparison = (leftSortValue ?? "").compare(rightSortValue ?? "", options: options, locale: locale)
        }
        if comparison == .orderedSame { return lhs.name < rhs.name }
        return sort.ascending ? comparison == .orderedAscending : comparison == .orderedDescending
    }
}
