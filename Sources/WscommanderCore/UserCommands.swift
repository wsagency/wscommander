import Foundation

/// Kinds of actions available from a configurable user-command button.
public enum UserCommandKind: Codable, Equatable, Sendable {
    case shell(command: String)
    case openApplication(bundlePath: String)
    case internalCommand(identifier: String)
    case directSMBCopy(routePath: String)
}

/// A single ordered user-command button definition.
public struct UserCommandEntry: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var title: String
    public var symbolName: String
    public var kind: UserCommandKind
    public var parameterTemplate: String
    public var startInPath: String?

    public init(
        id: UUID = UUID(),
        title: String,
        symbolName: String,
        kind: UserCommandKind,
        parameterTemplate: String = "",
        startInPath: String? = nil
    ) {
        self.id = id
        self.title = title
        self.symbolName = symbolName
        self.kind = kind
        self.parameterTemplate = parameterTemplate
        self.startInPath = startInPath
    }
}

/// Data used to substitute Total Commander parameter tokens in a user command.
public struct UserCommandParameters: Sendable, Equatable {
    public let sourcePath: String?
    public let targetPath: String?
    public let currentFileName: String?
    public let selectedNames: [String]
    public let selectedPaths: [String]

    public init(
        sourcePath: String? = nil,
        targetPath: String? = nil,
        currentFileName: String? = nil,
        selectedNames: [String] = [],
        selectedPaths: [String] = []
    ) {
        self.sourcePath = sourcePath
        self.targetPath = targetPath
        self.currentFileName = currentFileName
        self.selectedNames = selectedNames
        self.selectedPaths = selectedPaths
    }
}

/// Errors returned by user-command editing and persistence.
public enum UserCommandsError: Error, LocalizedError, Sendable, Equatable {
    case invalidEntry
    case invalidIndex(Int)
    case unsupportedSchemaVersion(Int)
    case invalidDocument

    public var errorDescription: String? {
        switch self {
        case .invalidEntry: return String(localized: "A user command must have a nonempty title.", bundle: .main, comment: "User command error.")
        case .invalidIndex(let index): return String(localized: "The user-command index is out of range: \(index).", bundle: .main, comment: "User command error.")
        case .unsupportedSchemaVersion(let version): return String(localized: "Unsupported user-command schema version: \(version).", bundle: .main, comment: "User command error.")
        case .invalidDocument: return String(localized: "The user-command document is invalid.", bundle: .main, comment: "User command error.")
        }
    }
}

/// Ordered, editable storage for button-bar and user-command entries.
public struct UserCommands: Codable, Equatable, Sendable {
    public private(set) var entries: [UserCommandEntry]

    public init(entries: [UserCommandEntry] = []) throws {
        guard entries.allSatisfy(Self.isValid) else { throw UserCommandsError.invalidEntry }
        self.entries = entries
    }

    /// Adds a command at the end of the configured list.
    @discardableResult
    public mutating func add(_ entry: UserCommandEntry) throws -> UserCommandEntry {
        guard Self.isValid(entry) else { throw UserCommandsError.invalidEntry }
        entries.append(entry)
        return entry
    }

    /// Removes and returns the command at the requested index.
    @discardableResult
    public mutating func remove(at index: Int) throws -> UserCommandEntry {
        try validateIndex(index)
        return entries.remove(at: index)
    }

    /// Moves an entry while retaining the relative order of all other entries.
    public mutating func move(from sourceIndex: Int, to destinationIndex: Int) throws {
        try validateIndex(sourceIndex)
        guard entries.indices.contains(destinationIndex) else {
            throw UserCommandsError.invalidIndex(destinationIndex)
        }
        let entry = entries.remove(at: sourceIndex)
        entries.insert(entry, at: destinationIndex)
    }

    /// Expands supported `%` tokens and shell-quotes each substituted value.
    public static func expandParameters(in template: String, using parameters: UserCommandParameters) -> String {
        let currentName = parameters.currentFileName ?? parameters.sourcePath.map {
            URL(fileURLWithPath: $0).lastPathComponent
        } ?? ""
        let nameWithoutExtension = (currentName as NSString).deletingPathExtension
        let fileExtension = URL(fileURLWithPath: currentName).pathExtension
        let replacements: [Character: String] = [
            "P": shellQuote(parameters.sourcePath ?? ""),
            "T": shellQuote(parameters.targetPath ?? ""),
            "N": shellQuote(currentName),
            "n": shellQuote(nameWithoutExtension),
            "E": shellQuote(fileExtension),
            "S": parameters.selectedNames.map(shellQuote).joined(separator: " "),
            "F": parameters.selectedPaths.map(shellQuote).joined(separator: " ")
        ]

        var output = ""
        var iterator = template.makeIterator()
        while let character = iterator.next() {
            guard character == "%", let token = iterator.next() else {
                output.append(character)
                continue
            }
            if token == "%" {
                output.append("%")
            } else if let replacement = replacements[token] {
                output.append(replacement)
            } else {
                output.append("%")
                output.append(token)
            }
        }
        return output
    }

    private func validateIndex(_ index: Int) throws {
        guard entries.indices.contains(index) else { throw UserCommandsError.invalidIndex(index) }
    }

    private static func isValid(_ entry: UserCommandEntry) -> Bool {
        !entry.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// Versioned JSON persistence for the user-command list.
public struct UserCommandsStore: Sendable {
    /// Current schema version written to disk.
    public static let currentSchemaVersion = 2
    /// URL of the JSON document.
    public let url: URL

    /// Creates a store for the supplied JSON URL.
    public init(url: URL) {
        self.url = url
    }

    /// Loads commands, returning an empty list if the document does not exist.
    public func load() throws -> UserCommands {
        guard FileManager.default.fileExists(atPath: url.path) else { return try UserCommands() }
        do {
            let data = try Data(contentsOf: url)
            let document = try JSONDecoder().decode(Document.self, from: data)
            let entries: [UserCommandEntry]
            switch document.schemaVersion {
            case Self.currentSchemaVersion:
                entries = document.entries
            case 1:
                entries = Self.migrateVersionOne(document.entries)
            default:
                throw UserCommandsError.unsupportedSchemaVersion(document.schemaVersion)
            }
            let commands = try UserCommands(entries: entries)
            if document.schemaVersion == 1 { try save(commands) }
            return commands
        } catch UserCommandsError.unsupportedSchemaVersion(let version) {
            throw UserCommandsError.unsupportedSchemaVersion(version)
        } catch {
            throw UserCommandsError.invalidDocument
        }
    }

    /// Atomically saves the current list, creating its parent directory if required.
    public func save(_ commands: UserCommands) throws {
        let document = Document(schemaVersion: Self.currentSchemaVersion, entries: commands.entries)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(document)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
    }

    private static func migrateVersionOne(_ entries: [UserCommandEntry]) -> [UserCommandEntry] {
        let identifiers = [
            "refresh": "navigation.refresh",
            "up": "navigation.goParent",
            "home": "navigation.goHome",
            "tree": "view.toggleDirectoryTree"
        ]
        return entries.map { entry in
            var migrated = entry
            if case .internalCommand(let identifier) = entry.kind,
               let stableID = identifiers[identifier] {
                migrated.kind = .internalCommand(identifier: stableID)
            }
            return migrated
        }
    }

    private struct Document: Codable {
        let schemaVersion: Int
        let entries: [UserCommandEntry]
    }
}
