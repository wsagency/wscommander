import XCTest
@testable import WscommanderCore

final class UXImprovementsTests: XCTestCase {
    private func entry(_ name: String, isDir: Bool = false) -> PaneEntry {
        PaneEntry(
            id: .local("/tmp/ux-test/\(name)"),
            reference: .local(URL(fileURLWithPath: "/tmp/ux-test/\(name)", isDirectory: isDir)),
            name: name,
            kind: isDir ? .directory : .file,
            size: isDir ? 0 : 128,
            modifiedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    func testPaneSelectionModelStickyMarksAndEffectiveSelection() {
        let entries = [entry("..", isDir: true), entry("alpha.txt"), entry("beta.txt"), entry("gamma.txt")]
        var model = PaneSelectionModel()
        model.moveCursor(to: entries[1].id, in: entries)
        XCTAssertEqual(model.effectiveSelectedEntries(in: entries).map(\.name), ["alpha.txt"])
        XCTAssertTrue(model.selectedEntries(in: entries).isEmpty)

        // Marking alpha.txt then moving cursor down must NOT clear alpha.txt mark.
        model.setMarked(true, for: [entries[1].id], entries: entries)
        model.moveCursor(to: entries[2].id, in: entries)
        XCTAssertEqual(model.cursorID, entries[2].id)
        XCTAssertEqual(model.selectedEntries(in: entries).map(\.name), ["alpha.txt"])

        // Shift move from beta -> gamma marks beta & gamma while keeping alpha marked.
        let didMark = model.shiftMoveCursor(from: entries[2].id, to: entries[3].id, in: entries)
        XCTAssertTrue(didMark)
        XCTAssertEqual(model.selectedEntries(in: entries).map(\.name), ["alpha.txt", "beta.txt", "gamma.txt"])
        XCTAssertEqual(model.cursorID, entries[3].id)

        // ".." is never marked even if passed into setMarked or shiftMoveCursor.
        model.setMarked(true, for: [entries[0].id], entries: entries)
        XCTAssertFalse(model.selectedIDs.contains(entries[0].id))

        model.clearMarks()
        XCTAssertTrue(model.selectedIDs.isEmpty)
        XCTAssertEqual(model.cursorID, entries[3].id)
        XCTAssertEqual(model.effectiveSelectedEntries(in: entries).map(\.name), ["gamma.txt"])

        model.moveCursor(to: entries[0].id, in: entries)
        XCTAssertTrue(model.effectiveSelectedEntries(in: entries).isEmpty)
    }

    func testNetworkVolumeHostNormalizationAndBadges() {
        XCTAssertEqual(
            NetworkVolumeMounter.normalizedServerHost(filesystemType: "smbfs", source: "//klukacin@m5._smb._tcp.local/Downloads"),
            "m5"
        )
        XCTAssertEqual(
            NetworkVolumeMounter.normalizedServerHost(filesystemType: "smbfs", source: "//nas.local/Media"),
            "nas"
        )

        let info = NetworkVolumeInfo(
            name: "Downloads",
            url: URL(fileURLWithPath: "/Volumes/Downloads", isDirectory: true),
            serverURL: URL(string: "smb://m5/Downloads"),
            protocolName: "SMB",
            capacity: 1_000_000,
            serverHost: "m5"
        )
        XCTAssertEqual(info.displayServerBadge, "m5 · SMB")

        let mounted = MountedVolume(
            url: info.url,
            isLocal: false,
            isBrowsable: true,
            availableCapacity: 500_000,
            networkVolume: info,
            networkLabel: "m5 SMB",
            serverHost: "m5"
        )
        XCTAssertEqual(mounted.displayServerBadge, "m5 · SMB")
    }

    func testPanelDateFormattingPresetsAndCustomPattern() {
        let fixedDate = Date(timeIntervalSince1970: 1_764_940_200) // UTC 2025-12-05 13:10:00
        let utc = TimeZone(secondsFromGMT: 0)!
        let posix = Locale(identifier: "en_US_POSIX")

        XCTAssertEqual(
            PanelDateFormatting.previewString(for: .iso8601, date: fixedDate, locale: posix, timeZone: utc),
            "2025-12-05 13:10"
        )
        XCTAssertEqual(
            PanelDateFormatting.previewString(for: .european, date: fixedDate, locale: posix, timeZone: utc),
            "05.12.2025 13:10"
        )
        XCTAssertEqual(
            PanelDateFormatting.previewString(for: .shortDateOnly, date: fixedDate, locale: posix, timeZone: utc),
            "2025-12-05"
        )
        XCTAssertEqual(
            PanelDateFormatting.previewString(for: .custom, customPattern: "dd/MM/yy HH:mm", date: fixedDate, locale: posix, timeZone: utc),
            "05/12/25 13:10"
        )
        XCTAssertEqual(PanelDateFormatting.sanitizedCustomPattern("   "), PanelDateFormatting.defaultCustomPattern)
    }

    func testPanelSettingsAndCustomThemeRoundTripAndLegacyDecoding() throws {
        // Legacy JSON missing new typography, date, toolbar, function bar, and command line keys.
        let legacyJSON = Data("""
        {
          "fontName": "Menlo",
          "fontSize": 13,
          "rowDensity": "compact",
          "dateFormat": "iso8601",
          "sizeFormat": "dynamic",
          "iconsEnabled": true,
          "directoriesFirst": true,
          "sortCaseSensitive": false,
          "leftColumns": ["name", "size"],
          "rightColumns": ["name", "size"],
          "theme": "nord",
          "customThemes": [
            {
              "id": "11111111-1111-1111-1111-111111111111",
              "name": "LegacyPreset",
              "base": "dracula",
              "colors": { "chrome": 123456 },
              "fontName": "system",
              "fontSize": 14
            }
          ],
          "selectedCustomThemeID": "11111111-1111-1111-1111-111111111111"
        }
        """.utf8)
        let decodedLegacy = try JSONDecoder().decode(PanelSettings.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.fontWeight, .regular)
        XCTAssertFalse(decodedLegacy.fontItalic)
        XCTAssertEqual(decodedLegacy.uiFontName, "system")
        XCTAssertEqual(decodedLegacy.uiFontSize, 13)
        XCTAssertEqual(decodedLegacy.toolbarDisplayMode, .iconOnly)
        XCTAssertEqual(decodedLegacy.toolbarSize, .regular)
        XCTAssertTrue(decodedLegacy.showFunctionBar)
        XCTAssertEqual(decodedLegacy.functionBarSize, .regular)
        XCTAssertTrue(decodedLegacy.showCommandLine)
        XCTAssertEqual(decodedLegacy.selectedCustomTheme?.fontWeight, .regular)
        XCTAssertEqual(decodedLegacy.selectedCustomTheme?.fontItalic, false)

        // Full round-trip with all new fields populated.
        var rich = PanelSettings(
            fontName: "Helvetica",
            fontSize: 15,
            fontWeight: .semibold,
            fontItalic: true,
            uiFontName: "SF Pro",
            uiFontSize: 14,
            uiFontWeight: .medium,
            uiFontItalic: false,
            rowDensity: .comfortable,
            dateFormat: .custom,
            customDateFormat: "dd.MM.yyyy HH:mm:ss",
            toolbarSize: .large,
            toolbarDisplayMode: .iconAndLabel,
            showFunctionBar: false,
            functionBarSize: .compact,
            showCommandLine: false
        )
        let preset = CustomWorkspaceTheme(
            name: "CustomRich",
            base: .nord,
            colors: WorkspaceThemeColors(
                chrome: 0x101010, list: 0x121212, alternate: 0x161616,
                text: 0xEEEEEE, accent: 0x3399FF,
                folderText: 0x55CCFF, markedRow: 0x336699, cursorBorder: 0xFF9900, secondaryText: 0xAAAAAA
            ),
            fontName: "Menlo",
            fontSize: 14,
            fontWeight: .bold,
            fontItalic: true
        )
        rich.saveCustomTheme(preset)
        rich.selectTheme(.custom(preset.id))

        let encoded = try JSONEncoder().encode(rich)
        let decoded = try JSONDecoder().decode(PanelSettings.self, from: encoded)
        XCTAssertEqual(decoded, rich)
    }

    func testNewAndUpdatedDefaultShortcutsAreConflictFree() throws {
        let registry = try CommandRegistry(definitions: BuiltInCommands.definitions)
        let connectCtrlK = [KeyBinding(key: .character("k"), modifiers: [.control], scope: .pane)]
        let paletteCmdK = KeyBinding(key: .character("k"), modifiers: [.command], scope: .pane)
        let paletteShiftCmdP = KeyBinding(key: .character("p"), modifiers: [.command, .shift], scope: .pane)
        let deselectShiftCmdA = [KeyBinding(key: .character("a"), modifiers: [.command, .shift], scope: .pane)]

        XCTAssertEqual(registry.command(id: "net.connectServer")?.bindings(for: .totalCommander), connectCtrlK)
        XCTAssertEqual(registry.command(id: "net.connectServer")?.bindings(for: .macOSStandard), connectCtrlK)
        XCTAssertEqual(registry.command(id: "commandPalette.show")?.bindings(for: .totalCommander), [paletteCmdK, paletteShiftCmdP])
        XCTAssertEqual(registry.command(id: "commandPalette.show")?.bindings(for: .macOSStandard), [paletteCmdK, paletteShiftCmdP])
        XCTAssertEqual(registry.command(id: "pane.deselectAll")?.bindings(for: .totalCommander), deselectShiftCmdA)
        XCTAssertEqual(registry.command(id: "pane.deselectAll")?.bindings(for: .macOSStandard), deselectShiftCmdA)

        for preset in KeyBindingPreset.allCases {
            let bindings = Dictionary(uniqueKeysWithValues: registry.commands.map { ($0.id, $0.bindings(for: preset)) })
            let conflicts = KeyBindingAnalyzer.conflicts(in: bindings)
            for id in [CommandID("net.connectServer"), CommandID("commandPalette.show"), CommandID("pane.deselectAll")] {
                XCTAssertFalse(conflicts.contains { $0.firstCommand == id || $0.secondCommand == id },
                               "\(id.rawValue) conflicts in \(preset)")
            }
        }
    }
}
