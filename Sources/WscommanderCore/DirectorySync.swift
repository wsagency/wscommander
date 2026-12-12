import Darwin
import Foundation

/// Why same-type file contents differ.
public enum SyncDifferenceReason: Sendable, Equatable {
    /// The files have different byte lengths.
    case size
    /// The files have equal lengths but different bytes.
    case content
}

/// The comparison state for a relative path.
public enum SyncDifference: Sendable, Equatable {
    /// The path exists only in the left tree.
    case leftOnly
    /// The path exists only in the right tree.
    case rightOnly
    /// The entries compare equal under the selected metadata/content options.
    case identical
    /// The files differ but neither timestamp exceeds the configured tolerance.
    case different(reason: SyncDifferenceReason)
    /// The left entry is newer beyond the configured tolerance.
    case newerLeft
    /// The right entry is newer beyond the configured tolerance.
    case newerRight
    /// One side is a directory and the other is not.
    case typeMismatch
}

/// The direction in which a synchronization plan copies data.
public enum SyncDirection: Sendable {
    /// Copies selected changes from left to right.
    case leftToRight
    /// Copies selected changes from right to left.
    case rightToLeft
    /// Copies one-sided or unambiguously newer entries in either direction.
    case both
}

/// The operation selected for a comparison item.
public enum SyncActionKind: Sendable, Equatable {
    /// Copies a left-side file into the right tree.
    case copyLeftToRight
    /// Copies a right-side file into the left tree.
    case copyRightToLeft
    /// Creates only the corresponding directory node on the right.
    case createDirectoryLeftToRight
    /// Creates only the corresponding directory node on the left.
    case createDirectoryRightToLeft
}

/// One path's comparison result.
public struct SyncComparison: Sendable, Equatable {
    /// Path relative to the compared root.
    public let relativePath: String
    /// Result of metadata, timestamp, and optional content checks.
    public let difference: SyncDifference
    /// The left entry's URL, when it exists.
    public let leftURL: URL?
    /// The right entry's URL, when it exists.
    public let rightURL: URL?
    /// Whether either entry is a directory.
    public let isDirectory: Bool
    /// Whether this item is selected when a plan is generated.
    public var selected: Bool

    public init(
        relativePath: String,
        difference: SyncDifference,
        leftURL: URL?,
        rightURL: URL?,
        isDirectory: Bool,
        selected: Bool = true
    ) {
        self.relativePath = relativePath
        self.difference = difference
        self.leftURL = leftURL
        self.rightURL = rightURL
        self.isDirectory = isDirectory
        self.selected = selected
    }
}

/// An individual, reviewable synchronization action.
public struct SyncAction: Sendable, Equatable {
    /// Path relative to the compared roots.
    public let relativePath: String
    /// Copy or directory-creation operation.
    public let kind: SyncActionKind
    /// Source entry URL.
    public let source: URL
    /// Destination entry URL.
    public let destination: URL
    /// Whether this destination existed when the comparison was made.
    public let overwritesExisting: Bool
    /// Whether execution should perform this action.
    public var enabled: Bool

    public init(
        relativePath: String,
        kind: SyncActionKind,
        source: URL,
        destination: URL,
        overwritesExisting: Bool,
        enabled: Bool
    ) {
        self.relativePath = relativePath
        self.kind = kind
        self.source = source
        self.destination = destination
        self.overwritesExisting = overwritesExisting
        self.enabled = enabled
    }
}

/// A comparison and the actions chosen for review.
public struct SyncPlan: Sendable {
    /// Comparisons represented by this plan.
    public let comparisons: [SyncComparison]
    /// Actions that can be individually enabled or disabled.
    public var actions: [SyncAction]

    public init(comparisons: [SyncComparison], actions: [SyncAction]) {
        self.comparisons = comparisons
        self.actions = actions
    }
}

/// Tree-comparison output, including paths that could not be inspected.
public struct DirectorySyncResult: Sendable {
    /// Comparison results for the requested trees.
    public let comparisons: [SyncComparison]
    /// Paths that could not be inspected without aborting the comparison.
    public let inaccessiblePaths: [String]
    /// Whether the comparison ended early because its `stop` closure asked it to.
    public let stoppedEarly: Bool

    public init(comparisons: [SyncComparison], inaccessiblePaths: [String], stoppedEarly: Bool = false) {
        self.comparisons = comparisons
        self.inaccessiblePaths = inaccessiblePaths
        self.stoppedEarly = stoppedEarly
    }
}

public enum DirectorySyncError: Error, Equatable, Sendable {
    /// A compared tree holds more entries than the caller allowed.
    case tooManyEntries(limit: Int)
}

/// Entry names to mark after a non-recursive directory comparison.
public struct DirectorySyncMarks: Sendable, Equatable {
    public let leftNames: Set<String>
    public let rightNames: Set<String>

    public init(leftNames: Set<String>, rightNames: Set<String>) {
        self.leftNames = leftNames
        self.rightNames = rightNames
    }
}

public extension DirectorySyncResult {
    /// Marks unique/newer files and, optionally, same-date size or content differences.
    func selectionMarks(compareSizes: Bool, compareContents: Bool) -> DirectorySyncMarks {
        var leftNames = Set<String>()
        var rightNames = Set<String>()
        for comparison in comparisons where !comparison.isDirectory {
            switch comparison.difference {
            case .leftOnly, .newerLeft:
                leftNames.insert(comparison.relativePath)
            case .rightOnly, .newerRight:
                rightNames.insert(comparison.relativePath)
            case .different(reason: .size):
                if compareSizes {
                    leftNames.insert(comparison.relativePath)
                    rightNames.insert(comparison.relativePath)
                }
            case .different(reason: .content):
                if compareContents {
                    leftNames.insert(comparison.relativePath)
                    rightNames.insert(comparison.relativePath)
                }
            case .identical, .typeMismatch: break
            }
        }
        return DirectorySyncMarks(leftNames: leftNames, rightNames: rightNames)
    }
}

/// Result for one selected plan item.
public struct SyncItemOutcome: Sendable, Equatable {
    /// Path associated with this execution result.
    public let relativePath: String
    /// Outcome reported by the underlying file operation.
    public let outcome: FileOperationOutcome

    public init(relativePath: String, outcome: FileOperationOutcome) {
        self.relativePath = relativePath
        self.outcome = outcome
    }
}

/// Results reported after executing the enabled actions in a plan.
public struct SyncExecutionReport: Sendable {
    /// Result for each selected action that was attempted.
    public let outcomes: [SyncItemOutcome]
    /// Whether cancellation interrupted the remaining actions.
    public let wasCancelled: Bool

    public init(outcomes: [SyncItemOutcome], wasCancelled: Bool) {
        self.outcomes = outcomes
        self.wasCancelled = wasCancelled
    }
}

/// Compares two directory trees and creates non-destructive copy plans.
public struct DirectorySync: Sendable {
    let trashOverride: (@Sendable (URL) throws -> Void)?
    public init() { trashOverride = nil }
    init(trash: @escaping @Sendable (URL) throws -> Void) { trashOverride = trash }

    /// Resolves each root alias, but skips symlinks encountered inside the trees.
    /// Inaccessible directories are reported without aborting the comparison.
    ///
    /// `maximumEntries` bounds each scanned tree; a larger tree throws
    /// `DirectorySyncError.tooManyEntries` instead of being read into memory. `stop` is asked after
    /// each comparison (in path order) and ends the comparison when it returns true.
    public func compare(
        left: URL,
        right: URL,
        recursive: Bool = true,
        dateTolerance: TimeInterval = 0,
        compareContents: Bool = false,
        includePattern: String? = nil,
        maximumEntries: Int? = nil,
        stop: ((SyncComparison) -> Bool)? = nil
    ) throws -> DirectorySyncResult {
        try Task.checkCancellation()
        // An explicitly selected recovery folder must never become either sync root.
        guard ![left, right].contains(where: {
            $0.resolvingSymlinksInPath().pathComponents.contains(where: Self.isReserved)
        }) else { throw SyncFailure.unsafeRoots }
        let leftScan = scan(left, recursive: recursive, maximumEntries: maximumEntries)
        try Task.checkCancellation()
        let rightScan = scan(right, recursive: recursive, maximumEntries: maximumEntries)
        try Task.checkCancellation()
        if let maximumEntries, leftScan.exceededLimit || rightScan.exceededLimit {
            throw DirectorySyncError.tooManyEntries(limit: maximumEntries)
        }
        let allNames = Set(leftScan.entries.keys).union(rightScan.entries.keys).sorted()
        let includedNames = filteredNames(allNames, pattern: includePattern)
        var comparisons: [SyncComparison] = []
        comparisons.reserveCapacity(stop == nil ? includedNames.count : 0)
        var stoppedEarly = false

        for name in includedNames {
            try Task.checkCancellation()
            let leftEntry = leftScan.entries[name]
            let rightEntry = rightScan.entries[name]
            let isDirectory = leftEntry?.isDirectory ?? rightEntry?.isDirectory ?? false
            let comparison = try classify(
                name: name,
                left: leftEntry,
                right: rightEntry,
                isDirectory: isDirectory,
                dateTolerance: dateTolerance,
                compareContents: compareContents
            )
            comparisons.append(comparison)
            if stop?(comparison) == true {
                stoppedEarly = true
                break
            }
        }

        try Task.checkCancellation()
        return DirectorySyncResult(
            comparisons: comparisons,
            inaccessiblePaths: (leftScan.inaccessible + rightScan.inaccessible).sorted(),
            stoppedEarly: stoppedEarly
        )
    }

    /// Creates directional actions. Directory actions only create the directory node;
    /// descendant files remain separately selectable actions.
    public func plan(
        comparisons: [SyncComparison],
        leftRoot: URL,
        rightRoot: URL,
        direction: SyncDirection
    ) -> SyncPlan {
        var actions: [SyncAction] = []
        actions.reserveCapacity(comparisons.count)

        for comparison in comparisons {
            guard let kind = actionKind(for: comparison, direction: direction) else {
                continue
            }
            guard let source = sourceURL(for: kind, comparison: comparison) else {
                continue
            }
            let destinationRoot = destinationRoot(for: kind, leftRoot: leftRoot, rightRoot: rightRoot)
            let destination = destinationRoot.appendingPathComponent(
                comparison.relativePath,
                isDirectory: comparison.isDirectory
            )
            let overwrites = destinationExistsAtComparison(for: kind, comparison: comparison)
            let enabled = comparison.selected && comparison.difference != .typeMismatch
            actions.append(
                SyncAction(
                    relativePath: comparison.relativePath,
                    kind: kind,
                    source: source,
                    destination: destination,
                    overwritesExisting: overwrites,
                    enabled: enabled
                )
            )
        }

        return SyncPlan(comparisons: comparisons, actions: actions)
    }

    /// Executes enabled actions, replacing only destinations known to exist when the plan was made.
    public func execute(
        _ plan: SyncPlan,
        using operations: any FileOperations = LocalFileOperations(),
        progress: @escaping @Sendable (FileOperationProgress) -> Void = { _ in }
    ) async -> SyncExecutionReport {
        var outcomes: [SyncItemOutcome] = []
        var wasCancelled = false

        for action in plan.actions where action.enabled {
            if Task.isCancelled {
                wasCancelled = true
                break
            }

            do {
                try FileManager.default.createDirectory(
                    at: action.destination.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
            } catch {
                outcomes.append(
                    SyncItemOutcome(relativePath: action.relativePath, outcome: .failed(error.localizedDescription))
                )
                continue
            }

            if action.kind == .createDirectoryLeftToRight || action.kind == .createDirectoryRightToLeft {
                do {
                    try FileManager.default.createDirectory(at: action.destination, withIntermediateDirectories: true)
                    outcomes.append(SyncItemOutcome(relativePath: action.relativePath, outcome: .completed))
                } catch {
                    outcomes.append(
                        SyncItemOutcome(relativePath: action.relativePath, outcome: .failed(error.localizedDescription))
                    )
                }
                continue
            }

            let report = await operations.perform(
                .copy(sources: [action.source], destinationDirectory: action.destination.deletingLastPathComponent()),
                resolveConflict: { _ in action.overwritesExisting ? .replace : .skip },
                progress: progress
            )
            let outcome = report.items.first?.outcome ?? (report.wasCancelled ? .cancelled : .failed("No copy result"))
            outcomes.append(SyncItemOutcome(relativePath: action.relativePath, outcome: outcome))
            wasCancelled = wasCancelled || report.wasCancelled
            if report.wasCancelled {
                break
            }
        }

        return SyncExecutionReport(outcomes: outcomes, wasCancelled: wasCancelled)
    }

    private func classify(
        name: String,
        left: ScannedEntry?,
        right: ScannedEntry?,
        isDirectory: Bool,
        dateTolerance: TimeInterval,
        compareContents: Bool
    ) throws -> SyncComparison {
        let difference: SyncDifference
        if left == nil {
            difference = .rightOnly
        } else if right == nil {
            difference = .leftOnly
        } else if left!.isDirectory != right!.isDirectory {
            difference = .typeMismatch
        } else if left!.isDirectory {
            difference = .identical
        } else {
            let contentMatches: Bool
            if compareContents && left!.size == right!.size {
                contentMatches = try FileComparison.binary(left!.url, right!.url).identical
            } else {
                contentMatches = left!.size == right!.size
            }
            if contentMatches {
                difference = dateDifference(left!.modifiedAt, right!.modifiedAt, tolerance: dateTolerance) ?? .identical
            } else if let newer = dateDifference(left!.modifiedAt, right!.modifiedAt, tolerance: dateTolerance) {
                difference = newer
            } else {
                difference = .different(reason: left!.size == right!.size ? .content : .size)
            }
        }

        return SyncComparison(
            relativePath: name,
            difference: difference,
            leftURL: left?.url,
            rightURL: right?.url,
            isDirectory: isDirectory
        )
    }

    private func dateDifference(_ left: Date?, _ right: Date?, tolerance: TimeInterval) -> SyncDifference? {
        guard let left, let right, abs(left.timeIntervalSince(right)) > tolerance else {
            return nil
        }
        return left > right ? .newerLeft : .newerRight
    }

    private func filteredNames(_ names: [String], pattern: String?) -> [String] {
        guard let pattern, !pattern.isEmpty else {
            return names
        }
        let matcher = FileNamePattern.Matcher(patterns: pattern)
        let matching = Set(names.filter { name in
            matcher.matches(URL(fileURLWithPath: name).lastPathComponent)
        })
        var included = matching
        for match in matching {
            let components = match.split(separator: "/").map(String.init)
            var parentComponents = Array(components.dropLast())
            while !parentComponents.isEmpty {
                included.insert(parentComponents.joined(separator: "/"))
                parentComponents.removeLast()
            }
        }
        return included.sorted()
    }

    private func actionKind(for comparison: SyncComparison, direction: SyncDirection) -> SyncActionKind? {
        guard comparison.difference != .identical else {
            return nil
        }

        switch (direction, comparison.difference) {
        case (.leftToRight, .leftOnly), (.leftToRight, .newerLeft), (.leftToRight, .different), (.leftToRight, .typeMismatch):
            return comparison.isDirectory ? .createDirectoryLeftToRight : .copyLeftToRight
        case (.rightToLeft, .rightOnly), (.rightToLeft, .newerRight), (.rightToLeft, .different), (.rightToLeft, .typeMismatch):
            return comparison.isDirectory ? .createDirectoryRightToLeft : .copyRightToLeft
        case (.both, .leftOnly), (.both, .newerLeft):
            return comparison.isDirectory ? .createDirectoryLeftToRight : .copyLeftToRight
        case (.both, .rightOnly), (.both, .newerRight):
            return comparison.isDirectory ? .createDirectoryRightToLeft : .copyRightToLeft
        default:
            return nil
        }
    }

    private func sourceURL(for kind: SyncActionKind, comparison: SyncComparison) -> URL? {
        switch kind {
        case .copyLeftToRight, .createDirectoryLeftToRight:
            return comparison.leftURL
        case .copyRightToLeft, .createDirectoryRightToLeft:
            return comparison.rightURL
        }
    }

    private func destinationRoot(for kind: SyncActionKind, leftRoot: URL, rightRoot: URL) -> URL {
        switch kind {
        case .copyLeftToRight, .createDirectoryLeftToRight:
            return rightRoot
        case .copyRightToLeft, .createDirectoryRightToLeft:
            return leftRoot
        }
    }

    private func destinationExistsAtComparison(for kind: SyncActionKind, comparison: SyncComparison) -> Bool {
        switch kind {
        case .copyLeftToRight, .createDirectoryLeftToRight:
            return comparison.rightURL != nil
        case .copyRightToLeft, .createDirectoryRightToLeft:
            return comparison.leftURL != nil
        }
    }

    private func scan(_ root: URL, recursive: Bool, maximumEntries: Int? = nil) -> ScanResult {
        var entries: [String: ScannedEntry] = [:]
        var inaccessible: [String] = []
        var exceededLimit = false

        func visit(_ directory: URL, relativePath: String) {
            guard !Task.isCancelled, !exceededLimit else {
                return
            }
            let children: [URL]
            do {
                children = try FileManager.default.contentsOfDirectory(
                    at: directory,
                    includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
                    options: []
                )
            } catch {
                inaccessible.append(relativePath.isEmpty ? directory.path : relativePath)
                return
            }

            for child in children {
                if Task.isCancelled || exceededLimit {
                    return
                }
                // Match profile previews, including recovery data left by interrupted runs.
                if Self.isReserved(child.lastPathComponent) { continue }
                if let maximumEntries, entries.count >= maximumEntries {
                    exceededLimit = true
                    return
                }
                var info = stat()
                guard lstat(child.path, &info) == 0 else {
                    inaccessible.append(relativePath.isEmpty ? child.path : relativePath + "/" + child.lastPathComponent)
                    continue
                }
                guard (info.st_mode & S_IFMT) != S_IFLNK else {
                    continue
                }
                let values: URLResourceValues
                do {
                    values = try child.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
                } catch {
                    inaccessible.append(relativePath.isEmpty ? child.path : relativePath + "/" + child.lastPathComponent)
                    continue
                }
                let name = relativePath.isEmpty ? child.lastPathComponent : relativePath + "/" + child.lastPathComponent
                let isDirectory = values.isDirectory ?? false
                entries[name] = ScannedEntry(
                    url: child,
                    size: UInt64(max(0, values.fileSize ?? 0)),
                    modifiedAt: values.contentModificationDate,
                    isDirectory: isDirectory
                )
                if recursive && isDirectory {
                    visit(child, relativePath: name)
                }
            }
        }

        var resolvedPath = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard realpath(root.path, &resolvedPath) != nil else {
            inaccessible.append(root.path)
            return ScanResult(entries: entries, inaccessible: inaccessible)
        }
        let resolvedRoot = URL(fileURLWithPath: String(cString: resolvedPath), isDirectory: true)
        var rootInfo = stat()
        guard lstat(resolvedRoot.path, &rootInfo) == 0 else {
            inaccessible.append(root.path)
            return ScanResult(entries: entries, inaccessible: inaccessible)
        }
        guard (rootInfo.st_mode & S_IFMT) == S_IFDIR else {
            inaccessible.append(root.path)
            return ScanResult(entries: entries, inaccessible: inaccessible)
        }
        visit(resolvedRoot, relativePath: "")
        return ScanResult(entries: entries, inaccessible: inaccessible, exceededLimit: exceededLimit)
    }
}

private struct ScannedEntry {
    let url: URL
    let size: UInt64
    let modifiedAt: Date?
    let isDirectory: Bool
}

private struct ScanResult {
    let entries: [String: ScannedEntry]
    let inaccessible: [String]
    var exceededLimit = false
}
