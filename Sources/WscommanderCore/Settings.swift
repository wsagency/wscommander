import Foundation

public enum QuickSearchMode: String, Codable, Sendable {
    case typeToFilter
    case typeSelect
}

public enum RowDensity: String, Codable, Sendable {
    case compact
    case regular
    case comfortable
}

public enum PanelDateFormat: String, Codable, Sendable {
    case locale
    case iso8601
}

public enum FileSizeFormat: String, Codable, Sendable {
    case bytes
    case kilobytes
    case megabytes
    case dynamic
}

public enum DeleteBehavior: String, Codable, Sendable {
    case trash
    case permanent
}

public enum InspectorBehavior: String, Codable, Sendable {
    case internalLister
    case externalApplication
}

public enum RemoteTLSDefault: String, Codable, Sendable {
    case tls
    case plainFTP
}

public enum ApplicationLogLevel: String, Codable, Sendable {
    case errors
    case warnings
    case information
    case debug
}

public struct GeneralSettings: Codable, Equatable, Sendable {
    public var startupLeft: PaneLocation?
    public var startupRight: PaneLocation?
    public var showHiddenFiles: Bool
    public var confirmDestructiveOperations: Bool
    public var quickSearchMode: QuickSearchMode

    public init(startupLeft: PaneLocation? = nil, startupRight: PaneLocation? = nil,
                showHiddenFiles: Bool = false, confirmDestructiveOperations: Bool = true,
                quickSearchMode: QuickSearchMode = .typeToFilter) {
        self.startupLeft = startupLeft
        self.startupRight = startupRight
        self.showHiddenFiles = showHiddenFiles
        self.confirmDestructiveOperations = confirmDestructiveOperations
        self.quickSearchMode = quickSearchMode
    }
}

public struct PanelSettings: Codable, Equatable, Sendable {
    public var fontName: String
    public var fontSize: Double
    public var rowDensity: RowDensity
    public var dateFormat: PanelDateFormat
    public var sizeFormat: FileSizeFormat
    public var iconsEnabled: Bool
    public var directoriesFirst: Bool
    public var sortCaseSensitive: Bool

    public init(fontName: String = "system", fontSize: Double = 12,
                rowDensity: RowDensity = .regular, dateFormat: PanelDateFormat = .locale,
                sizeFormat: FileSizeFormat = .dynamic, iconsEnabled: Bool = true,
                directoriesFirst: Bool = true, sortCaseSensitive: Bool = false) {
        self.fontName = fontName
        self.fontSize = fontSize
        self.rowDensity = rowDensity
        self.dateFormat = dateFormat
        self.sizeFormat = sizeFormat
        self.iconsEnabled = iconsEnabled
        self.directoriesFirst = directoriesFirst
        self.sortCaseSensitive = sortCaseSensitive
    }
}

public struct OperationSettings: Codable, Equatable, Sendable {
    public var verifyCopiesWithChecksum: Bool
    public var cloneEnabled: Bool
    public var deleteBehavior: DeleteBehavior
    public var confirmPermanentDelete: Bool

    public init(verifyCopiesWithChecksum: Bool = false, cloneEnabled: Bool = true,
                deleteBehavior: DeleteBehavior = .trash, confirmPermanentDelete: Bool = true) {
        self.verifyCopiesWithChecksum = verifyCopiesWithChecksum
        self.cloneEnabled = cloneEnabled
        self.deleteBehavior = deleteBehavior
        self.confirmPermanentDelete = confirmPermanentDelete
    }
}

public struct ViewerEditorTerminalSettings: Codable, Equatable, Sendable {
    public var inspectorBehavior: InspectorBehavior
    public var externalViewerBundleIdentifier: String?
    public var editorBundleIdentifier: String?
    public var terminalBundleIdentifier: String

    public init(inspectorBehavior: InspectorBehavior = .internalLister,
                externalViewerBundleIdentifier: String? = nil,
                editorBundleIdentifier: String? = nil,
                terminalBundleIdentifier: String = "com.apple.Terminal") {
        self.inspectorBehavior = inspectorBehavior
        self.externalViewerBundleIdentifier = externalViewerBundleIdentifier
        self.editorBundleIdentifier = editorBundleIdentifier
        self.terminalBundleIdentifier = terminalBundleIdentifier
    }
}

public struct RemoteSettings: Codable, Equatable, Sendable {
    public var tlsDefault: RemoteTLSDefault
    public var connectTimeout: Double
    public var readTimeout: Double
    public var writeTimeout: Double

    public init(tlsDefault: RemoteTLSDefault = .tls, connectTimeout: Double = 20,
                readTimeout: Double = 60, writeTimeout: Double = 60) {
        self.tlsDefault = tlsDefault
        self.connectTimeout = connectTimeout
        self.readTimeout = readTimeout
        self.writeTimeout = writeTimeout
    }
}

public struct AdvancedSettings: Codable, Equatable, Sendable {
    public var logLevel: ApplicationLogLevel

    public init(logLevel: ApplicationLogLevel = .warnings) { self.logLevel = logLevel }
}

public struct KeyboardSettings: Codable, Equatable, Sendable {
    public var preset: KeyBindingPreset
    public var bindings: [CommandID: [KeyBinding]]
    public var recentCommands: [CommandID]

    public init(preset: KeyBindingPreset = .totalCommander,
                bindings: [CommandID: [KeyBinding]] = [:], recentCommands: [CommandID] = []) {
        self.preset = preset
        self.bindings = bindings
        self.recentCommands = recentCommands
    }
}

public struct ApplicationSettings: Codable, Equatable, Sendable {
    public var general: GeneralSettings
    public var panels: PanelSettings
    public var operations: OperationSettings
    public var viewerEditorTerminal: ViewerEditorTerminalSettings
    public var keyboard: KeyboardSettings
    public var remote: RemoteSettings
    public var advanced: AdvancedSettings

    public init(general: GeneralSettings = GeneralSettings(), panels: PanelSettings = PanelSettings(),
                operations: OperationSettings = OperationSettings(),
                viewerEditorTerminal: ViewerEditorTerminalSettings = ViewerEditorTerminalSettings(),
                keyboard: KeyboardSettings = KeyboardSettings(), remote: RemoteSettings = RemoteSettings(),
                advanced: AdvancedSettings = AdvancedSettings()) {
        self.general = general
        self.panels = panels
        self.operations = operations
        self.viewerEditorTerminal = viewerEditorTerminal
        self.keyboard = keyboard
        self.remote = remote
        self.advanced = advanced
    }

    public static let `default` = ApplicationSettings()

    public func applying(_ mutation: SettingsMutation, revision: SettingsRevision) throws -> SettingsChange {
        var result = self
        let changedKey: SettingsChangedKey
        switch mutation {
        case .setShowHiddenFiles(let value):
            guard result.general.showHiddenFiles != value else {
                return SettingsChange(settings: self, revision: revision, changedKeys: [])
            }
            result.general.showHiddenFiles = value
            changedKey = .showHiddenFiles
        case .setKeyboardPreset(let value):
            guard result.keyboard.preset != value else {
                return SettingsChange(settings: self, revision: revision, changedKeys: [])
            }
            result.keyboard.preset = value
            changedKey = .keyboardPreset
        case .setBindings(let value):
            guard result.keyboard.bindings != value else {
                return SettingsChange(settings: self, revision: revision, changedKeys: [])
            }
            result.keyboard.bindings = value
            changedKey = .keyBindings
        }
        return SettingsChange(settings: result, revision: SettingsRevision(revision.rawValue + 1), changedKeys: [changedKey])
    }
}

public enum SettingsMutation: Sendable {
    case setShowHiddenFiles(Bool)
    case setKeyboardPreset(KeyBindingPreset)
    case setBindings([CommandID: [KeyBinding]])
}

public enum SettingsChangedKey: String, Hashable, Sendable {
    case showHiddenFiles
    case keyboardPreset
    case keyBindings
    case recentCommands
    case startupLocations
    case confirmations
    case quickSearchMode
    case panels
    case operations
    case viewerEditorTerminal
    case remote
    case logging
}

public struct SettingsRevision: RawRepresentable, Codable, Equatable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public init(_ value: Int) { rawValue = value }
}

public struct SettingsChange: Equatable, Sendable {
    public let settings: ApplicationSettings
    public let revision: SettingsRevision
    public let changedKeys: Set<SettingsChangedKey>

    public init(settings: ApplicationSettings, revision: SettingsRevision, changedKeys: Set<SettingsChangedKey>) {
        self.settings = settings
        self.revision = revision
        self.changedKeys = changedKeys
    }
}

public enum SettingsStoreError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedSchemaVersion(Int)
    case backupFailed

    public var errorDescription: String? {
        switch self {
        case .unsupportedSchemaVersion(let version): "Unsupported settings schema version: \(version)."
        case .backupFailed: "The invalid settings file could not be backed up; it was left untouched."
        }
    }
}

public struct SettingsLoadResult: Equatable, Sendable {
    public let settings: ApplicationSettings
    public let diagnostic: String?
    public let backupURL: URL?
    public let wasMissing: Bool

    public init(settings: ApplicationSettings, diagnostic: String? = nil, backupURL: URL? = nil,
                wasMissing: Bool = false) {
        self.settings = settings
        self.diagnostic = diagnostic
        self.backupURL = backupURL
        self.wasMissing = wasMissing
    }
}

/// Versioned JSON settings persistence. Invalid or unknown-version documents are preserved as backups.
public struct SettingsStore: Sendable {
    public static let currentSchemaVersion = 1
    public let url: URL

    public init(url: URL) { self.url = url }

    public func loadOrBackup() throws -> SettingsLoadResult {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return SettingsLoadResult(settings: .default, wasMissing: true)
        }
        do {
            let data = try Data(contentsOf: url)
            let documentObject = try JSONSerialization.jsonObject(with: data)
            guard let root = documentObject as? [String: Any], let version = root["schemaVersion"] as? Int else {
                return try backupInvalidDocument(diagnostic: "The settings document has no schema version.")
            }
            guard version == Self.currentSchemaVersion else {
                return try backupInvalidDocument(diagnostic: "Unsupported settings schema version: \(version).")
            }
            do {
                let document = try JSONDecoder().decode(Document.self, from: data)
                return SettingsLoadResult(settings: document.settings)
            } catch {
                return try backupInvalidDocument(diagnostic: "The settings document is malformed: \(error.localizedDescription)")
            }
        } catch {
            return try backupInvalidDocument(diagnostic: "The settings document could not be read: \(error.localizedDescription)")
        }
    }

    public func save(_ settings: ApplicationSettings) throws {
        let document = Document(schemaVersion: Self.currentSchemaVersion, settings: settings)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(document)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    private func backupInvalidDocument(diagnostic: String) throws -> SettingsLoadResult {
        let backup = url.appendingPathExtension("backup-\(UUID().uuidString)")
        do {
            try FileManager.default.moveItem(at: url, to: backup)
        } catch {
            throw SettingsStoreError.backupFailed
        }
        return SettingsLoadResult(settings: .default, diagnostic: diagnostic, backupURL: backup)
    }

    private struct Document: Codable {
        let schemaVersion: Int
        let settings: ApplicationSettings
    }
}
