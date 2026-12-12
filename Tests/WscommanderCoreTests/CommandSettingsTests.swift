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
        let connect = CommandID("net.connectServer")
        let palette = CommandID("commandPalette.show")
        let controlK = KeyBinding(key: .character("k"), modifiers: [.control], scope: .pane)
        let commandK = KeyBinding(key: .character("k"), modifiers: [.command], scope: .pane)
        let shiftCommandP = KeyBinding(key: .character("p"), modifiers: [.command, .shift], scope: .pane)
        XCTAssertEqual(registry.command(id: connect)?.bindings(for: .totalCommander), [controlK])
        XCTAssertEqual(registry.command(id: connect)?.bindings(for: .macOSStandard), [controlK])
        XCTAssertEqual(registry.command(id: palette)?.bindings(for: .totalCommander), [commandK, shiftCommandP])
        XCTAssertEqual(registry.command(id: palette)?.bindings(for: .macOSStandard), [commandK, shiftCommandP])
        for preset in KeyBindingPreset.allCases {
            let bindings = Dictionary(uniqueKeysWithValues: registry.commands.map { ($0.id, $0.bindings(for: preset)) })
            let conflicts = KeyBindingAnalyzer.conflicts(in: bindings)
            XCTAssertFalse(conflicts.contains {
                $0.firstCommand == connect || $0.secondCommand == connect ||
                $0.firstCommand == palette || $0.secondCommand == palette
            }, "Connect to Server or Command Palette has a conflicting binding in \(preset)")
        }
    }
    func testListerSearchNavigationAndViewCommandsAreAvailableInBothPresets() throws {
        let registry = try CommandRegistry(definitions: BuiltInCommands.definitions)
        let ids: [CommandID] = ["lister.find", "lister.findNext", "lister.findPrevious", "lister.goToOffset",
                                "lister.toggleWrap", "lister.fontIncrease", "lister.fontDecrease",
                                "lister.fontReset", "lister.reload"]
        for preset in KeyBindingPreset.allCases {
            let bindings = Dictionary(uniqueKeysWithValues: registry.commands.map { ($0.id, $0.bindings(for: preset)) })
            let conflicts = KeyBindingAnalyzer.conflicts(in: bindings)
            for id in ids {
                let command = try XCTUnwrap(registry.command(id: id))
                XCTAssertFalse(command.bindings(for: preset).isEmpty, "\(id) has no binding in \(preset)")
                XCTAssertFalse(conflicts.contains { $0.firstCommand == id || $0.secondCommand == id },
                               "\(id) conflicts in \(preset)")
            }
        }
    }

    func testListerFindKeysStayScopedAwayFromPaneCommands() {
        func resolved(_ key: KeyCode, modifiers: KeyModifiers = [], scope: BindingScope,
                      preset: KeyBindingPreset) -> [CommandID] {
            let binding = KeyBinding(key: key, modifiers: modifiers, scope: scope)
            return BuiltInCommands.definitions
                .filter { $0.bindings(for: preset).contains(binding) }
                .map(\.id)
        }

        for preset in KeyBindingPreset.allCases {
            XCTAssertEqual(resolved(.function(3), scope: .pane, preset: preset), ["file.inspect"])
            XCTAssertEqual(resolved(.function(7), scope: .pane, preset: preset), ["file.createFolder"])
            XCTAssertEqual(resolved(.function(3), modifiers: [.shift], scope: .pane, preset: preset), [])
            XCTAssertEqual(resolved(.character("f"), modifiers: [.command], scope: .pane, preset: preset), ["search.find"])
            XCTAssertEqual(resolved(.character("g"), modifiers: [.command], scope: .pane, preset: preset), [])

            XCTAssertEqual(resolved(.function(3), scope: .lister, preset: preset), ["lister.findNext"])
            XCTAssertEqual(resolved(.function(7), scope: .lister, preset: preset), ["lister.find"])
            XCTAssertEqual(resolved(.function(3), modifiers: [.shift], scope: .lister, preset: preset), ["lister.findPrevious"])
            XCTAssertEqual(resolved(.character("f"), modifiers: [.command], scope: .lister, preset: preset), ["lister.find"])
            XCTAssertEqual(resolved(.character("g"), modifiers: [.command], scope: .lister, preset: preset), ["lister.findNext"])
        }
    }

    func testMainWindowKeyboardCommandsAreAvailableAndConflictFreeInBothPresets() throws {
        let registry = try CommandRegistry(definitions: BuiltInCommands.definitions)
        let expected: [(CommandID, KeyBinding)] = [
            ("pane.focusTabs", KeyBinding(key: .character("t"), modifiers: [.control, .shift], scope: .pane)),
            ("commandLine.focus", KeyBinding(key: .character("l"), modifiers: [.control], scope: .pane)),
            ("window.showOperations", KeyBinding(key: .character("o"), modifiers: [.command, .shift], scope: .pane)),
            ("pane.leftVolumeMenu", KeyBinding(key: .function(1), modifiers: [.option], scope: .pane)),
            ("pane.rightVolumeMenu", KeyBinding(key: .function(2), modifiers: [.option], scope: .pane))
        ]

        for (id, binding) in expected {
            let command = try XCTUnwrap(registry.command(id: id))
            XCTAssertTrue(command.surfaces.contains(.menu), "\(id) must appear in a menu")
            XCTAssertTrue(command.surfaces.contains(.palette), "\(id) must appear in the command palette")
            for preset in KeyBindingPreset.allCases {
                XCTAssertEqual(command.bindings(for: preset), [binding], "\(id) binding in \(preset)")
                let bindings = Dictionary(uniqueKeysWithValues: registry.commands.map { ($0.id, $0.bindings(for: preset)) })
                XCTAssertFalse(
                    KeyBindingAnalyzer.conflicts(in: bindings).contains {
                        $0.firstCommand == id || $0.secondCommand == id
                    },
                    "\(id) conflicts in \(preset)"
                )
            }
        }
    }
    func testLocalTextCommandsAreRebindableWithoutDefaultConflicts() throws {
        let registry = try CommandRegistry(definitions: BuiltInCommands.definitions)
        for preset in KeyBindingPreset.allCases {
            let bindings = Dictionary(uniqueKeysWithValues: registry.commands.map { ($0.id, $0.bindings(for: preset)) })
            let conflicts = KeyBindingAnalyzer.conflicts(in: bindings)
            for id: CommandID in ["file.openAsText", "file.forceEditAsText"] {
                let command = try XCTUnwrap(registry.command(id: id))
                XCTAssertEqual(command.availability, .localSelection(minimumCount: 1))
                XCTAssertTrue(command.surfaces.isSuperset(of: [.menu, .palette]))
                XCTAssertTrue(command.bindings(for: preset).isEmpty)
                XCTAssertFalse(conflicts.contains { $0.firstCommand == id || $0.secondCommand == id })
            }
        }
    }

    func testPermanentDeleteCommandHasPresetBindingsAndNoConflicts() throws {
        let registry = try CommandRegistry(definitions: BuiltInCommands.definitions)
        let id = CommandID("file.deletePermanently")
        let command = try XCTUnwrap(registry.command(id: id))
        XCTAssertEqual(command.titleKey, "Delete Permanently…")
        XCTAssertTrue(command.surfaces.contains(.menu))
        XCTAssertTrue(command.surfaces.contains(.palette))
        XCTAssertEqual(command.bindings(for: .totalCommander),
                       [KeyBinding(key: .function(8), modifiers: [.shift], scope: .pane)])
        XCTAssertEqual(command.bindings(for: .macOSStandard),
                       [KeyBinding(key: .deleteBackward, modifiers: [.option, .command], scope: .pane)])
        for preset in KeyBindingPreset.allCases {
            let bindings = Dictionary(uniqueKeysWithValues: registry.commands.map { ($0.id, $0.bindings(for: preset)) })
            XCTAssertFalse(KeyBindingAnalyzer.conflicts(in: bindings).contains {
                $0.firstCommand == id || $0.secondCommand == id
            }, "Delete Permanently conflicts in \(preset)")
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
    func testICloudCommandsRequireOnlyUbiquitousSelections() throws {
        let registry = try CommandRegistry(definitions: BuiltInCommands.definitions)
        let download = try XCTUnwrap(registry.command(id: "file.downloadNow"))
        let remove = try XCTUnwrap(registry.command(id: "file.removeDownload"))
        let local = CommandAvailabilityContext(locationKind: .local, selectionCount: 1)
        let ubiquitous = CommandAvailabilityContext(locationKind: .local, selectionCount: 2, ubiquitousSelectionCount: 2)
        let mixed = CommandAvailabilityContext(locationKind: .local, selectionCount: 2, ubiquitousSelectionCount: 1)
        XCTAssertFalse(download.availability.evaluate(local).isAvailable)
        XCTAssertFalse(remove.availability.evaluate(local).isAvailable)
        XCTAssertTrue(download.availability.evaluate(ubiquitous).isAvailable)
        XCTAssertTrue(remove.availability.evaluate(ubiquitous).isAvailable)
        XCTAssertFalse(download.availability.evaluate(mixed).isAvailable)
    }
    func testDirectorySortCanToggleEveryMetadataColumn() {
        for column in SortColumn.allCases {
            let base = column == .name ? DirectorySort.extensionAscending : .nameAscending
            let ascending = base.toggled(for: column)
            XCTAssertEqual(ascending.column, column)
            XCTAssertTrue(ascending.ascending)
            let descending = ascending.toggled(for: column)
            XCTAssertEqual(descending.column, column)
            XCTAssertFalse(descending.ascending)
        }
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
        settings.panels.leftColumns = [.name, .kind, .created, .permissions, .finderTags, .dimensions]
        settings.panels.rightColumns = [.name, .size, .modified]
        settings.panels.theme = .glassDark
        settings.operations.verifyCopiesWithChecksum = true
        settings.operations.cloneEnabled = false
        settings.operations.deleteBehavior = .permanent
        settings.operations.confirmPermanentDelete = true
        settings.operations.deleteConfirmationDefault = .cancel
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
    func testPanelColumnsMigrateDefaultsAndPersistPerPane() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("settings.json")
        var settings = ApplicationSettings.default
        settings.panels.leftColumns = [.name, .kind, .finderTags]
        settings.panels.rightColumns = [.name, .dimensions, .permissions]
        let store = SettingsStore(url: url)
        try store.save(settings)
        XCTAssertEqual(try store.loadOrBackup().settings.panels.leftColumns, [.name, .kind, .finderTags])
        XCTAssertEqual(try store.loadOrBackup().settings.panels.rightColumns, [.name, .dimensions, .permissions])

        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var storedSettings = try XCTUnwrap(document["settings"] as? [String: Any])
        var panels = try XCTUnwrap(storedSettings["panels"] as? [String: Any])
        panels.removeValue(forKey: "leftColumns")
        panels.removeValue(forKey: "rightColumns")
        storedSettings["panels"] = panels
        document["settings"] = storedSettings
        try JSONSerialization.data(withJSONObject: document).write(to: url)
        let migrated = try store.loadOrBackup().settings.panels
        XCTAssertEqual(migrated.leftColumns, [.name, .extension, .size, .modified, .attributes])
        XCTAssertEqual(migrated.rightColumns, [.name, .extension, .size, .modified, .attributes])
    }

    func testPanelColumnNormalizationKeepsNameAndRemovesDuplicates() {
        XCTAssertEqual(PanelSettings.normalized([.kind, .kind, .size]), [.name, .kind, .size])
    }

    func testThemeDefaultsAndMutationPreserveOtherPanelSettings() throws {
        let oldPanels = try JSONDecoder().decode(PanelSettings.self, from: Data(#"{"fontSize":15}"#.utf8))
        XCTAssertEqual(oldPanels.theme, .original)
        let futurePanels = try JSONDecoder().decode(PanelSettings.self, from: Data(#"{"theme":"future","fontSize":15}"#.utf8))
        XCTAssertEqual(futurePanels, oldPanels)
        let settings = ApplicationSettings(panels: oldPanels)
        let changed = try settings.applying(.setWorkspaceTheme(.nord), revision: SettingsRevision(3))
        XCTAssertEqual(changed.settings.panels.theme, .nord)
        XCTAssertEqual(changed.settings.panels.fontSize, 15)
        XCTAssertEqual(changed.changedKeys, [.workspaceTheme])
        XCTAssertEqual(changed.revision, SettingsRevision(4))
        let same = try changed.settings.applying(.setWorkspaceTheme(.nord), revision: changed.revision)
        XCTAssertTrue(same.changedKeys.isEmpty)
        XCTAssertEqual(same.revision, changed.revision)
    }

    func testCustomWorkspaceThemesRoundTripAndRemoveToBase() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SettingsStore(url: directory.appendingPathComponent("settings.json"))
        let panels = PanelSettings(fontName: "Helvetica", fontSize: 15, rowDensity: .compact, dateFormat: .iso8601,
                                   iconsEnabled: false, directoriesFirst: false, sortCaseSensitive: true,
                                   leftColumns: [.name, .kind], rightColumns: [.name, .permissions], theme: .macDark)
        var settings = ApplicationSettings(panels: panels)
        var studio = CustomWorkspaceTheme(name: "Studio", base: .macDark,
                                          colors: WorkspaceThemeColors(chrome: 0x181818, list: 0x000000,
                                                                       alternate: 0x202020, text: 0xFFFFFF, accent: 0x3399FF),
                                          fontName: "Menlo", fontSize: 32)
        let system = CustomWorkspaceTheme(name: "Sustav", base: .original, fontName: "system", fontSize: 12.5)
        settings.panels.saveCustomTheme(studio)
        settings.panels.saveCustomTheme(system)
        settings.panels.selectTheme(.custom(studio.id))
        try store.save(settings)

        let loaded = try store.loadOrBackup()
        XCTAssertNil(loaded.diagnostic)
        XCTAssertEqual(loaded.settings, settings)
        XCTAssertEqual(loaded.settings.panels.selectedCustomTheme, studio)
        let switched = try loaded.settings.applying(.setWorkspaceTheme(.macDark), revision: SettingsRevision(1))
        XCTAssertEqual(switched.settings.panels.themeSelection, .builtIn(.macDark))
        XCTAssertEqual(switched.changedKeys, [.workspaceTheme])
        XCTAssertEqual(switched.settings.panels.customThemes, [studio, system])

        var edited = loaded.settings
        studio.name = "Renamed Studio"
        studio.colors.accent = nil
        edited.panels.saveCustomTheme(studio)
        edited.panels.removeCustomTheme(id: system.id)
        XCTAssertEqual(edited.panels.customThemes, [studio])
        XCTAssertEqual(edited.panels.selectedCustomTheme, studio)
        edited.panels.removeCustomTheme(id: studio.id)
        XCTAssertEqual(edited.panels, panels)
    }

    func testLegacyThemeIDsAndDanglingPresetReferencesLoadWithBuiltInFallback() throws {
        let decoder = JSONDecoder()
        for theme in [WorkspaceTheme.original, .macDark, .glassLight, .dracula] {
            let legacy = Data(#"{"theme":"\#(theme.rawValue)","fontSize":15,"rowDensity":"comfortable","iconsEnabled":false}"#.utf8)
            let loaded = try decoder.decode(PanelSettings.self, from: legacy)
            XCTAssertEqual(loaded.themeSelection, .builtIn(theme))
            XCTAssertTrue(loaded.customThemes.isEmpty)
            XCTAssertEqual(loaded.fontSize, 15)
            XCTAssertEqual(loaded.rowDensity, .comfortable)
            XCTAssertFalse(loaded.iconsEnabled)
        }
        let missingPreset = Data(#"{"theme":"originalDark","selectedCustomThemeID":"\#(UUID().uuidString)","customThemes":[],"fontSize":15}"#.utf8)
        let loaded = try decoder.decode(PanelSettings.self, from: missingPreset)
        XCTAssertEqual(loaded.themeSelection, .builtIn(.originalDark))
        XCTAssertEqual(loaded.fontSize, 15)
        XCTAssertNil(loaded.selectedCustomTheme)
    }

    func testMalformedCustomPresetsPreserveTheRestOfTheSettings() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SettingsStore(url: directory.appendingPathComponent("settings.json"))
        var settings = ApplicationSettings(panels: .init(fontName: "Menlo", fontSize: 15, theme: .macLight))
        settings.general.showHiddenFiles = true
        try store.save(settings)

        let id = UUID()
        let valid: [String: Any] = ["id": id.uuidString, "name": "  Studio  ", "base": "macLight",
                                     "fontName": " ", "fontSize": -1, "colors": ["chrome": 0x01000000]]
        var unknownBase = valid
        unknownBase["id"] = UUID().uuidString
        unknownBase["base"] = "futureTheme"
        var duplicate = valid
        duplicate["name"] = "Duplicated ID"
        var blank = valid
        blank["id"] = UUID().uuidString
        blank["name"] = " "

        let data = try Data(contentsOf: store.url)
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var settingsObject = try XCTUnwrap(document["settings"] as? [String: Any])
        var panelObject = try XCTUnwrap(settingsObject["panels"] as? [String: Any])
        panelObject["customThemes"] = [unknownBase, valid, duplicate, blank]
        panelObject["selectedCustomThemeID"] = id.uuidString
        settingsObject["panels"] = panelObject
        document["settings"] = settingsObject
        try JSONSerialization.data(withJSONObject: document).write(to: store.url)

        let loaded = try store.loadOrBackup()
        let expected = CustomWorkspaceTheme(id: id, name: "Studio", base: .macLight, fontName: "system", fontSize: 8)
        XCTAssertNotNil(loaded.diagnostic)
        XCTAssertNil(loaded.backupURL)
        XCTAssertEqual(loaded.settings.general, settings.general)
        XCTAssertEqual(loaded.settings.panels.fontName, "Menlo")
        XCTAssertEqual(loaded.settings.panels.fontSize, 15)
        XCTAssertEqual(loaded.settings.panels.customThemes, [expected])
        XCTAssertEqual(loaded.settings.panels.selectedCustomTheme, expected)
    }

    func testColumnAvailabilityDependsOnLocationKind() {
        let local = PaneColumn.available(in: .local(URL(fileURLWithPath: "/tmp")))
        let archive = PaneColumn.available(in: .archive(archiveURL: URL(fileURLWithPath: "/tmp/a.zip"), innerPath: ""))
        let remote = PaneColumn.available(in: .remote(profileID: "remote", path: "/"))
        XCTAssertEqual(local, Set(PaneColumn.allCases))
        XCTAssertEqual(archive, [.name, .extension, .size, .modified, .attributes, .location])
        XCTAssertEqual(remote, archive)
    }
    func testUbiquitousStatusMappingUsesResourceValuesWithoutICloudAccess() {
        XCTAssertEqual(UbiquitousItemStatus.map(isUbiquitous: false, downloadingStatus: nil, isDownloading: false,
                                                isUploaded: false, hasUnresolvedConflicts: false), .notUbiquitous)
        XCTAssertEqual(UbiquitousItemStatus.map(isUbiquitous: true, downloadingStatus: "notDownloaded", isDownloading: false,
                                                isUploaded: true, hasUnresolvedConflicts: false), .notDownloaded)
        XCTAssertEqual(UbiquitousItemStatus.map(isUbiquitous: true, downloadingStatus: "current", isDownloading: true,
                                                isUploaded: true, hasUnresolvedConflicts: false), .downloading)
        XCTAssertEqual(UbiquitousItemStatus.map(isUbiquitous: true, downloadingStatus: "downloaded", isDownloading: false,
                                                isUploaded: true, hasUnresolvedConflicts: false), .downloaded)
        XCTAssertEqual(UbiquitousItemStatus.map(isUbiquitous: true, downloadingStatus: "current", isDownloading: false,
                                                isUploaded: false, hasUnresolvedConflicts: false), .uploading)
        XCTAssertEqual(UbiquitousItemStatus.map(isUbiquitous: true, downloadingStatus: "current", isDownloading: false,
                                                isUploaded: true, hasUnresolvedConflicts: true), .conflict)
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
    func testPaneMetadataCacheKeysByPathInodeAndModificationAndInvalidatesPath() {
        var cache = PaneMetadataCache<[PaneColumn: String]>(maximumEntries: 2)
        let original = LocalMetadataCacheKey(path: "/fixture/item", inode: 7, modificationTime: 10)
        let replaced = LocalMetadataCacheKey(path: "/fixture/item", inode: 8, modificationTime: 10)
        let changed = LocalMetadataCacheKey(path: "/fixture/other", inode: 9, modificationTime: 11)
        cache.insert([.kind: "Text"], for: original)
        cache.insert([.kind: "Image"], for: replaced)
        XCTAssertEqual(cache.value(for: original)?[.kind], "Text")
        XCTAssertNil(cache.value(for: LocalMetadataCacheKey(path: original.path, inode: original.inode, modificationTime: 12)))
        cache.insert([.kind: "Other"], for: changed)
        XCTAssertNil(cache.value(for: replaced))
        XCTAssertEqual(cache.count, 2)
        cache.invalidate(path: original.path)
        XCTAssertNil(cache.value(for: original))
        XCTAssertNil(cache.value(for: replaced))
        XCTAssertEqual(cache.count, 1)
    }
    func testPaneMetadataPublicationRejectsCancelledAndOffscreenRequests() {
        let entry = PaneEntryID.local("/fixture/entry")
        let current = UUID()
        XCTAssertTrue(PaneMetadataRequestGate.shouldPublish(entryID: entry, requestGeneration: current,
                                                             currentGeneration: current, visibleEntryIDs: [entry]))
        XCTAssertFalse(PaneMetadataRequestGate.shouldPublish(entryID: entry, requestGeneration: UUID(),
                                                              currentGeneration: current, visibleEntryIDs: [entry]))
        XCTAssertFalse(PaneMetadataRequestGate.shouldPublish(entryID: entry, requestGeneration: current,
                                                              currentGeneration: current, visibleEntryIDs: []))
    }
    func testUbiquitousKeysAreScopedToKnownProviderContainers() {
        let home = "/Users/test"
        XCTAssertTrue(UbiquitousContainerPath.isInside(
            path: home + "/Library/Mobile Documents/com~apple~CloudDocs/Folder/file.txt",
            homeDirectory: home))
        XCTAssertTrue(UbiquitousContainerPath.isInside(
            path: home + "/Library/CloudStorage/provider.domain/Folder/file.txt",
            homeDirectory: home))
        XCTAssertFalse(UbiquitousContainerPath.isInside(path: home + "/Documents/file.txt", homeDirectory: home))
    }

}

final class ViewerEditorTerminalSettingsTests: XCTestCase {
    func testListerViewPreferencesRoundTripAndClampFontSize() throws {
        var settings = ViewerEditorTerminalSettings(inspectorWordWrap: false, inspectorFontSize: 20)
        settings.inspectorFontSize = 20
        let decoded = try JSONDecoder().decode(ViewerEditorTerminalSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertFalse(decoded.inspectorWordWrap)
        XCTAssertEqual(decoded.inspectorFontSize, 20)
        XCTAssertEqual(ViewerEditorTerminalSettings(inspectorFontSize: 100).inspectorFontSize, 48)
    }

    func testMissingListerViewPreferencesUseBackwardCompatibleDefaults() throws {
        let decoded = try JSONDecoder().decode(ViewerEditorTerminalSettings.self, from: Data(#"{"inspectorBehavior":"internalLister","terminalBundleIdentifier":"com.apple.Terminal"}"#.utf8))
        XCTAssertTrue(decoded.inspectorWordWrap)
        XCTAssertEqual(decoded.inspectorFontSize, 12)
    }
}
