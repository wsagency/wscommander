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
    private static let fileByteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter
    }()

    public static func formatSize(_ value: Int64, format: FileSizeFormat) -> String {
        let bytes = max(value, 0)
        switch format {
        case .bytes: return "\(bytes) B"
        case .kilobytes: return String(format: "%.1f KB", Double(bytes) / 1_000)
        case .megabytes: return String(format: "%.1f MB", Double(bytes) / 1_000_000)
        case .dynamic:
            guard bytes >= 1_024 else { return "\(bytes) B" }
            return fileByteFormatter.string(fromByteCount: bytes)
        }
    }

    public static func summary(visible: PaneEntryStatistics, selected: PaneEntryStatistics,
                               location: PaneLocation, connectionMessage: String,
                               sizeFormat: FileSizeFormat, capacityText: String,
                               showOnlySelected: Bool, watcherWarning: String?,
                               branch: PaneBranchStatus?) -> PaneStatusSummary {
        if let branch {
            let label = branch.selectedOnly ? "Selected branch view" : "Branch view"
            let loading = branch.isLoading ? " scanned…" : (branch.cancelled ? " cancelled" : "")
            let truncated = branch.truncated ? " · Truncated at 100,000 entries" : ""
            let inaccessible = branch.inaccessiblePaths.isEmpty ? "" :
                " · \(branch.inaccessiblePaths.count) inaccessible directories"
            return PaneStatusSummary(text: "\(label): \(branch.entryCount) entries\(loading)\(truncated)\(inaccessible)",
                                     toolTip: branch.inaccessiblePaths.joined(separator: "\n"))
        }
        let capacity = capacityText.isEmpty ? "" : " · \(capacityText)"
        var suffix = ""
        if case .archive = location { suffix = " · read-only archive" }
        if case .remote = location { suffix = " · \(connectionMessage)" }
        let message = "\(formatSize(selected.totalSize, format: sizeFormat)) / \(formatSize(visible.totalSize, format: sizeFormat)) in \(selected.fileCount) / \(visible.fileCount) files, \(selected.folderCount) / \(visible.folderCount) folders\(capacity)\(suffix)"
        let filterText = showOnlySelected ? " · Showing selected only" : ""
        return PaneStatusSummary(text: watcherWarning.map { "\(message)\(filterText) · Watching unavailable: \($0)" } ?? "\(message)\(filterText)",
                                 toolTip: "")
    }
}
