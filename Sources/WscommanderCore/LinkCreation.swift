import Darwin
import Foundation

/// How a newly created symbolic link should refer to its target.
public enum SymbolicLinkTargetStyle: Sendable, Equatable {
    case relative
    case absolute
}

/// Errors raised while validating or creating links.
public enum LinkCreationError: Error, LocalizedError, Sendable {
    case invalidName(String)
    case destinationExists(String)
    case parentIsNotDirectory(String)
    case sourceIsNotRegularFile(String)
    case differentVolumes

    public var errorDescription: String? {
        switch self {
        case .invalidName(let name): return String(localized: "Invalid link name: \(name)", bundle: .main, comment: "Link creation error for an invalid link name.")
        case .destinationExists(let path): return String(localized: "The link destination already exists: \(path)", bundle: .main, comment: "Link creation error when a destination already exists.")
        case .parentIsNotDirectory(let path): return String(localized: "The destination parent is not a directory: \(path)", bundle: .main, comment: "Link creation error when the destination parent is not a directory.")
        case .sourceIsNotRegularFile(let path): return String(localized: "A hard-link source must be a regular file: \(path)", bundle: .main, comment: "Link creation error when a hard-link source is not a regular file.")
        case .differentVolumes: return String(localized: "A hard link cannot cross filesystem volumes.", bundle: .main, comment: "Link creation error when a hard link crosses volumes.")
        }
    }
}

/// Creates symbolic and hard links without replacing existing filesystem objects.
public enum LinkCreation {
    /// Creates a symbolic link with a relative or absolute target string.
    @discardableResult
    public static func symbolicLink(
        to target: URL,
        named name: String,
        in directory: URL,
        targetStyle: SymbolicLinkTargetStyle = .relative
    ) throws -> URL {
        try validateName(name)
        _ = try directoryInfo(directory)
        let destination = directory.appendingPathComponent(name)
        try ensureDestinationDoesNotExist(destination)

        let targetPath: String
        switch targetStyle {
        case .absolute:
            targetPath = target.standardizedFileURL.path
        case .relative:
            targetPath = relativePath(from: directory.standardizedFileURL, to: target.standardizedFileURL)
        }
        guard Darwin.symlink(targetPath, destination.path) == 0 else {
            if errno == EEXIST { throw LinkCreationError.destinationExists(destination.path) }
            throw CorePOSIXError(errno)
        }
        return destination
    }

    /// Creates a hard link after confirming the source is regular and on the same volume.
    @discardableResult
    public static func hardLink(
        to source: URL,
        named name: String,
        in directory: URL
    ) throws -> URL {
        try validateName(name)
        let sourceInfo = try regularFileInfo(source)
        let parentInfo = try directoryInfo(directory)
        guard sourceInfo.st_dev == parentInfo.st_dev else { throw LinkCreationError.differentVolumes }

        let destination = directory.appendingPathComponent(name)
        try ensureDestinationDoesNotExist(destination)
        guard link(source.path, destination.path) == 0 else {
            if errno == EEXIST { throw LinkCreationError.destinationExists(destination.path) }
            if errno == EXDEV { throw LinkCreationError.differentVolumes }
            throw CorePOSIXError(errno)
        }
        return destination
    }

    private static func validateName(_ name: String) throws {
        guard !name.isEmpty,
              name != ".",
              name != "..",
              !name.contains("/"),
              !name.contains("\0") else {
            throw LinkCreationError.invalidName(name)
        }
    }

    private static func ensureDestinationDoesNotExist(_ url: URL) throws {
        var info = stat()
        if lstat(url.path, &info) == 0 { throw LinkCreationError.destinationExists(url.path) }
        if errno != ENOENT { throw CorePOSIXError(errno) }
    }

    private static func directoryInfo(_ url: URL) throws -> stat {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw CorePOSIXError(errno) }
        guard (info.st_mode & S_IFMT) == S_IFDIR else {
            throw LinkCreationError.parentIsNotDirectory(url.path)
        }
        return info
    }

    private static func regularFileInfo(_ url: URL) throws -> stat {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw CorePOSIXError(errno) }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            throw LinkCreationError.sourceIsNotRegularFile(url.path)
        }
        return info
    }

    private static func relativePath(from base: URL, to target: URL) -> String {
        let baseComponents = base.pathComponents
        let targetComponents = target.pathComponents
        var commonCount = 0
        while commonCount < min(baseComponents.count, targetComponents.count),
              baseComponents[commonCount] == targetComponents[commonCount] {
            commonCount += 1
        }
        let upward = Array(repeating: "..", count: baseComponents.count - commonCount)
        let downward = Array(targetComponents.dropFirst(commonCount))
        let components = upward + downward
        return components.isEmpty ? "." : components.joined(separator: "/")
    }
}

