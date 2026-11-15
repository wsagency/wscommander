import Foundation

/// Formatting style for copying a directory listing.
public enum ListingExportStyle: Sendable {
    case namesOnly
    case fullPaths
    case detailed
}

/// Selection restoration result, including names that no longer exist in the listing.
public struct SelectionRestoreResult: Sendable, Equatable {
    public let selectedEntries: [FileEntry]
    public let missingNames: [String]

    public init(selectedEntries: [FileEntry], missingNames: [String]) {
        self.selectedEntries = selectedEntries
        self.missingNames = missingNames
    }
}

/// Errors returned when reading selection files.
public enum ListingExportError: Error, LocalizedError, Sendable {
    case invalidSelectionEncoding(URL)

    public var errorDescription: String? {
        switch self {
        case .invalidSelectionEncoding(let url): return String(localized: "The selection file is not valid UTF-8: \(url.path)", bundle: .main, comment: "Selection file error.")
        }
    }
}

/// Formats file listings and saves or restores line-based selections.
public enum ListingExport {
    /// Formats names, full paths, or tab-separated details without changing entry order.
    public static func format(_ entries: [FileEntry], style: ListingExportStyle) -> String {
        switch style {
        case .namesOnly:
            return entries.map(\.name).joined(separator: "\n")
        case .fullPaths:
            return entries.map { $0.url.path }.joined(separator: "\n")
        case .detailed:
            return entries.map { entry in
                let date = entry.modifiedAt.map(iso8601String) ?? ""
                return [entry.name, String(entry.size), date, entry.attributes].joined(separator: "\t")
            }.joined(separator: "\n")
        }
    }

    /// Writes selected entry names as UTF-8, one name per line, using an atomic replacement.
    public static func saveSelection(_ entries: [FileEntry], to url: URL) throws {
        let text = entries.map(\.name).joined(separator: "\n")
        let contents = entries.isEmpty ? "" : text + "\n"
        try Data(contents.utf8).write(to: url, options: .atomic)
    }

    /// Restores selection by exact filename match against the available entries.
    public static func restoreSelection(fromText text: String, availableEntries: [FileEntry]) -> SelectionRestoreResult {
        let requestedNames = selectionNames(in: text)
        let requested = Set(requestedNames)
        let selected = availableEntries.filter { requested.contains($0.name) }
        let availableNames = Set(availableEntries.map(\.name))
        var reportedMissing: Set<String> = []
        let missing = requestedNames.filter { name in
            !availableNames.contains(name) && reportedMissing.insert(name).inserted
        }
        return SelectionRestoreResult(selectedEntries: selected, missingNames: missing)
    }

    /// Reads a UTF-8 selection file and restores exact name matches.
    public static func restoreSelection(from url: URL, availableEntries: [FileEntry]) throws -> SelectionRestoreResult {
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) else {
            throw ListingExportError.invalidSelectionEncoding(url)
        }
        return restoreSelection(fromText: text, availableEntries: availableEntries)
    }

    private static func selectionNames(in text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: true).map { line in
            line.last == "\r" ? String(line.dropLast()) : String(line)
        }
    }

    private static func iso8601String(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}
