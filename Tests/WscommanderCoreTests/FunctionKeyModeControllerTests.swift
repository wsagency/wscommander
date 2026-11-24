import Foundation
import XCTest
import WscommanderCore

private final class FakeFunctionKeyModeBackend: SystemFunctionKeyModeBackend {
    var currentMode: Bool?
    var writeResult = true
    var readCount = 0
    var writes: [Bool] = []

    init(currentMode: Bool?) {
        self.currentMode = currentMode
    }

    func readStandardFunctionKeysEnabled() -> Bool? {
        readCount += 1
        return currentMode
    }

    func setStandardFunctionKeysEnabled(_ enabled: Bool) -> Bool {
        writes.append(enabled)
        guard writeResult else { return false }
        currentMode = enabled
        return true
    }
}

final class FunctionKeyModeControllerTests: XCTestCase {
    func testKeyboardSettingsDecodingDefaultsAndRoundTrip() throws {
        let legacyJSON = Data(#"{"preset":"totalCommander","bindings":[],"recentCommands":[]}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(KeyboardSettings.self, from: legacyJSON)
        XCTAssertTrue(decodedLegacy.automaticStandardFunctionKeys)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("settings.json")
        let store = SettingsStore(url: url)
        var saved = ApplicationSettings.default
        saved.keyboard.automaticStandardFunctionKeys = false
        try store.save(saved)
        XCTAssertFalse(try store.loadOrBackup().settings.keyboard.automaticStandardFunctionKeys)

        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var settingsObject = try XCTUnwrap(document["settings"] as? [String: Any])
        var keyboardObject = try XCTUnwrap(settingsObject["keyboard"] as? [String: Any])
        keyboardObject.removeValue(forKey: "automaticStandardFunctionKeys")
        settingsObject["keyboard"] = keyboardObject
        document["settings"] = settingsObject
        try JSONSerialization.data(withJSONObject: document).write(to: url)
        XCTAssertTrue(try store.loadOrBackup().settings.keyboard.automaticStandardFunctionKeys)

        let disabled = KeyboardSettings(automaticStandardFunctionKeys: false)
        let encodedDisabled = try JSONEncoder().encode(disabled)
        let decodedDisabled = try JSONDecoder().decode(KeyboardSettings.self, from: encodedDisabled)
        XCTAssertFalse(decodedDisabled.automaticStandardFunctionKeys)

        let enabled = KeyboardSettings(automaticStandardFunctionKeys: true)
        let encodedEnabled = try JSONEncoder().encode(enabled)
        let decodedEnabled = try JSONDecoder().decode(KeyboardSettings.self, from: encodedEnabled)
        XCTAssertTrue(decodedEnabled.automaticStandardFunctionKeys)
    }

    func testApplicationSettingsMutationUpdatesAutomaticFunctionKeys() throws {
        let initial = ApplicationSettings.default
        XCTAssertTrue(initial.keyboard.automaticStandardFunctionKeys)

        let noOp = try initial.applying(.setAutomaticStandardFunctionKeys(true), revision: SettingsRevision(3))
        XCTAssertEqual(noOp.revision, SettingsRevision(3))
        XCTAssertTrue(noOp.changedKeys.isEmpty)

        let disabled = try initial.applying(.setAutomaticStandardFunctionKeys(false), revision: SettingsRevision(3))
        XCTAssertEqual(disabled.revision, SettingsRevision(4))
        XCTAssertEqual(disabled.changedKeys, [.automaticFunctionKeys])
        XCTAssertFalse(disabled.settings.keyboard.automaticStandardFunctionKeys)

        let reEnabled = try disabled.settings.applying(.setAutomaticStandardFunctionKeys(true), revision: disabled.revision)
        XCTAssertEqual(reEnabled.revision, SettingsRevision(5))
        XCTAssertEqual(reEnabled.changedKeys, [.automaticFunctionKeys])
        XCTAssertTrue(reEnabled.settings.keyboard.automaticStandardFunctionKeys)
    }

    func testAlreadyStandardSystemModeIsLeftUntouched() {
        let backend = FakeFunctionKeyModeBackend(currentMode: true)
        let controller = FunctionKeyModeController(backend: backend, isEnabled: true)

        controller.applicationDidBecomeActive()
        XCTAssertTrue(controller.isAppActive)
        XCTAssertFalse(controller.isOverridingSystemMode)
        XCTAssertTrue(backend.writes.isEmpty)
        XCTAssertEqual(backend.currentMode, true)

        controller.applicationWillResignActive()
        controller.applicationWillTerminate()
        XCTAssertTrue(backend.writes.isEmpty)
        XCTAssertEqual(backend.currentMode, true)
    }

    func testMediaKeyModeSwitchesToStandardWhileActiveAndRestoresOnResignAndTerminate() {
        let backend = FakeFunctionKeyModeBackend(currentMode: false)
        let controller = FunctionKeyModeController(backend: backend, isEnabled: true)

        controller.applicationDidBecomeActive()
        XCTAssertTrue(controller.isOverridingSystemMode)
        XCTAssertEqual(backend.writes, [true])
        XCTAssertEqual(backend.currentMode, true)

        // Duplicate activation must not re-read system=true and clear override tracking.
        controller.applicationDidBecomeActive()
        XCTAssertTrue(controller.isOverridingSystemMode)
        XCTAssertEqual(backend.writes, [true])
        XCTAssertEqual(backend.readCount, 1)

        controller.applicationWillResignActive()
        XCTAssertFalse(controller.isAppActive)
        XCTAssertFalse(controller.isOverridingSystemMode)
        XCTAssertEqual(backend.writes, [true, false])
        XCTAssertEqual(backend.currentMode, false)

        // Re-activate then terminate (idempotent second terminate call must not write twice).
        controller.applicationDidBecomeActive()
        XCTAssertEqual(backend.writes, [true, false, true])
        XCTAssertTrue(controller.isOverridingSystemMode)

        controller.applicationWillTerminate()
        controller.applicationWillTerminate()
        XCTAssertFalse(controller.isOverridingSystemMode)
        XCTAssertEqual(backend.writes, [true, false, true, false])
        XCTAssertEqual(backend.currentMode, false)
    }

    func testTogglingSettingWhileActiveRestoresAndReapplies() {
        let backend = FakeFunctionKeyModeBackend(currentMode: false)
        let controller = FunctionKeyModeController(backend: backend, isEnabled: true)

        controller.applicationDidBecomeActive()
        XCTAssertTrue(controller.isOverridingSystemMode)
        XCTAssertEqual(backend.writes, [true])

        controller.setEnabled(false)
        XCTAssertFalse(controller.isEnabled)
        XCTAssertFalse(controller.isOverridingSystemMode)
        XCTAssertEqual(backend.writes, [true, false])
        XCTAssertEqual(backend.currentMode, false)

        controller.setEnabled(true)
        XCTAssertTrue(controller.isEnabled)
        XCTAssertTrue(controller.isOverridingSystemMode)
        XCTAssertEqual(backend.writes, [true, false, true])
        XCTAssertEqual(backend.currentMode, true)
    }

    func testExternalSystemChangeWhileInactiveIsRespectedOnNextActivate() {
        let backend = FakeFunctionKeyModeBackend(currentMode: false)
        let controller = FunctionKeyModeController(backend: backend, isEnabled: true)

        controller.applicationDidBecomeActive()
        controller.applicationWillResignActive()
        XCTAssertEqual(backend.writes, [true, false])

        // User enables standard F1-F12 system-wide while app is inactive.
        backend.currentMode = true
        controller.applicationDidBecomeActive()
        XCTAssertFalse(controller.isOverridingSystemMode)
        XCTAssertEqual(backend.writes, [true, false])

        controller.applicationWillResignActive()
        XCTAssertEqual(backend.writes, [true, false])
        XCTAssertEqual(backend.currentMode, true)
    }

    func testSystemDidWakeReappliesOnlyWhenActivelyOverriding() {
        let backend = FakeFunctionKeyModeBackend(currentMode: false)
        let controller = FunctionKeyModeController(backend: backend, isEnabled: true)

        controller.systemDidWake()
        XCTAssertTrue(backend.writes.isEmpty)

        controller.applicationDidBecomeActive()
        XCTAssertEqual(backend.writes, [true])

        controller.systemDidWake()
        XCTAssertEqual(backend.writes, [true, true])

        controller.applicationWillResignActive()
        controller.systemDidWake()
        XCTAssertEqual(backend.writes, [true, true, false])
    }

    func testFailedBackendWriteDoesNotMarkOverrideOrRestore() {
        let backend = FakeFunctionKeyModeBackend(currentMode: false)
        backend.writeResult = false
        let controller = FunctionKeyModeController(backend: backend, isEnabled: true)

        controller.applicationDidBecomeActive()
        XCTAssertFalse(controller.isOverridingSystemMode)
        XCTAssertEqual(backend.writes, [true])
        XCTAssertEqual(backend.currentMode, false)

        controller.applicationWillResignActive()
        XCTAssertEqual(backend.writes, [true])
    }
}
