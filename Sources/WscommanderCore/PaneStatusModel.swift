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
    public let text: String
    public let toolTip: String

    public init(text: String, toolTip: String) {
        self.text = text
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
                               location: PaneLocation, connectionMessage: String,
                               sizeFormat: FileSizeFormat, capacityText: String,
                               showOnlySelected: Bool, watcherWarning: String?,
                               branch: PaneBranchStatus?, locale: Locale = .current) -> PaneStatusSummary {
        if let branch {
            let label = String(localized: branch.selectedOnly ? "Selected branch view" : "Branch view")
            let count = String.localizedStringWithFormat(String(localized: "%1$lld entries"), Int64(branch.entryCount))
            let loading = branch.isLoading ? String(localized: " scanned…") : (branch.cancelled ? String(localized: " cancelled") : "")
            let truncated = branch.truncated ? String(localized: " · Truncated at 100,000 entries") : ""
            let inaccessible = branch.inaccessiblePaths.isEmpty ? "" :
                String.localizedStringWithFormat(String(localized: " · %1$lld inaccessible directories"), Int64(branch.inaccessiblePaths.count))
            let text = String.localizedStringWithFormat(
                String(localized: "%1$@: %2$@%3$@%4$@%5$@"), label, count, loading, truncated, inaccessible
            )
            return PaneStatusSummary(text: text, toolTip: branch.inaccessiblePaths.joined(separator: "\n"))
        }
        let selectedFiles = String.localizedStringWithFormat(String(localized: "%1$lld files"), Int64(selected.fileCount))
        let visibleFiles = String.localizedStringWithFormat(String(localized: "%1$lld files"), Int64(visible.fileCount))
        let selectedFolders = String.localizedStringWithFormat(String(localized: "%1$lld folders"), Int64(selected.folderCount))
        let visibleFolders = String.localizedStringWithFormat(String(localized: "%1$lld folders"), Int64(visible.folderCount))
        let counts = String.localizedStringWithFormat(
            String(localized: "%1$@ / %2$@ in %3$@ / %4$@"),
            selectedFiles, visibleFiles, selectedFolders, visibleFolders
        )
        let sizes = String.localizedStringWithFormat(
            String(localized: "%1$@ / %2$@ in %3$@"),
            formatSize(selected.totalSize, format: sizeFormat, locale: locale),
            formatSize(visible.totalSize, format: sizeFormat, locale: locale), counts
        )
        let capacity = capacityText.isEmpty ? "" :
            String.localizedStringWithFormat(String(localized: " · %1$@"), capacityText)
        let suffix: String
        if case .archive = location { suffix = String(localized: " · read-only archive") }
        else if case .remote = location { suffix = String.localizedStringWithFormat(String(localized: " · %1$@"), connectionMessage) }
        else { suffix = "" }
        let filterText = showOnlySelected ? String(localized: " · Showing selected only") : ""
        let message = "\(sizes)\(capacity)\(suffix)\(filterText)"
        let text = watcherWarning.map {
            String.localizedStringWithFormat(String(localized: "%1$@ · Watching unavailable: %2$@"), message, $0)
        } ?? message
        return PaneStatusSummary(text: text, toolTip: "")
    }
}
