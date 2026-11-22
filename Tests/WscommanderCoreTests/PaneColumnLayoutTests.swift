import Foundation
import XCTest
import WscommanderCore

final class PaneColumnLayoutTests: XCTestCase {
    func testLegacySettingsKeepBothPaneFallbacksAndOtherPreferences() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SettingsStore(url: directory.appendingPathComponent("settings.json"))
        var original = ApplicationSettings.default
        original.panels.leftColumns = [.kind, .name, .finderTags]
        original.panels.rightColumns = [.name, .modified, .size]
        original.panels.theme = .glassDark
        original.viewerEditorTerminal.editorBundleIdentifier = "org.example.editor"
        original.operations.cloneEnabled = false
        original.general.showHiddenFiles = true
        try store.save(original)
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store.url)) as? [String: Any])
        var settings = try XCTUnwrap(document["settings"] as? [String: Any])
        settings.removeValue(forKey: "paneColumnLayouts")
        document["settings"] = settings
        let legacy = try JSONSerialization.data(withJSONObject: document)
        try legacy.write(to: store.url)

        let loaded = try store.loadOrBackup()
        XCTAssertNil(loaded.diagnostic)
        XCTAssertEqual(loaded.settings, original)
        XCTAssertEqual(try Data(contentsOf: store.url), legacy)
        let local = PaneLocation.local(URL(fileURLWithPath: "/fixture", isDirectory: true))
        let archive = PaneLocation.archive(archiveURL: URL(fileURLWithPath: "/fixture.zip"), innerPath: "")
        let layouts = loaded.settings.paneColumnLayouts
        XCTAssertEqual(layouts.layout(for: local, migrationColumns: original.panels.leftColumns).visibleColumns,
                       [.kind, .name, .finderTags])
        XCTAssertEqual(layouts.layout(for: local, migrationColumns: original.panels.rightColumns).visibleColumns,
                       [.name, .modified, .size])
        XCTAssertEqual(layouts.layout(for: archive, migrationColumns: original.panels.leftColumns).visibleColumns, [.name])
        XCTAssertFalse(layouts.hasOverride(for: local))
    }

    func testExplicitOverrideAndDefaultPersistAndResetFollowsLaterDefaults() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SettingsStore(url: directory.appendingPathComponent("settings.json"))
        let first = PaneLocation.local(directory.appendingPathComponent("first", isDirectory: true))
        let same = PaneLocation.local(URL(fileURLWithPath: directory.path + "/unused/../first"))
        let second = PaneLocation.local(directory.appendingPathComponent("second", isDirectory: true))
        var layout = PaneColumnLayout(visibleColumns: [.size, .name, .attributes])
        layout.setWidth(265, for: .name)
        layout.setWidth(135, for: .attributes)
        layout.setVisibleColumns([.name, .size])
        var settings = ApplicationSettings.default
        var revision = SettingsRevision(0)
        func edit(_ mutation: SettingsMutation) throws -> SettingsChange {
            let change = try settings.applying(mutation, revision: revision)
            settings = change.settings
            revision = change.revision
            return change
        }
        func columns(at location: PaneLocation, pane: String = "left") -> PaneColumnLayout {
            settings.paneColumnLayouts.layout(for: location, migrationColumns: settings.panels.columns(forPaneID: pane))
        }

        XCTAssertTrue(try edit(.setPaneColumnLayout(first, nil)).changedKeys.isEmpty)
        XCTAssertEqual(try edit(.setPaneColumnLayout(first, layout)).changedKeys, [.paneColumnLayouts])
        XCTAssertEqual(columns(at: same, pane: "right"), layout)
        XCTAssertNotEqual(columns(at: second), layout)
        _ = try edit(.setDefaultPaneColumnLayout(columns(at: first)))
        XCTAssertEqual(columns(at: second), layout)
        XCTAssertEqual(try edit(.setDefaultPaneColumnLayout(layout)).changedKeys, [])
        try store.save(settings)
        settings = try store.loadOrBackup().settings
        XCTAssertEqual(columns(at: first), layout)
        XCTAssertEqual(columns(at: second), layout)
        XCTAssertTrue(settings.paneColumnLayouts.hasOverride(for: same))
        XCTAssertFalse(settings.paneColumnLayouts.hasOverride(for: second))

        var nextDefault = PaneColumnLayout(visibleColumns: [.name, .modified])
        nextDefault.setWidth(212, for: .modified)
        _ = try edit(.setDefaultPaneColumnLayout(nextDefault))
        XCTAssertEqual(columns(at: first), layout)
        _ = try edit(.setPaneColumnLayout(first, nil))
        XCTAssertEqual(columns(at: first, pane: "right"), nextDefault)
        _ = try edit(.setDefaultPaneColumnLayout(layout))
        XCTAssertEqual(columns(at: first), layout)
        try store.save(settings)
        XCTAssertFalse(try store.loadOrBackup().settings.paneColumnLayouts.hasOverride(for: first))
    }

    func testTypedOverridesAndSharedDefaultAcrossProviders() throws {
        let path = "/path/one.zip"
        let url = URL(fileURLWithPath: path)
        let local = PaneLocation.local(url)
        let archive = PaneLocation.archive(archiveURL: url, innerPath: "a/b")
        let sameArchive = PaneLocation.archive(archiveURL: url, innerPath: "/a//b/")
        let anotherArchiveFolder = PaneLocation.archive(archiveURL: url, innerPath: "c")
        let remote = PaneLocation.remote(profileID: "one", path: path)
        let sameRemote = PaneLocation.remote(profileID: "one", path: "/path/./other/../one.zip/")
        let anotherProfile = PaneLocation.remote(profileID: "two", path: path)
        let archiveLayout = PaneColumnLayout(visibleColumns: [.name, .attributes])
        let remoteLayout = PaneColumnLayout(visibleColumns: [.name, .extension])
        var localLayout = PaneColumnLayout(visibleColumns: [.name, .kind])
        localLayout.setWidth(160, for: .kind)
        var sharedDefault = PaneColumnLayout(visibleColumns: [.modified, .name, .kind])
        sharedDefault.setWidth(151, for: .modified)
        var settings = ApplicationSettings.default
        for (location, layout) in [(local, localLayout), (archive, archiveLayout), (remote, remoteLayout)] {
            settings = try settings.applying(.setPaneColumnLayout(location, layout), revision: .init(0)).settings
        }
        settings = try settings.applying(.setDefaultPaneColumnLayout(sharedDefault), revision: .init(0)).settings
        let layouts = settings.paneColumnLayouts
        XCTAssertEqual(layouts.layout(for: local, migrationColumns: [.name]), localLayout)
        XCTAssertEqual(layouts.layout(for: sameArchive, migrationColumns: [.name]), archiveLayout)
        XCTAssertTrue(layouts.hasOverride(for: sameArchive))
        XCTAssertEqual(layouts.layout(for: .local(url.deletingLastPathComponent()), migrationColumns: [.name]), sharedDefault)
        var supportedDefault = sharedDefault
        supportedDefault.setVisibleColumns([.name, .modified])
        XCTAssertEqual(layouts.layout(for: anotherArchiveFolder, migrationColumns: [.name]), supportedDefault)
        XCTAssertFalse(layouts.hasOverride(for: anotherArchiveFolder))
        XCTAssertEqual(layouts.layout(for: sameRemote, migrationColumns: [.name]), remoteLayout)
        XCTAssertTrue(layouts.hasOverride(for: sameRemote))
        XCTAssertEqual(layouts.layout(for: anotherProfile, migrationColumns: [.name]), supportedDefault)
    }

    func testHiddenColumnKeepsItsOrderAndWidthWhenToggled() {
        var layout = PaneColumnLayout(visibleColumns: [.name, .attributes, .size, .modified])
        layout.setWidth(145, for: .attributes)
        layout.setVisibleColumns([.size, .modified])
        XCTAssertEqual(layout.visibleColumns, [.name, .size, .modified])
        layout.reorderDisplayedColumns([.size, .name, .modified])
        layout.setVisibleColumns([.attributes, .size, .modified])
        XCTAssertEqual(layout.visibleColumns, [.size, .attributes, .name, .modified])
        XCTAssertEqual(layout.columns.first(where: { $0.id == .attributes })?.width, 145)
    }
}
