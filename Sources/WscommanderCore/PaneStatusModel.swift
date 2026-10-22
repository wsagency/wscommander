import Foundation

public struct PaneBranchStatus: Sendable {
    public let selectedOnly: Bool
    public let entryCount: Int
    public let isLoading: Bool
    public let cancelled: Bool
    public let truncated: Bool
    public let inaccessiblePaths: [String]

    public init(selectedOnly: Bool, entryCount: Int, isLoading: Bool, cancelled: Bool,
                truncated: Bool, inaccessiblePaths: [String]) {
        self.selectedOnly = selectedOnly
        self.entryCount = entryCount
        self.isLoading = isLoading
        self.cancelled = cancelled
        self.truncated = truncated
        self.inaccessiblePaths = inaccessiblePaths
    }
}

public struct PaneStatusSummary: Sendable {
    public let selectedSizeText: String
    public let visibleSizeText: String
    public let selectedFileCount: Int
    public let visibleFileCount: Int
    public let selectedFolderCount: Int
    public let visibleFolderCount: Int
    public let branch: PaneBranchStatus?
    public let toolTip: String

    public init(selectedSizeText: String, visibleSizeText: String,
                selectedFileCount: Int, visibleFileCount: Int,
                selectedFolderCount: Int, visibleFolderCount: Int,
                branch: PaneBranchStatus?, toolTip: String) {
        self.selectedSizeText = selectedSizeText
        self.visibleSizeText = visibleSizeText
        self.selectedFileCount = selectedFileCount
        self.visibleFileCount = visibleFileCount
        self.selectedFolderCount = selectedFolderCount
        self.visibleFolderCount = visibleFolderCount
        self.branch = branch
        self.toolTip = toolTip
    }
}

public enum PaneStatusModel {
    private static func formatSizeUsingLocale(_ value: Int64, format: FileSizeFormat, locale: Locale) -> String {
        let allowedUnits: ByteCountFormatStyle.Units
        switch format {
        case .bytes: allowedUnits = .bytes
        case .kilobytes: allowedUnits = .kb
        case .megabytes: allowedUnits = .mb
        case .dynamic: allowedUnits = .all
        }
        return max(value, 0).formatted(
            .byteCount(style: .file, allowedUnits: allowedUnits, spellsOutZero: false,
                      includesActualByteCount: false).locale(locale)
        )
    }

    public static func formatSize(_ value: Int64, format: FileSizeFormat, locale: Locale = .current) -> String {
        formatSizeUsingLocale(value, format: format, locale: locale)
    }

    public static func summary(visible: PaneEntryStatistics, selected: PaneEntryStatistics,
                               sizeFormat: FileSizeFormat, branch: PaneBranchStatus?,
                               locale: Locale = .current) -> PaneStatusSummary {
        PaneStatusSummary(
            selectedSizeText: formatSize(selected.totalSize, format: sizeFormat, locale: locale),
            visibleSizeText: formatSize(visible.totalSize, format: sizeFormat, locale: locale),
            selectedFileCount: selected.fileCount,
            visibleFileCount: visible.fileCount,
            selectedFolderCount: selected.folderCount,
            visibleFolderCount: visible.folderCount,
            branch: branch,
            toolTip: branch?.inaccessiblePaths.joined(separator: "\n") ?? ""
        )
    }
}
