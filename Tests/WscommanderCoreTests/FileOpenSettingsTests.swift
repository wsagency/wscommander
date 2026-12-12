import XCTest
@testable import WscommanderCore

final class FileOpenSettingsTests: XCTestCase {
    private let viewer = FileOpenApplication(bundleIdentifier: "org.example.viewer")
    private let editor = FileOpenApplication(bundleIdentifier: "org.example.editor", bundlePath: "/Test Apps/Editor.app")

    func testLegacyBundleIDsAndBuiltInDefaults() throws {
        let decoder = JSONDecoder()
        let legacy = try decoder.decode(ViewerEditorTerminalSettings.self, from: Data(#"""
        {
          "inspectorBehavior": "externalApplication",
          "externalViewerBundleIdentifier": "org.example.viewer",
          "editorBundleIdentifier": "org.example.old-editor",
          "terminalBundleIdentifier": "org.example.terminal",
          "inspectorWordWrap": false,
          "inspectorFontSize": 18
        }
        """#.utf8))
        XCTAssertEqual(legacy.defaultViewer, .application(viewer))
        XCTAssertEqual(legacy.defaultEditor, .builtIn)
        XCTAssertEqual(legacy.configuredEditorApplication?.bundleIdentifier, "org.example.old-editor")
        XCTAssertEqual(legacy.terminalBundleIdentifier, "org.example.terminal")
        XCTAssertFalse(legacy.inspectorWordWrap)
        XCTAssertEqual(legacy.inspectorFontSize, 18)
        XCTAssertTrue(legacy.extensionOverrides.isEmpty)
        XCTAssertTrue(legacy.viewAsTextPatterns.isEmpty)
        XCTAssertNil(legacy.externalViewerFallback)
        XCTAssertNil(legacy.viewerReadOnlyFallback)
        XCTAssertNil(legacy.editorReadOnlyFallback)

        let empty = try decoder.decode(ViewerEditorTerminalSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(empty, ViewerEditorTerminalSettings())
        XCTAssertEqual(empty.defaultViewer, .builtIn)
        XCTAssertEqual(empty.defaultEditor, .builtIn)
    }

    func testPerExtensionRouteOverridesOnlyTheSpecifiedRole() {
        var settings = ViewerEditorTerminalSettings()
        settings.defaultViewer = .application(viewer)
        settings.setOverride(.init(viewer: .builtIn, editor: .application(editor)), forExtension: " .BiN ")
        let binary = URL(fileURLWithPath: "/tmp/selected.BIN")
        let script = URL(fileURLWithPath: "/tmp/Makefile")
        XCTAssertEqual(settings.viewer(for: binary), .builtIn)
        XCTAssertEqual(settings.editor(for: binary), .application(editor))
        XCTAssertEqual(settings.viewer(for: script), .application(viewer))
        XCTAssertEqual(settings.editor(for: script), .builtIn)

        settings.setOverride(.init(editor: .application(editor)), forExtension: "BIN")
        XCTAssertEqual(settings.extensionOverrides.count, 1)
        XCTAssertEqual(settings.viewer(for: binary), .application(viewer))
        settings.setOverride(nil, forExtension: ".Bin")
        XCTAssertEqual(settings.editor(for: binary), .builtIn)
        XCTAssertNil(ViewerEditorTerminalSettings.normalizedExtension("tar.gz"))
        XCTAssertNil(ViewerEditorTerminalSettings.normalizedExtension("*.pdf"))
        XCTAssertNil(ViewerEditorTerminalSettings.normalizedExtension("../bin"))
    }

    func testTextPatternsOverrideExternalRoutesAndPersist() throws {
        var settings = ViewerEditorTerminalSettings(viewAsTextPatterns: " html ; .abc; *.log.?; Build*; .env.*; ; ")
        settings.defaultViewer = .application(viewer)
        settings.defaultEditor = .application(editor)
        settings.setOverride(.init(viewer: .application(viewer), editor: .application(editor)), forExtension: "HTML")
        let saved = try JSONDecoder().decode(ViewerEditorTerminalSettings.self, from: JSONEncoder().encode(settings))
        for name in ["index.HTML", "custom.ABC", "app.log.1", "BUILD", ".env.TEST"] {
            let url = URL(fileURLWithPath: "/tmp/" + name)
            XCTAssertTrue(saved.prefersText(for: url), name)
            XCTAssertEqual(saved.viewer(for: url), .builtIn)
            XCTAssertEqual(saved.editor(for: url), .builtIn)
        }
        for name in ["app.log.12", "dir.abc/file", "file.xhtml"] {
            let url = URL(fileURLWithPath: "/tmp/" + name)
            XCTAssertFalse(saved.prefersText(for: url), name)
            XCTAssertEqual(saved.viewer(for: url), .application(viewer))
            XCTAssertEqual(saved.editor(for: url), .application(editor))
        }
    }

    func testSavedRoutesRetainManualBundlesAndExistingSettings() throws {
        var original = ApplicationSettings.default
        original.panels.theme = .nord
        original.viewerEditorTerminal.defaultViewer = .application(viewer)
        original.viewerEditorTerminal.defaultEditor = .application(editor)
        original.viewerEditorTerminal.inspectorWordWrap = false
        original.viewerEditorTerminal.setOverride(.init(editor: .builtIn), forExtension: ".mD")
        original.viewerEditorTerminal.externalViewerFallback = .init(bundleIdentifier: FileOpenApplication.previewBundleIdentifier)
        original.viewerEditorTerminal.viewerReadOnlyFallback = .hex
        original.viewerEditorTerminal.editorReadOnlyFallback = .text

        let decoded = try JSONDecoder().decode(ApplicationSettings.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(decoded, original)
        var changed = decoded.viewerEditorTerminal
        changed.defaultEditor = .builtIn
        XCTAssertEqual(changed.configuredEditorApplication, editor)
        XCTAssertEqual(changed.defaultEditor, .builtIn)
    }

    func testDecodeNormalizesExtensionKeysAndPrefersCanonicalKey() throws {
        let stored = ViewerEditorTerminalSettings(extensionOverrides: ["md": .init(viewer: .builtIn)])
        let canonical = try JSONEncoder().encode(stored)
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: canonical) as? [String: Any])
        var rules = try XCTUnwrap(document["extensionOverrides"] as? [String: Any])
        rules[".Md"] = ["editor": ["builtIn": [:]]]
        rules["TXT"] = ["editor": ["builtIn": [:]]]
        document["extensionOverrides"] = rules
        let decoded = try JSONDecoder().decode(ViewerEditorTerminalSettings.self,
                                               from: JSONSerialization.data(withJSONObject: document))
        XCTAssertEqual(decoded.extensionOverrides, ["md": .init(viewer: .builtIn), "txt": .init(editor: .builtIn)])
    }

    func testExplicitQuickViewDoesNotMakeAnAutomationSelectionEligibleForFileHandoff() {
        var provenance = PreviewProvenance()
        provenance.record(.automation)
        provenance.resumePreview()
        XCTAssertFalse(provenance.isPausedByAutomation)
        provenance.record(.ambient)
        XCTAssertTrue(provenance.selectionIsFromAutomation)
        provenance.record(.user)
        XCTAssertFalse(provenance.selectionIsFromAutomation)
    }
}
