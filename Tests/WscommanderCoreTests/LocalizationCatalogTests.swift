import Foundation
import XCTest
import WscommanderCore

final class LocalizationCatalogTests: XCTestCase {
    /// Shipped locales must be complete and use these plural categories. Every other locale in the catalogs is a
    /// community locale that may be partial. Keep in sync with `SHIPPED_LOCALES` in Scripts/l10n-check.py.
    private let shippedLocales: [String: Set<String>] = ["hr": ["one", "few", "other"], "de": ["one", "other"]]

    func testShippedLocalesAreCompleteAndEveryLocaleKeepsFormatSpecifiers() throws {
        for name in ["Localizable.xcstrings", "InfoPlist.xcstrings"] {
            let url = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .appendingPathComponent("../../Sources/WscommanderApp/\(name)")
                .standardizedFileURL
            let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
            let strings = catalog["strings"] as! [String: Any]
            for (key, rawEntry) in strings {
                let entry = rawEntry as! [String: Any]
                let localizations = entry["localizations"] as? [String: Any] ?? [:]
                let countsItems = containsPluralVariation(entry) || key.contains("(s)") || key.contains("count: %")
                for (locale, categories) in shippedLocales {
                    let localization = try XCTUnwrap(localizations[locale] as? [String: Any], "Missing \(locale) for \(name): \(key)")
                    try assertTranslated(localization, key: "\(locale): \(key)")
                    if countsItems {
                        XCTAssertTrue(hasPluralCategories(localization, required: categories), "\(locale) plural categories are incomplete for \(key)")
                    }
                }
                let en = localizations["en"] as? [String: Any]
                let expected = en.flatMap { localizedValues($0).first }.map(formatSpecifiers) ?? formatSpecifiers(key)
                // Community locales may translate only some keys, but every translation must keep the source arguments.
                for (locale, localization) in localizations {
                    for value in localizedValues(localization) {
                        XCTAssertEqual(expected, formatSpecifiers(value), "Format specifiers differ for \(locale): \(key)")
                    }
                }
            }
        }
    }
    func testStatusSummaryUsesCroatianGenitivePluralForms() throws {
        let catalogURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("../../Sources/WscommanderApp/Localizable.xcstrings")
            .standardizedFileURL
        let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: catalogURL)) as! [String: Any]
        let strings = catalog["strings"] as! [String: Any]
        let expected: [String: [String: String]] = [
            "%1$@ of %2$lld files": [
                "one": "%1$@ od %2$lld datoteke",
                "few": "%1$@ od %2$lld datoteke",
                "other": "%1$@ od %2$lld datoteka"
            ],
            "%1$@ of %2$lld folders": [
                "one": "%1$@ od %2$lld mape",
                "few": "%1$@ od %2$lld mape",
                "other": "%1$@ od %2$lld mapa"
            ]
        ]
        for (key, forms) in expected {
            let entry = try XCTUnwrap(strings[key] as? [String: Any])
            let localizations = try XCTUnwrap(entry["localizations"] as? [String: Any])
            let croatian = try XCTUnwrap(localizations["hr"] as? [String: Any])
            let variations = try XCTUnwrap(croatian["variations"] as? [String: Any])
            let plural = try XCTUnwrap(variations["plural"] as? [String: Any])
            for (category, expectedValue) in forms {
                let variant = try XCTUnwrap(plural[category] as? [String: Any])
                let unit = try XCTUnwrap(variant["stringUnit"] as? [String: Any])
                XCTAssertEqual(unit["value"] as? String, expectedValue, "\(key) / \(category)")
            }
        }
    }

    func testSecondaryAccessibilityLabelsHaveTranslatedCroatianCatalogEntries() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("../../Sources/WscommanderApp/Localizable.xcstrings")
            .standardizedFileURL
        let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let strings = catalog["strings"] as! [String: Any]
        let accessibilityKeys = [
            "Settings panes", "Settings status", "Keyboard shortcuts", "Available commands",
            "Command palette status", "Command: %@", "Shortcut: %@", "%1$@: %2$@",
            "Search criteria tabs", "Search mode", "Search location", "Name patterns",
            "Search results", "Search result", "Search status", "Search progress", "Search started.",
            "Filename regular expression", "Content text encoding", "Maximum search depth",
            "Minimum file size", "Maximum file size", "File size unit", "Modified after date", "Modified before date",
            "Maximum file age", "File age unit", "Rename preview", "Rename result", "Rename status",
            "Command output panel", "Command status", "Utility operation progress",
            "Directory synchronization preview", "Synchronization summary", "Synchronize %@",
            "Text differences", "Comparison status", "Removed: %@", "Added: %@", "Changed: %@",
            "Hotlist entry name", "Lister display mode", "Preview prefix size", "Text encoding",
            "File text preview", "Offset and hexadecimal bytes", "Hexadecimal file contents",
            "File information", "Expected SHA-256", "SHA-256 result", "Computing SHA-256", "Image preview",
            "Recent servers", "Server address", "Normalized server address", "Address validation",
            "Connection status", "Connecting to server", "Connecting to server.", "Connection validation",
            "Cancel Connection", "Run shell command", "Open selection in application",
            "Run internal command %@", "Duplicate search summary", "Duplicate search results",
            "%1$lld duplicate group(s) · %2$lld bytes wasted · %3$lld files scanned",
            "Group %1$lld · %2$@ wasted", "%1$lld duplicate copies", "Checksum verification summary",
            "Checksum verification results", "Mismatch", "Missing", "Malformed", "File or line: %@",
            "Result: %@", "Line %1$lld"
        ]
        for key in accessibilityKeys {
            let entry = try XCTUnwrap(strings[key] as? [String: Any], "Missing accessibility catalog key: \(key)")
            let hr = try XCTUnwrap((entry["localizations"] as? [String: Any])?["hr"] as? [String: Any], "Missing Croatian accessibility label: \(key)")
            try assertTranslated(hr, key: key)
            let value = try XCTUnwrap(localizedValues(hr).first)
            XCTAssertEqual(formatSpecifiers(key), formatSpecifiers(value), "Accessibility label format specifiers differ for \(key)")
        }
    }

    func testAppShortcutPhrasesHaveEnglishAndShippedLocaleStrings() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Sources/WscommanderApp").standardizedFileURL
        let expectedKeys: Set<String> = ["Open folder in ${applicationName}", "Get selected files from ${applicationName}"]
        for locale in ["en"] + shippedLocales.keys.sorted() {
            let url = root.appendingPathComponent("\(locale).lproj/AppShortcuts.strings")
            let data = try Data(contentsOf: url)
            let strings = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
            XCTAssertEqual(Set(strings.keys), expectedKeys)
            for (key, value) in strings {
                XCTAssertEqual(formatSpecifiers(key), formatSpecifiers(value), "App Shortcuts format specifiers differ for \(locale): \(key)")
                XCTAssertTrue(value.contains("${applicationName}"), "App Shortcuts phrase must retain the application-name placeholder: \(locale) / \(key)")
            }
        }
    }

    // The feature frameworks use the app's catalog. Include new sources in their synchronized
    // folders automatically in both the raw UI literal and catalog coverage checks.
    private let viewerModules = ["WscommanderLister", "WscommanderEditor", "WscommanderViewerUI"]

    private func viewerSources(beside appDirectory: URL) throws -> [URL] {
        try viewerModules.flatMap { module in
            let directory = appDirectory.deletingLastPathComponent().appendingPathComponent(module)
            return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "swift" }
        }
    }

    func testOwnedWindowUIConstructorsDoNotContainRawStringLiterals() throws {
        let appDirectory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("../../Sources/WscommanderApp")
            .standardizedFileURL
        let files = [
            "SettingsWindowController.swift", "KeyboardSettingsWindowController.swift", "CommandPaletteWindowController.swift",
            "SearchWindowController.swift", "BatchRenameWindowController.swift",
            "CommanderUtilityMenus.swift", "HotlistControllers.swift", "NetworkConnectionWindowController.swift",
            "RemoteConnectionWindowController.swift", "DirectoryTreeViewController.swift", "CommandLineBarViewController.swift",
            "UserCommandBarViewController.swift", "ExternalOpenHandling.swift",
            "AutomationSettingsViewController.swift", "OnboardingWindowController.swift", "AppUninstallerWindowController.swift", "SafeCleanerWindowController.swift", "UpdateWindowController.swift", "WorkspaceTheme.swift", "FontPickerControl.swift", "HelpWindowController.swift"
        ]
        let patterns = [
            #"NSButton\((?:title|checkboxWithTitle):\s*\"[^\"]+\""#,
            #"NSTextField\((?:labelWithString|wrappingLabelWithString|string):\s*\"[^\"]+\""#,
            #"(?:window|panel)\.title\s*=\s*\"[^\"]+\""#,
            #"(?:column|title)\.title\s*=\s*\"[^\"]+\""#,
            #"(?:messageText|informativeText|placeholderString|toolTip|status\.stringValue)\s*=\s*\"[^\"]+\""#,
            #"setAccessibility(?:Label|Description)\(\"[^\"]+\""#,
            #"addButton\(withTitle:\s*\"[^\"]+\""#
        ]
        let regexes = try patterns.map { try NSRegularExpression(pattern: $0) }
        let sources = files.map { appDirectory.appendingPathComponent($0) } + (try viewerSources(beside: appDirectory))
        for url in sources {
            let file = url.lastPathComponent
            let contents = try String(contentsOf: url, encoding: .utf8)
            for (number, line) in contents.components(separatedBy: .newlines).enumerated() {
                // These fixed numeric/date input examples are formats, not translatable prose.
                if file == "SettingsWindowController.swift", line.contains(#"field.placeholderString = "\(Int(min))–\(Int(max))""#) { continue }
                if file == "SearchWindowController.swift",
                   (line.contains(#"placeholderString = "YYYY-MM-DD""#) || line.contains(#"placeholderString = "N""#)) { continue }
                if file == "BatchRenameWindowController.swift",
                   line.contains(#"NSTextField(string: "1")"#) || line.contains(#"NSTextField(string: "3")"#) { continue }
                // SF Symbol editor starts with the built-in play glyph identifier, not user-facing text.
                if file == "UserCommandBarViewController.swift", line.contains(#"NSTextField(string: "play.fill")"#) { continue }
                let range = NSRange(line.startIndex..<line.endIndex, in: line)
                for regex in regexes {
                    XCTAssertNil(regex.firstMatch(in: line, range: range), "\(file):\(number + 1) contains an unlocalized UI string: \(line)")
                }
            }
        }
    }

    func testOwnedMainWindowFilesDoNotContainBarePresentationLiterals() throws {
        let sourceDirectory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("../../Sources")
            .standardizedFileURL
        let appDirectory = sourceDirectory.appendingPathComponent("WscommanderApp")
        let appFiles = [
            "AppDelegate.swift", "PaneViewController.swift", "FileOperationPresenter.swift", "CommandLineBarViewController.swift",
            "CommanderWorkspaceViewController.swift", "CommandMenuBuilder.swift", "CommandDispatcher.swift",
            "ApplicationCommandRegistrar.swift", "ConnectionCommandRegistrar.swift", "FileOperationCommandRegistrar.swift",
            "PaneCommandRegistrar.swift", "UtilityCommandRegistrar.swift", "ViewCommandRegistrar.swift",
            "FullPanePresentationAdapter.swift", "CollectionPanePresentationAdapter.swift", "PaneBranchViewAdapter.swift",
            "PaneDragDropAdapter.swift", "PaneLocationMenuAdapter.swift", "PaneQuickLookPreviewAdapter.swift",
            "PaneTabStripAdapter.swift", "PaneVolumeStatusAdapter.swift", "PaneMetadataLoader.swift",
            "CommanderTableView.swift", "OperationPresentationCoordinator.swift",
            "UserCommandBarViewController.swift", "HotlistControllers.swift", "CommanderUtilityMenus.swift",
            "KeyboardSettingsWindowController.swift", "NetworkConnectionWindowController.swift", "SettingsCoordinator.swift",
            "ExternalApplicationLauncher.swift", "PaneContextMenuController.swift", "TransferDestinationSheet.swift",
            "AutomationController.swift"
        ]
        let patterns = [
            #"NSButton\((?:title|checkboxWithTitle):\s*\"[^\"]+\""#,
            #"NSTextField\((?:labelWithString|wrappingLabelWithString):\s*\"[^\"]+\""#,
            #"(?:setCommandStatus|onStatus\?|alert|prompt|run)\(\"[^\"]+\""#,
            #"NSLocalizedDescriptionKey:\s*\"[^\"]+\""#,
            #"(?:title|stringValue)\s*=\s*[^;\n]*\?\s*\"[^\"]+\"\s*:"#,
            #"NSTextField\(string:\s*\"[^\"]+\""#,
            #"NSMenu(?:Item)?\(title:\s*\"[^\"]+\""#,
            #"(?:window|panel)\.title\s*=\s*\"[^\"]+\""#,
            #"(?:button|item|column|toolbarItem)\.title\s*=\s*\"[^\"]+\""#,
            #"(?:messageText|informativeText|placeholderString|toolTip|headerToolTip|stringValue|accessibilityHelp)\s*=\s*\"[^\"]+\""#,
            #"(?:placeholderString|toolTip|headerToolTip|accessibilityHelp)\s*=\s*(?![^\n]*String\(localized:)[^;\n]*\"[^\"]+\""#,
            #"(?:placeholder|placeholderString|toolTip|headerToolTip|accessibilityHelp):\s*\"[^\"]+\""#,
            #"(?:placeholderString|toolTip|headerToolTip|accessibilityHelp)\s*=\s*[^;\n]*\?\?\s*\"[^\"]+\""#,
            #"setStatus\(\"[^\"]+\""#,
            #"showValidation\(\"[^\"]+\""#,
            #"setAccessibility(?:Label|Description|Help|Value)\(\"[^\"]+\""#,
            #"accessibilityDescription:\s*\"[^\"]+\""#,
            #"promptForName\(title:\s*\"[^\"]+\""#,
            #"message:\s*\"[^\"]+\""#,
            #"initialValue:\s*\"[^\"]+\""#,
            #"addButton\(withTitle:\s*\"[^\"]+\""#
        ]
        let regexes = try patterns.map { try NSRegularExpression(pattern: $0) }
        for file in appFiles {
            let contents = try String(contentsOf: appDirectory.appendingPathComponent(file), encoding: .utf8)
            for (number, line) in contents.components(separatedBy: .newlines).enumerated() {
                // The prompt is a live filesystem path, not translatable UI copy.
                if file == "CommandLineBarViewController.swift",
                   line.contains(#"prompt.stringValue = "\(directory.path) ›""#) { continue }
                // The unpack mask starts with the glob wildcard syntax, not translatable copy.
                if file == "AppDelegate.swift", line.contains(#"NSTextField(string: "*")"#) { continue }
                // SF Symbol identifiers and sort-direction glyphs are not translatable copy.
                if file == "UserCommandBarViewController.swift", line.contains(#"NSTextField(string: "play.fill")"#) { continue }
                if file == "PaneViewController.swift", line.contains(#"(sort.ascending ? " ▲" : " ▼")"#) { continue }
                let range = NSRange(line.startIndex..<line.endIndex, in: line)
                for regex in regexes {
                    XCTAssertNil(regex.firstMatch(in: line, range: range), "\(file):\(number + 1) contains a bare main-window UI literal: \(line)")
                }
            }
        }
    }

    func testLiteralLocalizationCallsitesHaveCatalogEntries() throws {
        let testDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let appDirectory = testDirectory.appendingPathComponent("../../Sources/WscommanderApp").standardizedFileURL
        let coreDirectory = testDirectory.appendingPathComponent("../../Sources/WscommanderCore").standardizedFileURL
        let appFiles = [
            "SettingsWindowController.swift", "KeyboardSettingsWindowController.swift", "CommandPaletteWindowController.swift",
            "CommandDispatcher.swift", "CommandMenuBuilder.swift", "SearchWindowController.swift",
            "BatchRenameWindowController.swift", "CommanderUtilityMenus.swift", "HotlistControllers.swift",
            "NetworkConnectionWindowController.swift", "RemoteConnectionWindowController.swift", "DirectoryTreeViewController.swift",
            "CommandLineBarViewController.swift", "UserCommandBarViewController.swift", "ExternalOpenHandling.swift",
            "AutomationController.swift", "AutomationSettingsViewController.swift",
            "AppDelegate.swift", "PaneViewController.swift", "FileOperationPresenter.swift", "CommanderWorkspaceViewController.swift",
            "ApplicationCommandRegistrar.swift", "ConnectionCommandRegistrar.swift", "FileOperationCommandRegistrar.swift",
            "PaneCommandRegistrar.swift", "UtilityCommandRegistrar.swift", "ViewCommandRegistrar.swift",
            "FullPanePresentationAdapter.swift", "CollectionPanePresentationAdapter.swift", "PaneBranchViewAdapter.swift",
            "PaneDragDropAdapter.swift", "PaneLocationMenuAdapter.swift", "PaneQuickLookPreviewAdapter.swift",
            "PaneTabStripAdapter.swift", "PaneVolumeStatusAdapter.swift", "PaneMetadataLoader.swift",
            "CommanderTableView.swift", "OperationPresentationCoordinator.swift", "PaneContextMenuController.swift",
            "TransferDestinationSheet.swift", "OnboardingWindowController.swift", "AppUninstallerWindowController.swift", "SafeCleanerWindowController.swift", "UpdateWindowController.swift", "WorkspaceTheme.swift", "FontPickerControl.swift"
        ]
        let coreFiles = [
            "ArchiveFormat.swift", "ArchiveBackend.swift", "ExternalArchiveBackend.swift",
            "ExternalArchiverDefinition.swift", "ArchiveBackendRegistry.swift", "BranchListing.swift", "Checksums.swift", "CommandLineInterpreter.swift",
            "CommandRegistry.swift", "Core.swift", "DirectoryHotlist.swift", "DirectorySearching.swift",
            "DirectoryTree.swift", "DirectoryWatching.swift", "DuplicateFinder.swift", "FileComparison.swift",
            "FileEncoding.swift", "FileInspector.swift", "FileOperations.swift", "FileUtilities.swift", "LinkCreation.swift",
            "KeyBindings.swift", "NetworkVolumes.swift", "Settings.swift", "PaneStatusModel.swift", "TextDocument.swift",
            "TransferDestination.swift"
        ]
        let catalogURL = appDirectory.appendingPathComponent("Localizable.xcstrings")
        let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: catalogURL)) as! [String: Any]
        let strings = catalog["strings"] as! [String: Any]
        let keys = Set(strings.keys)
        for command in BuiltInCommands.definitions {
            XCTAssertTrue(keys.contains(command.titleKey), "Missing catalog key for command title: \(command.titleKey)")
        }
        let regex = try NSRegularExpression(pattern: #"String\(localized:\s*"((?:\\.|[^"\\])*)""#)
        let sources = appFiles.map { appDirectory.appendingPathComponent($0) }
            + coreFiles.map { coreDirectory.appendingPathComponent($0) }
            + (try viewerSources(beside: appDirectory))
        for url in sources {
            let file = url.lastPathComponent
            let source = try String(contentsOf: url, encoding: .utf8)
            for (lineNumber, line) in source.components(separatedBy: .newlines).enumerated() {
                let range = NSRange(line.startIndex..<line.endIndex, in: line)
                for match in regex.matches(in: line, range: range) {
                    guard let captureRange = Range(match.range(at: 1), in: line) else { continue }
                    let key = String(line[captureRange])
                    // Interpolated and escaped literals compile to formatted keys; these use the shared format-specifier test.
                    guard !key.contains(#"\("#), !key.contains("\\") else { continue }
                    XCTAssertTrue(keys.contains(key), "\(file):\(lineNumber + 1) localization key missing from Localizable.xcstrings: \(key)")
                }
            }
        }
        XCTAssertTrue(keys.contains("Exit status: %1$lld%2$@%3$@"), "Missing formatted command status key.")
        XCTAssertTrue(keys.contains("Visited entry count: %lld"), "Missing visited-entry count key.")
        XCTAssertTrue(keys.contains("Result count: %lld"), "Missing search result count key.")
        XCTAssertTrue(keys.contains("Command: %@"), "Missing command palette command label key.")
        XCTAssertTrue(keys.contains("Shortcut: %@"), "Missing command palette shortcut label key.")
        XCTAssertTrue(keys.contains("Run internal command %@"), "Missing accessible internal-command help key.")
        XCTAssertTrue(keys.contains("%1$@: %2$@"), "Missing accessible result-label template.")
    }


    /// `String(localized: "Text \(value)")` looks up the compiler-extracted key ("Text %@" / "Text %lld"),
    /// never a positional key such as "Text %1$@", so each interpolated call site needs a non-positional catalog key.
    func testInterpolatedLocalizationCallsitesHaveExtractedCatalogKeys() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources").standardizedFileURL
        let catalogURL = sources.appendingPathComponent("WscommanderApp/Localizable.xcstrings")
        let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: catalogURL)) as! [String: Any]
        let keys = Array((catalog["strings"] as! [String: Any]).keys)
        let specifier = #"%(?:hh|h|ll|l|q|z|t|j)?[@dDiuUxXoOfFeEgGaAcCsSp]"#
        var checked = 0
        for directory in ["WscommanderApp", "WscommanderCore"] + viewerModules {
            let directoryURL = sources.appendingPathComponent(directory)
            for file in try FileManager.default.contentsOfDirectory(atPath: directoryURL.path) where file.hasSuffix(".swift") {
                let source = Array(try String(contentsOf: directoryURL.appendingPathComponent(file), encoding: .utf8))
                let marker = Array(#"String(localized: ""#)
                var index = 0
                while index + marker.count <= source.count {
                    guard Array(source[index..<index + marker.count]) == marker else { index += 1; continue }
                    index += marker.count
                    guard let (segments, end) = interpolatedLiteral(source, from: index), segments.count > 1 else { continue }
                    index = end
                    let pattern = "^" + segments.map(NSRegularExpression.escapedPattern(for:)).joined(separator: specifier) + "$"
                    let regex = try NSRegularExpression(pattern: pattern)
                    let display = segments.joined(separator: "\\(…)")
                    checked += 1
                    XCTAssertTrue(keys.contains { regex.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil },
                                  "\(file): interpolated localization key missing (use %@/%lld, not %1$@): \(display)")
                }
            }
        }
        XCTAssertGreaterThan(checked, 100)
    }

    /// Parses a single-line Swift string literal starting after its opening quote; returns the literal text split at interpolations.
    private func interpolatedLiteral(_ source: [Character], from start: Int) -> ([String], Int)? {
        var segments = [""]
        var index = start
        while index < source.count {
            let character = source[index]
            if character == "\n" { return nil }
            if character == "\"" { return (segments, index + 1) }
            guard character == "\\", index + 1 < source.count else { segments[segments.count - 1].append(character); index += 1; continue }
            let next = source[index + 1]
            guard next == "(" else {
                let escapes: [Character: Character] = ["n": "\n", "t": "\t", "\"": "\"", "\\": "\\", "'": "'", "0": "\0"]
                segments[segments.count - 1].append(escapes[next] ?? next)
                index += 2
                continue
            }
            var depth = 1
            var inString = false
            index += 2
            while index < source.count, depth > 0 {
                let current = source[index]
                if inString {
                    if current == "\\" { index += 1 } else if current == "\"" { inString = false }
                } else if current == "\"" { inString = true }
                else if current == "(" { depth += 1 }
                else if current == ")" { depth -= 1 }
                index += 1
            }
            segments.append("")
        }
        return nil
    }

    private func assertTranslated(_ localization: [String: Any], key: String, file: StaticString = #filePath, line: UInt = #line) throws {
        if let unit = localization["stringUnit"] as? [String: Any] {
            XCTAssertEqual(unit["state"] as? String, "translated", "Untranslated entry: \(key)", file: file, line: line)
            XCTAssertNotNil(unit["value"] as? String, "Missing translation value: \(key)", file: file, line: line)
        } else {
            for (category, rawVariation) in localization {
                guard let variation = rawVariation as? [String: Any] else { continue }
                try assertTranslated(variation, key: "\(key) [\(category)]", file: file, line: line)
            }
        }
    }

    private func localizedValues(_ object: Any) -> [String] {
        // Substitution placeholders (%#@name@) expand to the substitution's own argument specifier.
        if let localization = object as? [String: Any], let substitutions = localization["substitutions"] as? [String: Any] {
            return localizedValues(localization.filter { $0.key != "substitutions" }).map { value in
                substitutions.reduce(value) { result, item in
                    guard let substitution = item.value as? [String: Any], let argument = substitution["argNum"] as? Int,
                          let specifier = substitution["formatSpecifier"] as? String else { return result }
                    return result.replacingOccurrences(of: "%#@\(item.key)@", with: "%\(argument)$\(specifier)")
                }
            }
        }
        if let unit = object as? [String: Any], let value = unit["value"] as? String { return [value] }
        if let dictionary = object as? [String: Any] { return dictionary.values.flatMap(localizedValues) }
        if let array = object as? [Any] { return array.flatMap(localizedValues) }
        return []
    }

    private func formatSpecifiers(_ string: String) -> [String] {
        let pattern = #"%(?:[0-9]+\$)?(?:[-+#0 ]*)?(?:[0-9]+|\*)?(?:\.[0-9]+|\.\*)?(?:hh|h|ll|l|z|t|j)?[@diuoxXfFeEgGaAcsp]"#
        let regex = try! NSRegularExpression(pattern: pattern)
        let range = NSRange(string.startIndex..<string.endIndex, in: string)
        return regex.matches(in: string, range: range).compactMap { Range($0.range, in: string).map { String(string[$0]) } }
            .map { $0.replacingOccurrences(of: #"^%[0-9]+\$"#, with: "%", options: .regularExpression) }
            .sorted()
    }

    private func containsPluralVariation(_ entry: [String: Any]) -> Bool {
        guard let localizations = entry["localizations"] as? [String: Any],
              let en = localizations["en"] as? [String: Any] else { return false }
        return hasPluralCategories(en, required: ["one", "other"])
    }

    private func hasPluralCategories(_ localization: [String: Any], required categories: Set<String>) -> Bool {
        if let substitutions = localization["substitutions"] as? [String: Any] {
            return substitutions.values.contains { ($0 as? [String: Any]).map { hasPluralCategories($0, required: categories) } ?? false }
        }
        guard let variations = localization["variations"] as? [String: Any],
              let plural = variations["plural"] as? [String: Any] else { return false }
        return categories.isSubset(of: Set(plural.keys))
    }
}
