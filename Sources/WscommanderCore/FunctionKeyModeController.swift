import Foundation
import IOKit
import IOKit.hidsystem

public protocol SystemFunctionKeyModeBackend: AnyObject {
    func readStandardFunctionKeysEnabled() -> Bool?
    @discardableResult
    func setStandardFunctionKeysEnabled(_ enabled: Bool) -> Bool
}

public final class NoopFunctionKeyModeBackend: SystemFunctionKeyModeBackend {
    public init() {}

    public func readStandardFunctionKeysEnabled() -> Bool? { nil }

    @discardableResult
    public func setStandardFunctionKeysEnabled(_ enabled: Bool) -> Bool { false }
}

public final class IOKitFunctionKeyModeBackend: SystemFunctionKeyModeBackend {
    public init() {}

    private func withHIDSystemConnection<T>(_ body: (io_connect_t) -> T?) -> T? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var connect: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connect) == KERN_SUCCESS else {
            return nil
        }
        defer { IOServiceClose(connect) }
        return body(connect)
    }

    public func readStandardFunctionKeysEnabled() -> Bool? {
        withHIDSystemConnection { connect in
            var parameter: Unmanaged<CFTypeRef>?
            let status = IOHIDCopyCFTypeParameter(connect, kIOHIDFKeyModeKey as CFString, &parameter)
            guard status == KERN_SUCCESS, let value = parameter?.takeRetainedValue() else { return nil }
            guard let number = value as? NSNumber else { return nil }
            return number.int64Value != 0
        }
    }

    @discardableResult
    public func setStandardFunctionKeysEnabled(_ enabled: Bool) -> Bool {
        withHIDSystemConnection { connect in
            let mode = NSNumber(value: Int64(enabled ? 1 : 0))
            return IOHIDSetCFTypeParameter(connect, kIOHIDFKeyModeKey as CFString, mode) == KERN_SUCCESS
        } ?? false
    }
}

/// Temporarily enables standard F1–F12 function keys while WS Commander is active if macOS is set to media keys.
public final class FunctionKeyModeController {
    private let backend: any SystemFunctionKeyModeBackend
    public private(set) var isEnabled: Bool
    public private(set) var isAppActive = false
    public private(set) var isOverridingSystemMode = false

    public init(backend: any SystemFunctionKeyModeBackend, isEnabled: Bool) {
        self.backend = backend
        self.isEnabled = isEnabled
    }

    public func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        if !enabled {
            restoreIfNeeded()
        } else if isAppActive {
            applyOverrideIfNeeded()
        }
    }

    public func applicationDidBecomeActive() {
        isAppActive = true
        if isEnabled {
            applyOverrideIfNeeded()
        }
    }

    public func applicationWillResignActive() {
        isAppActive = false
        restoreIfNeeded()
    }

    public func applicationWillTerminate() {
        isAppActive = false
        restoreIfNeeded()
    }

    public func systemDidWake() {
        guard isEnabled, isAppActive, isOverridingSystemMode else { return }
        _ = backend.setStandardFunctionKeysEnabled(true)
    }

    private func applyOverrideIfNeeded() {
        guard isEnabled, isAppActive, !isOverridingSystemMode else { return }
        guard let currentSystemMode = backend.readStandardFunctionKeysEnabled(), !currentSystemMode else { return }
        if backend.setStandardFunctionKeysEnabled(true) {
            isOverridingSystemMode = true
        }
    }

    private func restoreIfNeeded() {
        guard isOverridingSystemMode else { return }
        _ = backend.setStandardFunctionKeysEnabled(false)
        isOverridingSystemMode = false
    }
}
