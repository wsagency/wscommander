import Foundation

/// Declarative out-of-process archive support. Templates expand to argv elements; no shell is involved.
public struct ExternalArchiverDefinition: Codable, Sendable, Equatable, Identifiable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let id: String
    public let displayName: String
    public let extensions: [String]
    public let magic: MagicSignature?
    public let executable: String
    public let templates: Templates
    public let password: [String]?
    public let listParser: ListParser

    public init(schemaVersion: Int = Self.currentSchemaVersion, id: String, displayName: String,
                extensions: [String], magic: MagicSignature? = nil, executable: String,
                templates: Templates, password: [String]? = nil, listParser: ListParser) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.displayName = displayName
        self.extensions = extensions
        self.magic = magic
        self.executable = executable
        self.templates = templates
        self.password = password
        self.listParser = listParser
    }

    public var isWritable: Bool { templates.add != nil && templates.delete != nil }

    public func validationError() -> String? {
        guard schemaVersion == Self.currentSchemaVersion else { return "unsupported schema version \(schemaVersion)" }
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "id must not be empty" }
        guard !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "displayName must not be empty" }
        guard !extensions.isEmpty, extensions.allSatisfy({ !$0.isEmpty && !$0.contains("/") }) else { return "extensions must contain filename suffixes" }
        guard !executable.isEmpty else { return "executable must not be empty" }
        if !executable.hasPrefix("/"), executable.contains("/") { return "executable must be an absolute path or a tool name" }
        if let listExecutable = templates.listExecutable,
           listExecutable.isEmpty || (!listExecutable.hasPrefix("/") && listExecutable.contains("/")) {
            return "listExecutable must be an absolute path or a tool name"
        }
        guard !templates.list.isEmpty, !templates.extractAll.isEmpty else { return "list and extractAll templates are required" }
        if templates.add == nil && templates.delete != nil || templates.add != nil && templates.delete == nil {
            return "add and delete templates must be provided together"
        }
        let knownPlaceholders: Set<String> = ["archive", "destination", "entries", "password", "sourceDirectory"]
        let templates = [templates.list, templates.extractAll]
            + [templates.extractEntries, templates.test, templates.add, templates.delete, password].compactMap { $0 }
        let placeholderPattern = try! NSRegularExpression(pattern: #"\{([A-Za-z]+)\}"#)
        for argument in templates.flatMap({ $0 }) {
            let range = NSRange(argument.startIndex..., in: argument)
            for match in placeholderPattern.matches(in: argument, range: range) {
                guard let nameRange = Range(match.range(at: 1), in: argument),
                      knownPlaceholders.contains(String(argument[nameRange])) else {
                    return "template contains an unknown placeholder"
                }
            }
        }
        if let magic, !magic.isValid { return "magic signature must contain an offset and non-empty hexadecimal bytes" }
        if listParser.kind == .regex {
            guard let pattern = listParser.pattern, !pattern.isEmpty else { return "regex parser pattern must not be empty" }
            guard (try? NSRegularExpression(pattern: pattern)) != nil else { return "regex parser pattern is invalid" }
            guard pattern.contains("(?<name>") else { return "regex parser requires a named name group" }
            if pattern.contains("(?<date>") && listParser.dateFormat == nil {
                return "regex parser date groups require a date format"
            }
        }
        return nil
    }

    public struct MagicSignature: Codable, Sendable, Equatable {
        public let offset: Int
        public let hexBytes: String
        public init(offset: Int, hexBytes: String) { self.offset = offset; self.hexBytes = hexBytes }
        fileprivate var isValid: Bool {
            guard offset >= 0 else { return false }
            let hex = hexBytes.replacingOccurrences(of: " ", with: "")
            return !hex.isEmpty && hex.count.isMultiple(of: 2) && hex.allSatisfy(\.isHexDigit)
        }
        public var bytes: Data? {
            guard isValid else { return nil }
            let hex = hexBytes.replacingOccurrences(of: " ", with: "")
            var result = Data(); result.reserveCapacity(hex.count / 2)
            var index = hex.startIndex
            while index < hex.endIndex {
                let end = hex.index(index, offsetBy: 2)
                guard let byte = UInt8(hex[index..<end], radix: 16) else { return nil }
                result.append(byte); index = end
            }
            return result
        }
    }

    public struct Templates: Codable, Sendable, Equatable {
        public let list: [String]
        public let extractAll: [String]
        public let extractEntries: [String]?
        public let test: [String]?
        public let add: [String]?
        public let delete: [String]?
        public let listExecutable: String?
        public init(list: [String], extractAll: [String], extractEntries: [String]? = nil,
                    test: [String]? = nil, add: [String]? = nil, delete: [String]? = nil,
                    listExecutable: String? = nil) {
            self.list = list; self.extractAll = extractAll; self.extractEntries = extractEntries
            self.test = test; self.add = add; self.delete = delete; self.listExecutable = listExecutable
        }
    }

    public struct ListParser: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable { case lsarJSON, regex, unrarTechnical, sevenZipTechnical }
        public let kind: Kind
        public let pattern: String?
        public let dateFormat: String?
        public let skipMarkers: [String]
        public init(kind: Kind, pattern: String? = nil, dateFormat: String? = nil, skipMarkers: [String] = []) {
            self.kind = kind; self.pattern = pattern; self.dateFormat = dateFormat; self.skipMarkers = skipMarkers
        }
        fileprivate var regex: Self? { kind == .regex ? self : nil }
    }
}

/// Versioned user definitions merged over built-ins by id.
public struct ExternalArchiverStore: Sendable {
    public static let currentSchemaVersion = 1
    public let url: URL
    public init(url: URL) { self.url = url }

    public func load(builtIns: [ExternalArchiverDefinition] = ExternalArchiverDefinition.builtIns) throws -> ExternalArchiverLoadResult {
        let users: [ExternalArchiverDefinition]
        var diagnostic: String?
        var backupURL: URL?
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                let data = try Data(contentsOf: url)
                let root = try JSONDecoder().decode(Document.self, from: data)
                guard root.schemaVersion == Self.currentSchemaVersion else {
                    throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: String(localized: "Unsupported schema version \(root.schemaVersion).", bundle: .main, comment: "Archiver definitions file error.")))
                }
                users = root.definitions
            } catch {
                let backup = url.appendingPathExtension("backup-\(UUID().uuidString)")
                try FileManager.default.moveItem(at: url, to: backup)
                users = []
                backupURL = backup
                diagnostic = String(localized: "The archiver definitions file was invalid and has been backed up: \(error.localizedDescription)", bundle: .main, comment: "Archiver definitions file error.")
            }
        } else { users = [] }

        var byID = Dictionary(uniqueKeysWithValues: builtIns.map { ($0.id, $0) })
        var invalid: [String] = []
        var seenUserIDs = Set<String>()
        for definition in users {
            guard seenUserIDs.insert(definition.id).inserted else {
                invalid.append("\(definition.id): duplicate definition id")
                continue
            }
            if let reason = definition.validationError() { invalid.append("\(definition.id): \(reason)"); continue }
            byID[definition.id] = definition
        }
        let known = byID.values.sorted { $0.id < $1.id }
        let active = known.filter { ExternalArchiverExecutable.isActive($0) }
        return ExternalArchiverLoadResult(definitions: active, knownDefinitions: known,
                                          invalidDefinitions: invalid, diagnostic: diagnostic, backupURL: backupURL)
    }

    public func save(_ definitions: [ExternalArchiverDefinition]) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(Document(schemaVersion: Self.currentSchemaVersion, definitions: definitions))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    private struct Document: Codable { let schemaVersion: Int; let definitions: [ExternalArchiverDefinition] }
}

public struct ExternalArchiverLoadResult: Sendable {
    public let definitions: [ExternalArchiverDefinition]
    public let knownDefinitions: [ExternalArchiverDefinition]
    public let invalidDefinitions: [String]
    public let diagnostic: String?
    public let backupURL: URL?
}

enum ExternalArchiverExecutable {
    static let searchDirectories = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
    static func resolve(_ executable: String, fileManager: FileManager = .default) -> String? {
        if executable.hasPrefix("/") { return fileManager.isExecutableFile(atPath: executable) ? executable : nil }
        guard !executable.isEmpty, !executable.contains("/"), executable != "." && executable != ".." else { return nil }
        for directory in searchDirectories {
            let candidate = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent(executable).path
            if fileManager.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }
    static func isActive(_ definition: ExternalArchiverDefinition) -> Bool {
        resolve(definition.executable) != nil
            && (definition.templates.listExecutable.map { resolve($0) != nil } ?? true)
    }
}

extension ExternalArchiverDefinition {
    public static let builtIns: [ExternalArchiverDefinition] = [
        ExternalArchiverDefinition(id: "unar", displayName: "The Unarchiver CLI",
            extensions: ["rar", "rar5", "cab", "lzh", "lha", "arj", "ace", "sit", "sitx"],
            executable: "unar",
            templates: .init(list: ["-j", "--", "{archive}"], extractAll: ["-D", "-q", "-o", "{destination}", "--", "{archive}"],
                             extractEntries: ["-D", "-q", "-o", "{destination}", "--", "{archive}", "{entries}"], listExecutable: "lsar"),
            listParser: .init(kind: .lsarJSON)),
        ExternalArchiverDefinition(id: "unrar", displayName: "unrar", extensions: ["rar", "rar5"],
            executable: "unrar",
            templates: .init(list: ["lt", "--", "{archive}"], extractAll: ["x", "-y", "-p-", "--", "{archive}", "{destination}/"],
                             extractEntries: ["x", "-y", "-p-", "--", "{archive}", "{entries}", "{destination}/"], test: ["t", "-p-", "{archive}"]),
            listParser: .init(kind: .unrarTechnical)),
        ExternalArchiverDefinition(id: "7zz", displayName: "7-Zip", extensions: ["7z", "rar", "cab", "lzh", "arj", "ace", "sit", "sitx"],
            executable: "7zz",
            templates: .init(list: ["l", "-slt", "--", "{archive}"], extractAll: ["x", "-y", "-o{destination}", "{archive}"],
                             extractEntries: ["x", "-y", "-o{destination}", "{archive}", "--", "{entries}"], test: ["t", "{archive}"]),
            listParser: .init(kind: .sevenZipTechnical)),
        ExternalArchiverDefinition(id: "7z", displayName: "7-Zip", extensions: ["7z", "rar", "cab", "lzh", "arj", "ace", "sit", "sitx"],
            executable: "7z",
            templates: .init(list: ["l", "-slt", "--", "{archive}"], extractAll: ["x", "-y", "-o{destination}", "{archive}"],
                             extractEntries: ["x", "-y", "-o{destination}", "{archive}", "--", "{entries}"], test: ["t", "{archive}"]),
            listParser: .init(kind: .sevenZipTechnical))
    ]
}
