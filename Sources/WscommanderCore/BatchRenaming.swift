import Darwin
import Foundation

public enum BatchRenameTextTransform: String, CaseIterable, Equatable, Sendable {
    case keep
    case uppercase
    case lowercase

    fileprivate func apply(to value: String) -> String {
        switch self {
        case .keep: return value
        case .uppercase: return value.uppercased()
        case .lowercase: return value.lowercased()
        }
    }
}

public struct BatchRenameCounter: Equatable, Sendable {
    public let start: Int64
    public let step: Int64
    public let zeroPaddingWidth: Int

    public init(start: Int64 = 1, step: Int64 = 1, zeroPaddingWidth: Int = 0) {
        self.start = start
        self.step = step
        self.zeroPaddingWidth = zeroPaddingWidth
    }
}

public struct BatchRenameRules: Equatable, Sendable {
    public let find: String
    public let replace: String
    public let prefix: String
    public let suffix: String
    public let basenameTransform: BatchRenameTextTransform
    public let extensionTransform: BatchRenameTextTransform
    public let counter: BatchRenameCounter?

    public init(
        find: String = "",
        replace: String = "",
        prefix: String = "",
        suffix: String = "",
        basenameTransform: BatchRenameTextTransform = .keep,
        extensionTransform: BatchRenameTextTransform = .keep,
        counter: BatchRenameCounter? = nil
    ) {
        self.find = find
        self.replace = replace
        self.prefix = prefix
        self.suffix = suffix
        self.basenameTransform = basenameTransform
        self.extensionTransform = extensionTransform
        self.counter = counter
    }
}

public struct BatchRenamePair: Equatable, Sendable {
    public let source: URL
    public let destination: URL
    public let newName: String
    public var oldName: String { source.lastPathComponent }

    public init(source: URL, destination: URL) {
        self.source = source.standardizedFileURL
        self.destination = destination
        self.newName = destination.lastPathComponent
    }

    public init(source: URL, newName: String) {
        let standardizedSource = source.standardizedFileURL
        self.source = standardizedSource
        self.destination = standardizedSource.deletingLastPathComponent().appendingPathComponent(newName, isDirectory: false)
        self.newName = newName
    }
}

public enum BatchRenameIssueKind: String, Equatable, Sendable {
    case emptySelection
    case invalidRules
    case invalidName
    case duplicateSource
    case duplicateTarget
    case existingDestination
    case missingSource
    case unreadableDirectory
    case differentDirectory
}

public struct BatchRenameIssue: Equatable, Hashable, Sendable {
    public let kind: BatchRenameIssueKind
    public let pairIndices: [Int]
    public let message: String

    public init(kind: BatchRenameIssueKind, pairIndices: [Int], message: String) {
        self.kind = kind
        self.pairIndices = pairIndices
        self.message = message
    }
}

public struct BatchRenamePlan: Equatable, Sendable {
    public let pairs: [BatchRenamePair]
    public let issues: [BatchRenameIssue]

    public init(pairs: [BatchRenamePair], issues: [BatchRenameIssue] = []) {
        self.pairs = pairs
        self.issues = issues
    }
}

public enum BatchRenamePlanner {
    private static let maximumCounterWidth = 64

    /// Builds the preview in selection order without reading or mutating the filesystem.
    /// Literal replacement applies to the basename, then prefix/suffix and basename case;
    /// the counter is appended before the separately transformed extension.
    public static func makePlan(selection: [URL], rules: BatchRenameRules) -> BatchRenamePlan {
        guard !selection.isEmpty else {
            return BatchRenamePlan(pairs: [], issues: [BatchRenameIssue(kind: .emptySelection, pairIndices: [], message: "Select one or more items to rename.")])
        }

        var issues: [BatchRenameIssue] = []
        if let counter = rules.counter, !(0...maximumCounterWidth).contains(counter.zeroPaddingWidth) {
            issues.append(BatchRenameIssue(kind: .invalidRules, pairIndices: Array(selection.indices), message: "Counter padding width must be between 0 and \(maximumCounterWidth)."))
        }
        let paddingWidth = rules.counter.map { (0...maximumCounterWidth).contains($0.zeroPaddingWidth) ? $0.zeroPaddingWidth : 0 } ?? 0
        var counterValues: [String?] = Array(repeating: nil, count: selection.count)
        if let counter = rules.counter {
            for index in selection.indices {
                let offset = Int64(index)
                let (increment, multiplyOverflow) = counter.step.multipliedReportingOverflow(by: offset)
                let (value, addOverflow) = counter.start.addingReportingOverflow(increment)
                if multiplyOverflow || addOverflow {
                    issues.append(BatchRenameIssue(kind: .invalidRules, pairIndices: [index], message: "The selected counter range exceeds the supported integer range."))
                    continue
                }
                counterValues[index] = padded(value, width: paddingWidth)
            }
        }

        var pairs: [BatchRenamePair] = []
        pairs.reserveCapacity(selection.count)
        for (index, source) in selection.enumerated() {
            let name = source.lastPathComponent
            let (base, fileExtension, hasExtension) = split(name)
            var transformedBase = base
            if !rules.find.isEmpty {
                transformedBase = transformedBase.replacingOccurrences(of: rules.find, with: rules.replace, options: [], range: nil)
            }
            transformedBase = rules.basenameTransform.apply(to: rules.prefix + transformedBase + rules.suffix)
            if let counterValue = counterValues[index] { transformedBase += counterValue }
            let transformedExtension = rules.extensionTransform.apply(to: fileExtension)
            let newName = hasExtension ? transformedBase + "." + transformedExtension : transformedBase
            if !isValidName(newName) {
                issues.append(BatchRenameIssue(kind: .invalidName, pairIndices: [index], message: "‘\(newName)’ is not a valid single filename component."))
            }
            pairs.append(BatchRenamePair(source: source, newName: newName))
        }
        return BatchRenamePlan(pairs: pairs, issues: issues)
    }

    private static func split(_ name: String) -> (basename: String, fileExtension: String, hasExtension: Bool) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, "", false) }
        let extensionStart = name.index(after: dot)
        return (String(name[..<dot]), String(name[extensionStart...]), true)
    }

    fileprivate static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." &&
        !name.contains("/") && !name.contains(":") && !name.contains("\0")
    }

    private static func padded(_ value: Int64, width: Int) -> String {
        let text = String(value)
        let sign = text.first == "-" ? "-" : ""
        let digits = sign.isEmpty ? text : String(text.dropFirst())
        let zeroCount = max(0, width - sign.count - digits.count)
        return sign + String(repeating: "0", count: zeroCount) + digits
    }
}

public struct BatchRenameIdentity: Hashable, Sendable {
    public let device: UInt64
    public let inode: UInt64

    public init(device: UInt64, inode: UInt64) {
        self.device = device
        self.inode = inode
    }
}

public protocol BatchRenameFileSystem: Sendable {
    func listEntries(in directory: URL) throws -> [URL]
    func identity(of url: URL) throws -> BatchRenameIdentity
    func isCaseSensitive(at directory: URL) -> Bool
    func renameExclusively(_ source: URL, to destination: URL) throws
}

public struct LocalBatchRenameFileSystem: BatchRenameFileSystem {
    public init() {}

    public func listEntries(in directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [])
    }

    public func identity(of url: URL) throws -> BatchRenameIdentity {
        var info = stat()
        let result = url.withUnsafeFileSystemRepresentation { path in path.map { Darwin.lstat($0, &info) } ?? -1 }
        guard result == 0 else { throw BatchRenameFileSystemError(code: errno, path: url.path) }
        return BatchRenameIdentity(device: UInt64(info.st_dev), inode: UInt64(info.st_ino))
    }

    public func isCaseSensitive(at directory: URL) -> Bool {
        let path = directory.resolvingSymlinksInPath().standardizedFileURL
        let value = path.withUnsafeFileSystemRepresentation { representation in
            representation.map { Darwin.pathconf($0, _PC_CASE_SENSITIVE) } ?? -1
        }
        return value > 0
    }

    public func renameExclusively(_ source: URL, to destination: URL) throws {
        let result = source.withUnsafeFileSystemRepresentation { sourcePath -> Int32 in
            guard let sourcePath else { return -1 }
            return destination.withUnsafeFileSystemRepresentation { destinationPath in
                guard let destinationPath else { return -1 }
                return Darwin.renamex_np(sourcePath, destinationPath, UInt32(RENAME_EXCL))
            }
        }
        guard result == 0 else { throw BatchRenameFileSystemError(code: errno, path: destination.path) }
    }
}

public enum BatchRenamePhase: String, Sendable {
    case validating
    case staging
    case committing
    case rollingBack
}

public struct BatchRenameProgress: Sendable {
    public let phase: BatchRenamePhase
    public let completedItems: Int
    public let totalItems: Int
    public let currentURL: URL?

    public init(phase: BatchRenamePhase, completedItems: Int, totalItems: Int, currentURL: URL?) {
        self.phase = phase
        self.completedItems = completedItems
        self.totalItems = totalItems
        self.currentURL = currentURL
    }
}
public struct BatchRenameReport: Sendable, Equatable {
    public let items: [FileOperationItemResult]
    public let validationIssues: [BatchRenameIssue]
    public let wasCancelled: Bool

    public init(items: [FileOperationItemResult], validationIssues: [BatchRenameIssue], wasCancelled: Bool) {
        self.items = items
        self.validationIssues = validationIssues
        self.wasCancelled = wasCancelled
    }
}

public struct BatchRenameExecutor: Sendable {
    private let fileSystem: any BatchRenameFileSystem

    public init(fileSystem: any BatchRenameFileSystem = LocalBatchRenameFileSystem()) {
        self.fileSystem = fileSystem
    }

    public func validate(_ plan: BatchRenamePlan) -> [BatchRenameIssue] {
        var issues = plan.issues
        guard !plan.pairs.isEmpty else {
            if issues.isEmpty { issues.append(BatchRenameIssue(kind: .emptySelection, pairIndices: [], message: "There are no rename pairs to apply.")) }
            return issues
        }

        let sourceURLs = plan.pairs.map(\.source)
        for i in sourceURLs.indices {
            if sourceURLs[..<i].contains(sourceURLs[i]) {
                issues.append(BatchRenameIssue(kind: .duplicateSource, pairIndices: [i], message: "The same source item appears more than once in the selection."))
            }
        }
        for (index, pair) in plan.pairs.enumerated() where !BatchRenamePlanner.isValidName(pair.newName) {
            issues.append(BatchRenameIssue(kind: .invalidName, pairIndices: [index], message: "‘\(pair.newName)’ is not a valid single filename component."))
        }

        let parent = plan.pairs[0].source.deletingLastPathComponent().standardizedFileURL
        if plan.pairs.contains(where: { $0.source.deletingLastPathComponent().standardizedFileURL != parent || $0.destination.deletingLastPathComponent().standardizedFileURL != parent }) {
            issues.append(BatchRenameIssue(kind: .differentDirectory, pairIndices: Array(plan.pairs.indices), message: "All selected items and targets must be in the same directory."))
            return uniqueIssues(issues)
        }

        let caseSensitive = fileSystem.isCaseSensitive(at: parent)
        for i in plan.pairs.indices {
            let name = plan.pairs[i].newName
            let duplicates = plan.pairs.indices.filter { $0 < i && namesEqual(name, plan.pairs[$0].newName, caseSensitive: caseSensitive) }
            if !duplicates.isEmpty {
                issues.append(BatchRenameIssue(kind: .duplicateTarget, pairIndices: duplicates + [i], message: "Two selected items would have the same target name on this volume."))
            }
        }

        let entries: [URL]
        do { entries = try fileSystem.listEntries(in: parent) }
        catch {
            issues.append(BatchRenameIssue(kind: .unreadableDirectory, pairIndices: Array(plan.pairs.indices), message: "Could not inspect the target directory: \(error.localizedDescription)"))
            return uniqueIssues(issues)
        }

        for (index, pair) in plan.pairs.enumerated() {
            do { _ = try fileSystem.identity(of: pair.source) }
            catch {
                issues.append(BatchRenameIssue(kind: .missingSource, pairIndices: [index], message: "The selected source is unavailable: \(error.localizedDescription)"))
            }
        }

        for (index, pair) in plan.pairs.enumerated() {
            for entry in entries where namesEqual(entry.lastPathComponent, pair.newName, caseSensitive: caseSensitive) {
                let selectedEntry = plan.pairs.contains { selected in
                    selected.source.deletingLastPathComponent().standardizedFileURL == parent &&
                    namesEqual(entry.lastPathComponent, selected.source.lastPathComponent, caseSensitive: caseSensitive)
                }
                if !selectedEntry {
                    issues.append(BatchRenameIssue(kind: .existingDestination, pairIndices: [index], message: "A target named ‘\(pair.newName)’ already exists outside the selection."))
                    break
                }
            }
        }
        return uniqueIssues(issues)
    }

    public func execute(
        _ plan: BatchRenamePlan,
        progress: @escaping @Sendable (BatchRenameProgress) -> Void = { _ in }
    ) -> BatchRenameReport {
        let total = plan.pairs.count
        progress(BatchRenameProgress(phase: .validating, completedItems: 0, totalItems: total, currentURL: nil))
        if Task.isCancelled { return cancelledReport(plan) }
        let issues = validate(plan)
        if Task.isCancelled { return cancelledReport(plan) }
        guard issues.isEmpty else {
            return BatchRenameReport(
                items: plan.pairs.map { FileOperationItemResult(source: $0.source, destination: $0.destination, outcome: .failed("Validation failed; no items were changed.")) },
                validationIssues: issues,
                wasCancelled: false
            )
        }

        let changedIndices = plan.pairs.indices.filter { plan.pairs[$0].source.path != plan.pairs[$0].destination.path }
        guard !changedIndices.isEmpty else {
            return BatchRenameReport(items: plan.pairs.map { FileOperationItemResult(source: $0.source, destination: $0.destination, outcome: .completed) }, validationIssues: [], wasCancelled: false)
        }

        var stagingURLs: [Int: URL] = [:]
        var stagedIndices: [Int] = []
        var committedIndices: [Int] = []
        var failedIndex: Int?
        var activeIndex: Int?
        var failure: Error = BatchRenameFileSystemError(code: EIO, path: plan.pairs[changedIndices[0]].source.path)
        var failurePhase: BatchRenamePhase = .staging

        do {
            failurePhase = .staging
            for (completed, index) in changedIndices.enumerated() {
                activeIndex = index
                try Task.checkCancellation()
                progress(BatchRenameProgress(phase: .staging, completedItems: completed, totalItems: changedIndices.count, currentURL: plan.pairs[index].source))
                try Task.checkCancellation()
                let pair = plan.pairs[index]
                let identity = try fileSystem.identity(of: pair.source)
                let temporary = pair.source.deletingLastPathComponent().appendingPathComponent(".wscommander-batch-rename-\(UUID().uuidString)-\(index)")
                try Task.checkCancellation()
                try fileSystem.renameExclusively(pair.source, to: temporary)
                stagingURLs[index] = temporary
                stagedIndices.append(index)
                guard try fileSystem.identity(of: temporary) == identity else {
                    throw BatchRenameSourceChanged(url: pair.source)
                }
                activeIndex = nil
            }
            failurePhase = .committing
            for (completed, index) in changedIndices.enumerated() {
                try Task.checkCancellation()
                activeIndex = index
                progress(BatchRenameProgress(phase: .committing, completedItems: completed, totalItems: changedIndices.count, currentURL: plan.pairs[index].destination))
                try Task.checkCancellation()
                guard let temporary = stagingURLs[index] else { throw BatchRenameInternalError.missingStagingURL }
                try Task.checkCancellation()
                try fileSystem.renameExclusively(temporary, to: plan.pairs[index].destination)
                stagingURLs[index] = nil
                committedIndices.append(index)
                activeIndex = nil
            }
            progress(BatchRenameProgress(phase: .committing, completedItems: changedIndices.count, totalItems: changedIndices.count, currentURL: nil))
            return BatchRenameReport(items: plan.pairs.map { FileOperationItemResult(source: $0.source, destination: $0.destination, outcome: .completed) }, validationIssues: [], wasCancelled: false)
        } catch {
            failure = error
            failedIndex = activeIndex
        }

        let wasCancelled = failure is CancellationError || Task.isCancelled
        progress(BatchRenameProgress(phase: .rollingBack, completedItems: 0, totalItems: changedIndices.count, currentURL: nil))
        var partialLocations: [Int: URL] = [:]
        for index in committedIndices.reversed() {
            let temporary = stagingURLs[index] ?? stagingURL(for: plan.pairs[index], index: index)
            do {
                try fileSystem.renameExclusively(plan.pairs[index].destination, to: temporary)
                stagingURLs[index] = temporary
            } catch {
                partialLocations[index] = plan.pairs[index].destination
            }
        }
        for index in stagedIndices.reversed() {
            guard partialLocations[index] == nil, let temporary = stagingURLs[index] else { continue }
            do {
                try fileSystem.renameExclusively(temporary, to: plan.pairs[index].source)
                stagingURLs[index] = nil
            } catch {
                partialLocations[index] = temporary
            }
        }

        let results = plan.pairs.enumerated().map { index, pair -> FileOperationItemResult in
            if plan.pairs[index].source.path == plan.pairs[index].destination.path {
                return FileOperationItemResult(source: pair.source, destination: pair.destination, outcome: .completed)
            }
            if let location = partialLocations[index] {
                return FileOperationItemResult(source: pair.source, destination: location, outcome: .partialOutput(location, "Batch rename \(wasCancelled ? "was cancelled" : "failed") and rollback could not restore the original name (\(failure.localizedDescription))."))
            }
            if wasCancelled {
                return FileOperationItemResult(source: pair.source, destination: pair.destination, outcome: .cancelled)
            }
            let detail = index == failedIndex ? failure.localizedDescription : "Batch rename was stopped during \(failurePhase.rawValue); the original name was restored or left unchanged."
            return FileOperationItemResult(source: pair.source, destination: pair.destination, outcome: .failed(detail))
        }
        return BatchRenameReport(items: results, validationIssues: [], wasCancelled: wasCancelled)
    }

    private func cancelledReport(_ plan: BatchRenamePlan) -> BatchRenameReport {
        BatchRenameReport(
            items: plan.pairs.map { FileOperationItemResult(source: $0.source, destination: $0.destination, outcome: .cancelled) },
            validationIssues: [],
            wasCancelled: true
        )
    }

    private func stagingURL(for pair: BatchRenamePair, index: Int) -> URL {
        pair.source.deletingLastPathComponent().appendingPathComponent(".wscommander-batch-rollback-\(UUID().uuidString)-\(index)")
    }

    private func namesEqual(_ lhs: String, _ rhs: String, caseSensitive: Bool) -> Bool {
        if caseSensitive { return lhs.utf8.elementsEqual(rhs.utf8) }
        return lhs.compare(rhs, options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX")) == .orderedSame
    }

    private func uniqueIssues(_ issues: [BatchRenameIssue]) -> [BatchRenameIssue] {
        var seen = Set<BatchRenameIssue>()
        return issues.filter { seen.insert($0).inserted }
    }
}

private struct BatchRenameFileSystemError: LocalizedError {
    let code: Int32
    let path: String
    var errorDescription: String? { "\(String(cString: strerror(code))) (\(path))" }
}

private struct BatchRenameSourceChanged: LocalizedError {
    let url: URL
    var errorDescription: String? { "The selected source changed during batch rename: \(url.path)" }
}

private enum BatchRenameInternalError: Error {
    case missingStagingURL
}
