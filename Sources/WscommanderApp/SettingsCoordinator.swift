import AppKit
import WscommanderCore
import os

@MainActor
enum ApplicationLog {
    private static var configuredLevel = ApplicationLogLevel.warnings
    private static let logger = Logger(subsystem: "io.wsagency.Wscommander", category: "Application")

    static func setLevel(_ level: ApplicationLogLevel) { configuredLevel = level }

    static func record(_ message: String, level: ApplicationLogLevel) {
        let threshold = priority(configuredLevel)
        guard priority(level) <= threshold else { return }
        switch level {
        case .errors: logger.error("\(message, privacy: .public)")
        case .warnings: logger.warning("\(message, privacy: .public)")
        case .information: logger.info("\(message, privacy: .public)")
        case .debug: logger.debug("\(message, privacy: .public)")
        }
    }

    private static func priority(_ level: ApplicationLogLevel) -> Int {
        switch level {
        case .errors: 0
        case .warnings: 1
        case .information: 2
        case .debug: 3
        }
    }
}

enum SettingsCoordinatorError: Error, LocalizedError {
    case persistenceBlocked

    var errorDescription: String? {
        String(localized: "Settings could not be loaded safely; the existing file has been left untouched.", comment: "Settings persistence error.")
    }
}

@MainActor
final class SettingsCoordinator {
    static let didChangeNotification = Notification.Name("WscommanderSettingsDidChange")

    private let store: SettingsStore
    private(set) var settings: ApplicationSettings = .default
    private var previewPanelSettings: PanelSettings?
    private(set) var revision = SettingsRevision(0)

    var effectivePanels: PanelSettings { previewPanelSettings ?? settings.panels }

    func setPreviewPanels(_ panels: PanelSettings?) {
        guard previewPanelSettings != panels else { return }
        previewPanelSettings = panels
        var snapshot = settings
        snapshot.panels = panels ?? settings.panels
        NotificationCenter.default.post(
            name: Self.didChangeNotification,
            object: self,
            userInfo: ["settings": snapshot, "revision": revision, "changedKeys": Set<SettingsChangedKey>([.panels, .workspaceTheme])]
        )
    }
    private(set) var loadDiagnostic: String?
    var onPersistenceError: ((Error) -> Void)?
    private(set) var persistenceBlocked = false
    private(set) var backupURL: URL?

    nonisolated static var defaultSettingsURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Wscommander", isDirectory: true)
            .appendingPathComponent("settings.json")
    }

    init(url: URL = SettingsCoordinator.defaultSettingsURL) {
        store = SettingsStore(url: url)
    }

    var settingsURL: URL { store.url }

    @discardableResult
    func load() throws -> SettingsLoadResult {
        do {
            let loaded = try store.loadOrBackup()
            settings = loaded.settings
            loadDiagnostic = loaded.diagnostic
            backupURL = loaded.backupURL
            persistenceBlocked = false
            return loaded
        } catch {
            persistenceBlocked = true
            loadDiagnostic = error.localizedDescription
            throw error
        }
    }

    @discardableResult
    func update(_ mutation: SettingsMutation) throws -> SettingsChange {
        let change = try settings.applying(mutation, revision: revision)
        return try commit(change)
    }

    func updateWorkspaceThemes(_ update: (inout PanelSettings) -> Void) throws {
        var updated = settings
        update(&updated.panels)
        try replace(with: updated, changedKeys: [.workspaceTheme])
    }

    func recordRecentCommand(_ id: CommandID) {
        var updated = settings
        let recent = ([id] + updated.keyboard.recentCommands.filter { $0 != id }).prefix(20)
        updated.keyboard.recentCommands = Array(recent)
        do {
            _ = try replace(with: updated, changedKeys: [.recentCommands])
        } catch {
            onPersistenceError?(error)
        }
    }

    @discardableResult
    func replace(with newSettings: ApplicationSettings,
                 changedKeys: Set<SettingsChangedKey>) throws -> SettingsChange {
        guard newSettings != settings else {
            return SettingsChange(settings: settings, revision: revision, changedKeys: [])
        }
        return try commit(SettingsChange(settings: newSettings,
                                         revision: SettingsRevision(revision.rawValue + 1),
                                         changedKeys: changedKeys))
    }

    @discardableResult
    func resetToDefaults() throws -> SettingsChange {
        try replace(with: .default,
                    changedKeys: [.showHiddenFiles, .keyboardPreset, .keyBindings, .recentCommands, .automaticFunctionKeys, .startupLocations,
                                  .confirmations, .quickSearchMode, .paneColumnLayouts, .panels, .workspaceTheme, .operations, .viewerEditorTerminal,
                                  .remote, .logging, .automation, .analytics])
    }

    private func commit(_ change: SettingsChange) throws -> SettingsChange {
        guard !persistenceBlocked else { throw SettingsCoordinatorError.persistenceBlocked }
        guard !change.changedKeys.isEmpty else { return change }
        try store.save(change.settings)
        previewPanelSettings = nil
        settings = change.settings
        revision = change.revision
        NotificationCenter.default.post(
            name: Self.didChangeNotification,
            object: self,
            userInfo: ["settings": settings, "revision": revision, "changedKeys": change.changedKeys]
        )
        return change
    }
}
