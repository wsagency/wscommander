import Darwin
import Foundation

/// A POSIX permission update applied as `(current | setMask) & ~clearMask`.
public struct PermissionBitChange: Sendable, Equatable {
    public let setMask: UInt16
    public let clearMask: UInt16

    public init(setMask: UInt16 = 0, clearMask: UInt16 = 0) {
        self.setMask = setMask
        self.clearMask = clearMask
    }
}

/// Finder tag modifications; `nil` on a request leaves tags unchanged.
public enum FinderTagChange: Sendable, Equatable {
    case add([String])
    case remove([String])
    case replace([String])
}

/// Requested file attribute changes. Nil values leave corresponding attributes unchanged.
public struct FileAttributeChanges: Sendable, Equatable {
    public var permissions: PermissionBitChange?
    public var modificationDate: Date?
    public var creationDate: Date?
    public var hidden: Bool?
    public var locked: Bool?
    public var tags: FinderTagChange?

    public init(
        permissions: PermissionBitChange? = nil,
        modificationDate: Date? = nil,
        creationDate: Date? = nil,
        hidden: Bool? = nil,
        locked: Bool? = nil,
        tags: FinderTagChange? = nil
    ) {
        self.permissions = permissions
        self.modificationDate = modificationDate
        self.creationDate = creationDate
        self.hidden = hidden
        self.locked = locked
        self.tags = tags
    }
}

/// The readable POSIX and Finder attributes for one filesystem item.
public struct FileAttributeSnapshot: Sendable, Equatable {
    public let permissions: UInt16
    public let modificationDate: Date
    public let creationDate: Date
    public let isHidden: Bool
    public let isLocked: Bool
    public let tags: [String]?
    public let isSymbolicLink: Bool

    public init(
        permissions: UInt16,
        modificationDate: Date,
        creationDate: Date,
        isHidden: Bool,
        isLocked: Bool,
        tags: [String]?,
        isSymbolicLink: Bool
    ) {
        self.permissions = permissions
        self.modificationDate = modificationDate
        self.creationDate = creationDate
        self.isHidden = isHidden
        self.isLocked = isLocked
        self.tags = tags
        self.isSymbolicLink = isSymbolicLink
    }
}

/// Per-item attribute application result, including partial failures and skipped features.
public struct FileAttributeItemOutcome: Sendable, Equatable, Identifiable {
    public let url: URL
    public let errors: [String]
    public let skipped: [String]

    public var id: String { url.path }
    public var succeeded: Bool { errors.isEmpty && skipped.isEmpty }

    public init(url: URL, errors: [String], skipped: [String]) {
        self.url = url
        self.errors = errors
        self.skipped = skipped
    }
}

/// The complete ordered result of an attribute-edit request.
public struct FileAttributeEditReport: Sendable, Equatable {
    public let outcomes: [FileAttributeItemOutcome]

    public init(outcomes: [FileAttributeItemOutcome]) {
        self.outcomes = outcomes
    }
}

/// Reads and applies POSIX and Finder attributes without following links by default.
public enum FileAttributesEditing {
    /// Reads permissions, flags, dates, and (for non-links) Finder tags.
    public static func read(_ url: URL, followSymlinkTarget: Bool = false) throws -> FileAttributeSnapshot {
        let linkInfo = try lstatInfo(url)
        let isLink = (linkInfo.st_mode & S_IFMT) == S_IFLNK
        let info: stat
        if isLink && followSymlinkTarget {
            var targetInfo = stat()
            guard stat(url.path, &targetInfo) == 0 else { throw CorePOSIXError(errno) }
            info = targetInfo
        } else {
            info = linkInfo
        }

        let tags: [String]?
        if isLink && !followSymlinkTarget {
            tags = nil
        } else {
            tags = try? url.resourceValues(forKeys: [.tagNamesKey]).tagNames
        }
        return FileAttributeSnapshot(
            permissions: UInt16(info.st_mode & 0o7777),
            modificationDate: date(info.st_mtimespec),
            creationDate: date(info.st_birthtimespec),
            isHidden: (info.st_flags & UInt32(UF_HIDDEN)) != 0,
            isLocked: (info.st_flags & UInt32(UF_IMMUTABLE)) != 0,
            tags: tags,
            isSymbolicLink: isLink
        )
    }

    /// Applies changes to targets, optionally recursively expanding directories.
    /// Recursive traversal never follows symlinks. Each item reports individual errors.
    public static func apply(
        to targets: [URL],
        changes: FileAttributeChanges,
        recursively: Bool = false,
        followSymlinkTargets: Bool = false,
        progress: (@Sendable (FileAttributeItemOutcome) -> Void)? = nil
    ) throws -> FileAttributeEditReport {
        let items = try collectItems(targets, recursively: recursively)
        var outcomes: [FileAttributeItemOutcome] = []
        outcomes.reserveCapacity(items.count)
        for item in items {
            try Task.checkCancellation()
            let outcome: FileAttributeItemOutcome
            if let error = item.discoveryError {
                outcome = FileAttributeItemOutcome(url: item.url, errors: [error], skipped: [])
            } else {
                outcome = apply(changes, to: item.url, followSymlinkTarget: followSymlinkTargets)
            }
            outcomes.append(outcome)
            progress?(outcome)
        }
        return FileAttributeEditReport(outcomes: outcomes)
    }

    private struct TargetItem {
        let url: URL
        var discoveryError: String?
    }

    private static func collectItems(_ targets: [URL], recursively: Bool) throws -> [TargetItem] {
        var result: [TargetItem] = []
        var visited: Set<String> = []

        func visit(_ url: URL) throws {
            try Task.checkCancellation()
            let path = url.standardizedFileURL.path
            guard visited.insert(path).inserted else { return }
            let info: stat
            do {
                info = try lstatInfo(url)
            } catch {
                result.append(TargetItem(url: url, discoveryError: error.localizedDescription))
                return
            }

            let itemIndex = result.count
            result.append(TargetItem(url: url, discoveryError: nil))
            guard recursively, (info.st_mode & S_IFMT) == S_IFDIR else { return }

            let names: [String]
            do {
                names = try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
            } catch {
                result[itemIndex].discoveryError = error.localizedDescription
                return
            }
            for name in names {
                try visit(url.appendingPathComponent(name))
            }
        }

        for target in targets { try visit(target) }
        return result
    }

    private static func apply(
        _ changes: FileAttributeChanges,
        to url: URL,
        followSymlinkTarget: Bool
    ) -> FileAttributeItemOutcome {
        var errors: [String] = []
        var skipped: [String] = []
        do {
            let linkInfo = try lstatInfo(url)
            let isLink = (linkInfo.st_mode & S_IFMT) == S_IFLNK
            if isLink && !followSymlinkTarget {
                applySymlinkChanges(changes, to: url, initialInfo: linkInfo, errors: &errors, skipped: &skipped)
            } else {
                applyRegularChanges(
                    changes,
                    to: url,
                    initialInfo: linkInfo,
                    errors: &errors,
                    skipped: &skipped
                )
            }
        } catch {
            errors.append(error.localizedDescription)
        }
        return FileAttributeItemOutcome(url: url, errors: errors, skipped: skipped)
    }

    private static func applyRegularChanges(
        _ changes: FileAttributeChanges,
        to url: URL,
        initialInfo: stat,
        errors: inout [String],
        skipped: inout [String]
    ) {
        var info = initialInfo
        if (initialInfo.st_mode & S_IFMT) == S_IFLNK {
            guard stat(url.path, &info) == 0 else {
                errors.append(CorePOSIXError(errno).localizedDescription)
                return
            }
        }

        if changes.locked == false {
            applyFlags(changes, to: url, info: info, follows: true, errors: &errors, skipped: &skipped)
        }
        if let permissions = changes.permissions {
            let current = UInt16(info.st_mode & 0o7777)
            let next = (current | permissions.setMask) & ~permissions.clearMask
            if chmod(url.path, mode_t(next)) != 0 { errors.append(CorePOSIXError(errno).localizedDescription) }
        }
        if let modificationDate = changes.modificationDate {
            applyDate(modificationDate, attribute: attrgroup_t(ATTR_CMN_MODTIME), to: url, errors: &errors)
        }
        if let creationDate = changes.creationDate {
            applyDate(creationDate, attribute: attrgroup_t(ATTR_CMN_CRTIME), to: url, errors: &errors)
        }
        if let tags = changes.tags {
            applyTags(tags, to: url, errors: &errors)
        }
        if changes.hidden != nil || changes.locked == true {
            applyFlags(changes, to: url, info: info, follows: true, errors: &errors, skipped: &skipped)
        }
    }

    private static func applySymlinkChanges(
        _ changes: FileAttributeChanges,
        to url: URL,
        initialInfo: stat,
        errors: inout [String],
        skipped: inout [String]
    ) {
        if changes.modificationDate != nil || changes.creationDate != nil {
            skipped.append(String(localized: "Dates are not changed on a symbolic link unless followSymlinkTargets is enabled.", bundle: .main, comment: "File attribute editing note."))
        }
        if changes.tags != nil {
            skipped.append(String(localized: "Finder tags are not changed on a symbolic link unless followSymlinkTargets is enabled.", bundle: .main, comment: "File attribute editing note."))
        }
        if changes.permissions != nil {
            let current = UInt16(initialInfo.st_mode & 0o7777)
            let change = changes.permissions!
            let next = (current | change.setMask) & ~change.clearMask
            if lchmod(url.path, mode_t(next)) != 0 {
                skipped.append(String(localized: "Symbolic-link permissions are unsupported: \(CorePOSIXError(errno).localizedDescription)", bundle: .main, comment: "File attribute editing note."))
            }
        }
        applyFlags(changes, to: url, info: initialInfo, follows: false, errors: &errors, skipped: &skipped)
    }

    private static func applyFlags(
        _ changes: FileAttributeChanges,
        to url: URL,
        info: stat,
        follows: Bool,
        errors: inout [String],
        skipped: inout [String]
    ) {
        guard changes.hidden != nil || changes.locked != nil else { return }
        let flags = updatedFlags(info.st_flags, hidden: changes.hidden, locked: changes.locked)
        let status = follows ? chflags(url.path, flags) : lchflags(url.path, flags)
        guard status != 0 else { return }
        let message = CorePOSIXError(errno).localizedDescription
        if !follows { skipped.append(String(localized: "Symbolic-link flags are unsupported: \(message)", bundle: .main, comment: "File attribute editing note.")) }
        else { errors.append(message) }
    }

    private static func updatedFlags(_ current: UInt32, hidden: Bool?, locked: Bool?) -> UInt32 {
        var flags = current
        if let hidden {
            if hidden { flags |= UInt32(UF_HIDDEN) } else { flags &= ~UInt32(UF_HIDDEN) }
        }
        if let locked {
            if locked { flags |= UInt32(UF_IMMUTABLE) } else { flags &= ~UInt32(UF_IMMUTABLE) }
        }
        return flags
    }

    private static let flagOpenOptions = O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW

    static func canChangeFlags(at url: URL, expected: LocalFileOperations.EntryVersion) -> Bool {
        let info = expected.info
        guard expected.isRegularFile || info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_flags & UInt32(SF_IMMUTABLE | SF_DATALESS) == 0 else { return false }
        let fd = open(url.path, flagOpenOptions)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var current = stat()
        var volume = statfs()
        return fstat(fd, &current) == 0 && expected.matches(.init(info: current))
            && fstatfs(fd, &volume) == 0 && volume.f_flags & UInt32(MNT_RDONLY) == 0
    }

    /// Keep a flag edit bound to the exact version displayed before the user clicked.
    /// Even a path replacement after fstat cannot redirect fchflags to a different file.
    static func changeFlags(at url: URL, expected: LocalFileOperations.EntryVersion,
                            hidden: Bool?, locked: Bool?) throws {
        let fd = open(url.path, flagOpenOptions)
        guard fd >= 0 else { throw CorePOSIXError(errno) }
        defer { close(fd) }
        var current = stat()
        guard fstat(fd, &current) == 0 else { throw CorePOSIXError(errno) }
        guard expected.matches(.init(info: current)),
              [S_IFREG, S_IFDIR].contains(current.st_mode & S_IFMT) else { throw CorePOSIXError(ESTALE) }
        let flags = updatedFlags(current.st_flags, hidden: hidden, locked: locked)
        try Task.checkCancellation()
        guard fchflags(fd, flags) == 0 else { throw CorePOSIXError(errno) }
    }

    private static func applyDate(
        _ value: Date,
        attribute: attrgroup_t,
        to url: URL,
        errors: inout [String]
    ) {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attribute
        var timestamp = makeTimespec(value)
        let status = setattrlist(url.path, &attributes, &timestamp, MemoryLayout<timespec>.size, 0)
        if status != 0 { errors.append(CorePOSIXError(errno).localizedDescription) }
    }

    private static func makeTimespec(_ date: Date) -> timespec {
        let interval = date.timeIntervalSince1970
        let seconds = floor(interval)
        let nanoseconds = (interval - seconds) * 1_000_000_000
        return timespec(tv_sec: time_t(seconds), tv_nsec: Int(nanoseconds))
    }

    private static func date(_ value: timespec) -> Date {
        Date(timeIntervalSince1970: TimeInterval(value.tv_sec) + TimeInterval(value.tv_nsec) / 1_000_000_000)
    }

    private static func applyTags(_ change: FinderTagChange, to url: URL, errors: inout [String]) {
        var targetURL = url
        targetURL.removeCachedResourceValue(forKey: .tagNamesKey)
        let current: [String]
        do {
            current = try targetURL.resourceValues(forKeys: [.tagNamesKey]).tagNames ?? []
        } catch {
            errors.append(error.localizedDescription)
            return
        }
        let newTags: [String]
        switch change {
        case .add(let names):
            newTags = orderedUnique(current + names)
        case .remove(let names):
            let removed = Set(names)
            newTags = current.filter { !removed.contains($0) }
        case .replace(let names):
            newTags = orderedUnique(names)
        }
        do {
            try (targetURL as NSURL).setResourceValue(newTags, forKey: .tagNamesKey)
            targetURL.removeCachedResourceValue(forKey: .tagNamesKey)
        } catch {
            errors.append(error.localizedDescription)
        }
    }

    private static func orderedUnique(_ values: [String]) -> [String] {
        var seen: Set<String> = []
        return values.filter { seen.insert($0).inserted }
    }

    private static func lstatInfo(_ url: URL) throws -> stat {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw CorePOSIXError(errno) }
        return info
    }
}

