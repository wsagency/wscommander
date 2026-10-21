import XCTest
@testable import WscommanderCore

final class KeyBindingTests: XCTestCase {
    func testFunctionKeyModifiersAndKeypadKeysRemainDistinct() {
        let controlF8 = KeyBinding(key: .function(8), modifiers: [.control], scope: .pane)
        let unmodifiedF8 = KeyBinding(key: .function(8), scope: .pane)
        let keypadPlus = KeyBinding(key: .keypadPlus, scope: .pane)
        let characterPlus = KeyBinding(key: .character("+"), scope: .pane)
        let enter = KeyBinding(key: .returnKey, scope: .pane)
        let keypadEnter = KeyBinding(key: .keypadEnter, scope: .pane)
        let help = KeyBinding(key: .help, scope: .pane)
        let insert = KeyBinding(key: .insert, scope: .pane)

        XCTAssertNotEqual(controlF8, unmodifiedF8)
        XCTAssertNotEqual(keypadPlus, characterPlus)
        XCTAssertNotEqual(enter, keypadEnter)
        XCTAssertNotEqual(help, insert)
        XCTAssertEqual(controlF8, try JSONDecoder().decode(KeyBinding.self, from: JSONEncoder().encode(controlF8)))
    }

    func testConflictAnalysisReportsDuplicateBindingsAndReservedSystemShortcuts() throws {
        let binding = KeyBinding(key: .function(2), modifiers: [.shift], scope: .pane)
        let spotlight = KeyBinding(key: .space, modifiers: [.command], scope: .application)
        let ids = [CommandID("file.rename"), CommandID("mark.compareDirectories"), CommandID("app.palette")]
        let bindings = [
            ids[0]: [binding],
            ids[1]: [binding],
            ids[2]: [spotlight]
        ]
        let conflicts = KeyBindingAnalyzer.conflicts(
            in: bindings,
            reserved: KeyBindingAnalyzer.macOSReservedBindings
        )

        XCTAssertEqual(conflicts.count, 2)
        XCTAssertTrue(conflicts.contains { $0.firstCommand == ids[0] && $0.secondCommand == ids[1] })
        XCTAssertTrue(conflicts.contains { $0.firstCommand == ids[2] && $0.reservedReason != nil })
    }

    func testPresetCatalogContainsTCAndMacOSStandardProfiles() throws {
        XCTAssertEqual(Set(KeyBindingPreset.allCases), [.totalCommander, .macOSStandard])
        XCTAssertFalse(BuiltInCommands.definitions.isEmpty)
        XCTAssertTrue(BuiltInCommands.definitions.contains { $0.id.rawValue == "file.copy" })
        let registry = try CommandRegistry(definitions: BuiltInCommands.definitions)
        XCTAssertEqual(registry.command(id: "file.inspect")?.bindings(for: .macOSStandard),
                       [KeyBinding(key: .function(3), scope: .pane)])
        XCTAssertEqual(registry.command(id: "file.copyClipboard")?.bindings(for: .macOSStandard),
                       [KeyBinding(key: .character("c"), modifiers: [.command], scope: .pane)])
        let briefUp = KeyBinding(key: .arrow(.up), scope: .paneBrief)
        XCTAssertTrue(registry.command(id: "pane.cursorUp")?.bindings(for: .totalCommander).contains(briefUp) == true)
        XCTAssertFalse(registry.command(id: "pane.cursorUp")?.bindings(for: .totalCommander)
            .contains(KeyBinding(key: .arrow(.up), scope: .pane)) == true)
    }

    func testConnectToServerCommandKBindingIsConflictFreeInBothPresets() throws {
        let registry = try CommandRegistry(definitions: BuiltInCommands.definitions)
        let command = CommandID("net.connectServer")
        let commandK = KeyBinding(key: .character("k"), modifiers: [.command], scope: .pane)
        XCTAssertEqual(registry.command(id: command)?.bindings(for: .totalCommander), [commandK])
        XCTAssertEqual(registry.command(id: command)?.bindings(for: .macOSStandard), [commandK])
        for preset in KeyBindingPreset.allCases {
            let bindings = Dictionary(uniqueKeysWithValues: registry.commands.map { ($0.id, $0.bindings(for: preset)) })
            let conflicts = KeyBindingAnalyzer.conflicts(in: bindings)
            XCTAssertFalse(conflicts.contains { $0.firstCommand == command || $0.secondCommand == command },
                           "Connect to Server has a conflicting binding in \(preset)")
        }
    }
}

final class CommandRegistryTests: XCTestCase {
    func testRegistryRejectsDuplicateStableIdentifiers() {
        let duplicate = CommandDefinition(id: "file.copy", titleKey: "Copy", category: .file,
                                          surfaces: [.menu, .palette])
        XCTAssertThrowsError(try CommandRegistry(definitions: [duplicate, duplicate])) { error in
            XCTAssertEqual(error as? CommandRegistryError, .duplicateIdentifier(CommandID("file.copy")))
        }
    }

    func testBuiltInRegistryHasUniqueIDsAndCommandsForEverySurface() throws {
        let registry = try CommandRegistry(definitions: BuiltInCommands.definitions)
        XCTAssertEqual(registry.commands.count, Set(registry.commands.map(\.id)).count)
        for surface in CommandSurface.allCases {
            XCTAssertTrue(registry.commands.contains { $0.surfaces.contains(surface) }, "Missing \(surface) command")
        }
        XCTAssertTrue(registry.command(id: "archive.pack")?.surfaces.contains(.menu) == true)
        XCTAssertTrue(registry.command(id: "file.undoLastBatchRename")?.surfaces.contains(.menu) == true)
    }

    func testAvailabilityUsesTypedPaneCapabilitiesAndContext() throws {
        let command = CommandDefinition(id: "file.trash", titleKey: "Move to Trash", category: .file,
                                        surfaces: [.menu, .palette], availability: .requiresPaneCapabilities([.delete]))
        let local = CommandAvailabilityContext(locationKind: .local, capabilities: [.delete], selectionCount: 1)
        let archive = CommandAvailabilityContext(locationKind: .archive, capabilities: [], selectionCount: 1)
        XCTAssertTrue(command.availability.evaluate(local).isAvailable)
        XCTAssertFalse(command.availability.evaluate(archive).isAvailable)
    }
}

final class SettingsStoreTests: XCTestCase {
    func testSettingsRoundTripUsesInjectedURLAndVersionedDocument() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("settings.json")
        let store = SettingsStore(url: url)
        var settings = ApplicationSettings.default
        settings.keyboard.preset = .macOSStandard
        settings.keyboard.bindings[CommandID("file.copy")] = [KeyBinding(key: .character("c"), modifiers: [.command], scope: .pane)]
        settings.general.startupLeft = .local(URL(fileURLWithPath: "/tmp/start-left", isDirectory: true))
        settings.general.showHiddenFiles = true
        settings.general.confirmDestructiveOperations = false
        settings.general.quickSearchMode = .typeSelect
        settings.panels.fontName = "Menlo"
        settings.panels.fontSize = 13
        settings.panels.rowDensity = .comfortable
        settings.panels.dateFormat = .iso8601
        settings.panels.sizeFormat = .megabytes
        settings.panels.iconsEnabled = false
        settings.panels.directoriesFirst = false
        settings.panels.sortCaseSensitive = true
        settings.operations.verifyCopiesWithChecksum = true
        settings.operations.cloneEnabled = false
        settings.operations.deleteBehavior = .permanent
        settings.operations.confirmPermanentDelete = true
        settings.viewerEditorTerminal.inspectorBehavior = .externalApplication
        settings.viewerEditorTerminal.externalViewerBundleIdentifier = "org.example.viewer"
        settings.viewerEditorTerminal.editorBundleIdentifier = "org.example.editor"
        settings.viewerEditorTerminal.terminalBundleIdentifier = "org.example.terminal"
        settings.remote.tlsDefault = .plainFTP
        settings.remote.connectTimeout = 15
        settings.remote.readTimeout = 45
        settings.remote.writeTimeout = 90
        settings.advanced.logLevel = .debug
        try store.save(settings)
        let loaded = try store.loadOrBackup()
        XCTAssertEqual(loaded.settings, settings)
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual(document["schemaVersion"] as? Int, SettingsStore.currentSchemaVersion)
    }

    func testCorruptAndUnknownSettingsAreBackedUpBeforeDefaultsAreReturned() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("settings.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not-json".utf8).write(to: url)
        let corrupt = try SettingsStore(url: url).loadOrBackup()
        XCTAssertEqual(corrupt.settings, .default)
        XCTAssertNotNil(corrupt.backupURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(corrupt.backupURL).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        try Data(#"{"schemaVersion":999}"#.utf8).write(to: url)
        let unknown = try SettingsStore(url: url).loadOrBackup()
        XCTAssertEqual(unknown.settings, .default)
        XCTAssertNotNil(unknown.backupURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(unknown.backupURL).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testSettingsChangesAreReportedWithMonotonicGeneration() throws {
        let settings = ApplicationSettings.default
        var revision = SettingsRevision(0)
        let first = try settings.applying(.setShowHiddenFiles(true), revision: revision)
        revision = first.revision
        XCTAssertTrue(first.changedKeys.contains(.showHiddenFiles))
        XCTAssertEqual(first.settings.general.showHiddenFiles, true)
        let unchanged = try first.settings.applying(.setShowHiddenFiles(true), revision: revision)
        XCTAssertTrue(unchanged.changedKeys.isEmpty)
        XCTAssertEqual(unchanged.revision, revision)
    }
}
