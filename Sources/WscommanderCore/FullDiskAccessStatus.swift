import Darwin
import Foundation

public enum FullDiskAccessStatus: Equatable, Sendable {
    case granted
    case notGranted
}

public enum FullDiskAccessInspector {
    public static let systemSettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
    public static let onboardingCompletionDefaultsKey = "WscommanderOnboardingCompletedVersion"
    public static let currentOnboardingVersion = 1

    public static func defaultProbePaths(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        [
            URL(fileURLWithPath: "/Library/Application Support/com.apple.TCC/TCC.db"),
            homeDirectory.appendingPathComponent("Library/Safari/Bookmarks.plist"),
            homeDirectory.appendingPathComponent("Library/Safari/CloudTabs.db"),
            homeDirectory.appendingPathComponent("Library/Mail"),
            homeDirectory.appendingPathComponent("Library/Messages"),
        ]
    }

    /// Probes TCC-protected locations without triggering macOS per-folder privacy prompts.
    public static func checkStatus(probePaths: [URL] = defaultProbePaths()) -> FullDiskAccessStatus {
        var sawDenied = false
        for url in probePaths {
            let path = url.path
            var st = stat()
            if lstat(path, &st) != 0 {
                let code = errno
                if code == ENOENT || code == ENOTDIR { continue }
                if code == EPERM || code == EACCES { sawDenied = true }
                continue
            }
            if (st.st_mode & S_IFMT) == S_IFDIR {
                if let dir = opendir(path) {
                    closedir(dir)
                    return .granted
                }
                let code = errno
                if code == EPERM || code == EACCES { sawDenied = true }
            } else {
                let fd = open(path, O_RDONLY | O_NONBLOCK)
                if fd >= 0 {
                    close(fd)
                    return .granted
                }
                let code = errno
                if code == EPERM || code == EACCES { sawDenied = true }
            }
        }
        return sawDenied ? .notGranted : .notGranted
    }

    /// Inspects an error chain up to depth 6 for permission-denied POSIX or Cocoa errors.
    public static func isPermissionDeniedError(_ error: Error) -> Bool {
        var current: Error? = error
        var depth = 0
        while let err = current, depth < 6 {
            if let posix = err as? POSIXError, posix.code == .EPERM || posix.code == .EACCES {
                return true
            }
            if let cocoa = err as? CocoaError, cocoa.code == .fileReadNoPermission {
                return true
            }
            let nsError = err as NSError
            if nsError.domain == NSPOSIXErrorDomain,
               nsError.code == Int(EPERM) || nsError.code == Int(EACCES) {
                return true
            }
            if nsError.domain == NSCocoaErrorDomain,
               nsError.code == NSFileReadNoPermissionError {
                return true
            }
            current = nsError.userInfo[NSUnderlyingErrorKey] as? Error
            depth += 1
        }
        return false
    }

    public static func shouldPresentOnboardingOnLaunch(completedVersion: Int,
                                                     environment: [String: String],
                                                     arguments: [String]) -> Bool {
        guard completedVersion < currentOnboardingVersion else { return false }
        let blockedEnvKeys = [
            "WSCOMMANDER_SMOKE_HOME",
            "WSCOMMANDER_DISABLE_ONBOARDING",
            "XCTestConfigurationFilePath",
            "XCTestBundlePath",
            "XCTestSessionIdentifier",
        ]
        for key in blockedEnvKeys {
            if let value = environment[key], !value.isEmpty {
                return false
            }
        }
        if arguments.contains("-UITesting") || arguments.contains("-XCTest") {
            return false
        }
        return true
    }
}
