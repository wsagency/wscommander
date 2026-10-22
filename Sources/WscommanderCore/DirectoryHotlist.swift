import Foundation

/// Errors raised while editing or persisting a directory hotlist.
public enum DirectoryHotlistError: Error, LocalizedError, Sendable {
    case invalidEntry
    case invalidIndex(Int)
    case unsupportedSchemaVersion(Int)
    case invalidDocument

    public var errorDescription: String? {
        switch self {
        case .invalidEntry:
            return String(localized: "A hotlist entry must have a nonempty name and path.", bundle: .main, comment: "Hotlist error for an entry without a name or path.")
        case .invalidIndex(let index):
            return String(localized: "The hotlist index is out of range: \(index).", bundle: .main, comment: "Hotlist error for an invalid entry index.")
        case .unsupportedSchemaVersion(let version):
            return String(localized: "Unsupported directory hotlist schema version: \(version).", bundle: .main, comment: "Hotlist error for an unsupported document schema version.")
        case .invalidDocument:
            return String(localized: "The directory hotlist document is invalid.", bundle: .main, comment: "Hotlist error for an invalid persisted document.")
        }
    }
}

/// One ordered hotlist destination, optionally assigned to a submenu/group and shortcut.
public struct DirectoryHotlistEntry: Codable, Equatable, Sendable, Identifiable {
    /// Stable identifier used when reordering entries.
    public let id: UUID
    /// User-visible hotlist label.
    public var name: String
    /// Destination filesystem path.
    public var path: String
    /// Optional submenu or group label.
    public var group: String?
    /// Optional numeric keyboard shortcut index.
    public var shortcutIndex: Int?

    public init(
        id: UUID = UUID(),
        name: String,
        path: String,
        group: String? = nil,
        shortcutIndex: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.group = group
        self.shortcutIndex = shortcutIndex
    }
}

/// An ordered, editable Total Commander-style directory hotlist.
public struct DirectoryHotlist: Codable, Equatable, Sendable {
    /// Entries in display and navigation order.
    public private(set) var entries: [DirectoryHotlistEntry]

    public init(entries: [DirectoryHotlistEntry] = []) throws {
        guard entries.allSatisfy(Self.isValid) else { throw DirectoryHotlistError.invalidEntry }
        self.entries = entries
    }

    /// Adds a named entry at the end of the hotlist.
    @discardableResult
    public mutating func add(
        name: String,
        path: String,
        group: String? = nil,
        shortcutIndex: Int? = nil
    ) throws -> DirectoryHotlistEntry {
        let entry = DirectoryHotlistEntry(
            name: name,
            path: path,
            group: group,
            shortcutIndex: shortcutIndex
        )
        guard Self.isValid(entry) else { throw DirectoryHotlistError.invalidEntry }
        entries.append(entry)
        return entry
    }

    /// Adds the current directory unless its standardized path is already present.
    @discardableResult
    public mutating func addCurrentDirectory(
        _ directory: URL,
        name: String? = nil,
        group: String? = nil,
        shortcutIndex: Int? = nil
    ) throws -> Bool {
        let standardizedPath = directory.standardizedFileURL.path
        guard !entries.contains(where: { Self.standardizedPath($0.path) == standardizedPath }) else {
            return false
        }
        let displayName = name ?? directory.lastPathComponent
        try add(name: displayName.isEmpty ? standardizedPath : displayName,
                path: standardizedPath,
                group: group,
                shortcutIndex: shortcutIndex)
        return true
    }

    /// Renames an entry without changing its order or destination.
    public mutating func rename(at index: Int, to name: String) throws {
        try validateIndex(index)
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DirectoryHotlistError.invalidEntry
        }
        entries[index].name = name
    }

    /// Removes and returns the entry at `index`.
    @discardableResult
    public mutating func remove(at index: Int) throws -> DirectoryHotlistEntry {
        try validateIndex(index)
        return entries.remove(at: index)
    }

    /// Moves an entry from one position to another, preserving all other ordering.
    public mutating func move(from sourceIndex: Int, to destinationIndex: Int) throws {
        try validateIndex(sourceIndex)
        guard destinationIndex >= 0, destinationIndex < entries.count else {
            throw DirectoryHotlistError.invalidIndex(destinationIndex)
        }
        let entry = entries.remove(at: sourceIndex)
        entries.insert(entry, at: destinationIndex)
    }

    /// Replaces the hotlist order with entries in the supplied identifier order.
    public mutating func reorder(by identifiers: [UUID]) throws {
        guard identifiers.count == entries.count,
              Set(identifiers).count == entries.count,
              Set(identifiers) == Set(entries.map(\.id)) else {
            throw DirectoryHotlistError.invalidEntry
        }
        let entriesByID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        entries = identifiers.compactMap { entriesByID[$0] }
    }

    private func validateIndex(_ index: Int) throws {
        guard entries.indices.contains(index) else { throw DirectoryHotlistError.invalidIndex(index) }
    }

    private static func isValid(_ entry: DirectoryHotlistEntry) -> Bool {
        !entry.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !entry.path.isEmpty &&
            (entry.shortcutIndex == nil || entry.shortcutIndex! >= 0)
    }

    private static func standardizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }
}

/// A versioned JSON persistence boundary for a caller-selected hotlist URL.
public struct DirectoryHotlistStore: Sendable {
    /// Current on-disk document schema version.
    public static let currentSchemaVersion = 1
    /// Caller-selected location of the JSON document.
    public let url: URL

    /// Creates a store bound to a JSON file URL.
    public init(url: URL) {
        self.url = url
    }

    /// Loads a hotlist, or returns an empty one when no store file exists.
    public func load() throws -> DirectoryHotlist {
        guard FileManager.default.fileExists(atPath: url.path) else { return try DirectoryHotlist() }
        do {
            let data = try Data(contentsOf: url)
            let document = try JSONDecoder().decode(Document.self, from: data)
            guard document.schemaVersion == Self.currentSchemaVersion else {
                throw DirectoryHotlistError.unsupportedSchemaVersion(document.schemaVersion)
            }
            return try DirectoryHotlist(entries: document.entries)
        } catch let error as DirectoryHotlistError {
            throw error
        } catch {
            throw DirectoryHotlistError.invalidDocument
        }
    }

    /// Atomically writes the current hotlist using the current schema version.
    /// The parent directory is created when it does not already exist.
    public func save(_ hotlist: DirectoryHotlist) throws {
        let document = Document(schemaVersion: Self.currentSchemaVersion, entries: hotlist.entries)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(document)
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    private struct Document: Codable {
        let schemaVersion: Int
        let entries: [DirectoryHotlistEntry]
    }
}
