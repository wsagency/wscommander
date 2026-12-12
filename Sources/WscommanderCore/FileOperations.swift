import Darwin
import Foundation

private actor ConflictResolutionGate {
    private var occupied = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func resolve(_ conflict: FileConflict,
                 using handler: @Sendable (FileConflict) async -> ConflictResolution) async -> ConflictResolution {
        await acquire()
        let resolution = await handler(conflict)
        release()
        return resolution
    }

    private func acquire() async {
        if !occupied {
            occupied = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty {
            occupied = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}

private final class CopyFileProgressContext: @unchecked Sendable {
    private let lock = NSLock()
    private let isCancelled: @Sendable () -> Bool
    private let progress: @Sendable (Int64) -> Void
    private var reportedBytes: Int64 = 0

    init(isCancelled: @escaping @Sendable () -> Bool,
         progress: @escaping @Sendable (Int64) -> Void) {
        self.isCancelled = isCancelled
        self.progress = progress
    }

    func shouldCancel() -> Bool { isCancelled() }

    var bytesReported: Int64 { lock.withLock { reportedBytes } }

    func report(totalBytes: Int64) {
        lock.lock()
        let delta = max(0, totalBytes - reportedBytes)
        reportedBytes = max(reportedBytes, totalBytes)
        lock.unlock()
        if delta > 0 { progress(delta) }
    }
}

private let copyfileProgressCallback: copyfile_callback_t = { what, stage, state, _, _, rawContext in
    guard let rawContext else { return Int32(COPYFILE_CONTINUE) }
    let context = Unmanaged<CopyFileProgressContext>.fromOpaque(rawContext).takeUnretainedValue()
    if context.shouldCancel() { return Int32(COPYFILE_QUIT) }
    guard what == Int32(COPYFILE_COPY_DATA), stage == Int32(COPYFILE_PROGRESS) else {
        return Int32(COPYFILE_CONTINUE)
    }
    var copied: off_t = 0
    guard Darwin.copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied) == 0 else {
        return Int32(COPYFILE_CONTINUE)
    }
    context.report(totalBytes: Int64(copied))
    return Int32(COPYFILE_CONTINUE)
}

public enum UbiquitousTransferPolicy {
    public static func requiresCoordination(isUbiquitous: Bool) -> Bool { isUbiquitous }
}

public protocol FileSystemCapabilities: Sendable {
    func volumeIdentifier(for url: URL) throws -> UInt64
    func cloneFile(from source: URL, to destination: URL) throws -> Bool
    /// Clones the already-open `sourceDescriptor` to `destinationName` inside
    /// `destinationDirectory`, so a source path renamed or replaced after it was
    /// opened is never cloned in its place. `source` and `destination` are for
    /// reporting and for path-based test doubles.
    func cloneFile(sourceDescriptor: Int32, source: URL,
                   destinationDirectory: Int32, destinationName: String, destination: URL) throws -> Bool
    func isCaseSensitive(at url: URL) -> Bool
}

public extension FileSystemCapabilities {
    func isCaseSensitive(at url: URL) -> Bool { true }

    func cloneFile(sourceDescriptor: Int32, source: URL,
                   destinationDirectory: Int32, destinationName: String, destination: URL) throws -> Bool {
        try cloneFile(from: source, to: destination)
    }
}

public struct DarwinFileSystemCapabilities: FileSystemCapabilities {
    public init() {}

    public func volumeIdentifier(for url: URL) throws -> UInt64 {
        let info = try fileStat(url)
        return UInt64(info.st_dev)
    }

    public func isCaseSensitive(at url: URL) -> Bool {
        let parent = url.resolvingSymlinksInPath().standardizedFileURL
        let result = parent.withUnsafeFileSystemRepresentation { path in path.map { Darwin.pathconf($0, _PC_CASE_SENSITIVE) } ?? -1 }
        return result != 0
    }

    public func cloneFile(from source: URL, to destination: URL) throws -> Bool {
        let result = source.withUnsafeFileSystemRepresentation { sourcePath -> Int32 in
            destination.withUnsafeFileSystemRepresentation { destinationPath -> Int32 in
                guard let sourcePath, let destinationPath else { return -1 }
                return Darwin.clonefile(sourcePath, destinationPath, UInt32(CLONE_NOFOLLOW))
            }
        }
        guard result != 0 else { return true }
        let code = errno
        if code == EXDEV || code == ENOTSUP || code == EOPNOTSUPP || code == EINVAL { return false }
        throw CorePOSIXError(code: code, path: source.path)
    }

    public func cloneFile(sourceDescriptor: Int32, source: URL,
                          destinationDirectory: Int32, destinationName: String, destination: URL) throws -> Bool {
        let result = destinationName.withCString {
            Darwin.fclonefileat(sourceDescriptor, destinationDirectory, $0, UInt32(CLONE_NOFOLLOW))
        }
        guard result != 0 else { return true }
        let code = errno
        if code == EXDEV || code == ENOTSUP || code == EOPNOTSUPP || code == EINVAL { return false }
        throw CorePOSIXError(code: code, path: source.path)
    }
}
public protocol TrashCapabilityProviding: Sendable {
    func trashDirectory(for itemURL: URL) throws -> URL
}

public struct SystemTrashCapabilityProvider: TrashCapabilityProviding {
    public init() {}

    public func trashDirectory(for itemURL: URL) throws -> URL {
        try FileManager.default.url(for: .trashDirectory, in: .userDomainMask,
                                    appropriateFor: itemURL, create: false)
    }
}

public struct DeleteSelectionGroups: Sendable, Equatable {
    public let trash: [PaneEntryReference]
    public let immediate: [PaneEntryReference]
    public let immediateVolumeNames: [String]

    public init(trash: [PaneEntryReference], immediate: [PaneEntryReference], immediateVolumeNames: [String]) {
        self.trash = trash
        self.immediate = immediate
        self.immediateVolumeNames = immediateVolumeNames
    }
}

public enum DeleteSelectionGrouping {
    public static func group(_ sources: [PaneEntryReference], using provider: any TrashCapabilityProviding) -> DeleteSelectionGroups {
        var trash: [PaneEntryReference] = []
        var immediate: [PaneEntryReference] = []
        var volumeNames: [String] = []
        for source in sources {
            guard case .local(let url) = source else {
                immediate.append(source)
                continue
            }
            do {
                _ = try provider.trashDirectory(for: url)
                trash.append(source)
            } catch {
                if isTrashUnavailable(error) {
                    immediate.append(source)
                    let volumeName = mountedVolumeName(for: url)
                        ?? url.deletingLastPathComponent().lastPathComponent
                    if !volumeNames.contains(volumeName) { volumeNames.append(volumeName) }
                } else {
                    trash.append(source)
                }
            }
        }
        return DeleteSelectionGroups(trash: trash, immediate: immediate, immediateVolumeNames: volumeNames)
    }
}
private func isTrashUnavailable(_ error: Error) -> Bool {
    let error = error as NSError
    return error.domain == NSCocoaErrorDomain && error.code == NSFeatureUnsupportedError
}

public enum TrashOperationFailure {
    public static func noTrashMessage(for error: Error, itemURL: URL) -> String? {
        guard isTrashUnavailable(error) else { return nil }
        let volumeName = mountedVolumeName(for: itemURL)
            ?? itemURL.deletingLastPathComponent().lastPathComponent
        return String.localizedStringWithFormat(
            String(localized: "The volume “%1$@” doesn't have a Trash. Use Delete Permanently… to delete this item."),
            volumeName
        )
    }
}



public enum FileOperation: Sendable {
    case undo(OperationUndoJournal.Transaction)
    case copy(sources: [URL], destinationDirectory: URL)
    case move(sources: [URL], destinationDirectory: URL)
    case rename(source: URL, destination: URL)
    /// Copies one item to an exact destination path, which may give it a new name.
    case copyItem(source: URL, destination: URL)
    /// Moves one item to an exact destination path, which may give it a new name.
    case moveItem(source: URL, destination: URL)
    case createDirectory(at: URL)
    /// `protecting` is set for automation API requests: each source is checked against those
    /// locations again immediately before it is moved to the Trash.
    case trash(sources: [URL], protecting: ProtectedLocations? = nil)
}

/// A conflict decision. The `…All` cases also apply to every later conflict in
/// the same operation; engines receive only `skip`, `replace`, `keepBoth`, or
/// `cancelRemaining` after `ConflictDecisionMemory` has applied them.
public enum ConflictResolution: Sendable, Equatable {
    case skip
    case replace
    case cancelRemaining
    /// Transfers the source under a unique sibling name such as `name (2).ext`.
    case keepBoth
    case skipAll
    case replaceAll
    /// Replaces only destinations whose modification date is older than the source.
    case replaceAllOlder
    case keepBothAll
}

/// Size and date shown for each side of a conflict.
public struct ConflictItemInfo: Sendable, Equatable {
    public let isDirectory: Bool
    public let size: Int64?
    public let modificationDate: Date?

    public init(isDirectory: Bool, size: Int64?, modificationDate: Date?) {
        self.isDirectory = isDirectory
        self.size = size
        self.modificationDate = modificationDate
    }

    init(_ info: stat) {
        let isDirectory = info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
        self.init(isDirectory: isDirectory,
                  size: isDirectory ? nil : Int64(info.st_size),
                  modificationDate: Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)
                                         + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000))
    }
}

public struct FileConflict: Sendable, Equatable {
    public let source: URL?
    public let destination: URL
    public let sourceInfo: ConflictItemInfo?
    public let destinationInfo: ConflictItemInfo?
    /// False when the operation never replaces this destination: a rename onto a folder.
    public let allowsOverwrite: Bool
    /// This conflict was answered with Replace before, and the destination is no longer what
    /// that answer was given for: another entry has the name, or the entry changed, if only in
    /// its permissions or attributes. It is described here as it is now. No answer remembered
    /// for "all remaining conflicts" applies to it.
    public let isAskedAgain: Bool

    public init(source: URL?, destination: URL,
                sourceInfo: ConflictItemInfo? = nil, destinationInfo: ConflictItemInfo? = nil,
                allowsOverwrite: Bool = true, isAskedAgain: Bool = false) {
        self.source = source
        self.destination = destination
        self.sourceInfo = sourceInfo
        self.destinationInfo = destinationInfo
        self.allowsOverwrite = allowsOverwrite
        self.isAskedAgain = isAskedAgain
    }

    /// A file and a directory share the name; neither may replace the other.
    public var isTypeMismatch: Bool {
        guard let sourceInfo, let destinationInfo else { return false }
        return sourceInfo.isDirectory != destinationInfo.isDirectory
    }

    /// Whether Overwrite is an answer to this conflict.
    public var canOverwrite: Bool { allowsOverwrite && !isTypeMismatch }
}

/// Remembers "apply to all" conflict decisions for the remainder of one operation.
public final class ConflictDecisionMemory: @unchecked Sendable {
    private enum Sticky { case skip, replace, replaceOlder, keepBoth }
    private let lock = NSLock()
    private var sticky: Sticky?

    public init() {}

    /// Returns `skip`, `replace`, `keepBoth`, or `cancelRemaining`, asking only when
    /// no earlier "all" decision covers this conflict. Conflicts that cannot be
    /// overwritten (`isTypeMismatch`: a type clash, or a destination the operation
    /// never replaces) are never covered by a remembered overwrite decision, and an
    /// unknown date never satisfies "overwrite older". With `askingAgain` (a conflict whose
    /// destination changed after it was answered) nothing remembered applies: it is asked.
    public func resolve(
        isTypeMismatch: Bool,
        allowsKeepBoth: Bool,
        sourceInfo: ConflictItemInfo?,
        destinationInfo: ConflictItemInfo?,
        askingAgain: Bool = false,
        ask: () async -> ConflictResolution
    ) async -> ConflictResolution {
        lock.lock()
        let remembered = askingAgain ? nil : sticky
        lock.unlock()
        let older = Self.sourceIsNewer(sourceInfo, destinationInfo)
        switch remembered {
        case .skip?: return .skip
        case .keepBoth? where allowsKeepBoth: return .keepBoth
        case .replace? where !isTypeMismatch: return .replace
        case .replaceOlder? where !isTypeMismatch && older != nil: return older! ? .replace : .skip
        default: break
        }
        let answer = await ask()
        func remember(_ value: Sticky) {
            lock.lock()
            sticky = value
            lock.unlock()
        }
        switch answer {
        case .skipAll:
            remember(.skip)
            return .skip
        case .replaceAll:
            remember(.replace)
            return .replace
        case .replaceAllOlder:
            remember(.replaceOlder)
            return older == true ? .replace : .skip
        case .keepBothAll:
            remember(.keepBoth)
            return .keepBoth
        case .skip, .replace, .keepBoth, .cancelRemaining:
            return answer
        }
    }

    /// Forgets an "apply to all" Overwrite answer, so the next conflict is asked about.
    func forgetOverwrite() {
        lock.lock()
        if sticky == .replace || sticky == .replaceOlder { sticky = nil }
        lock.unlock()
    }

    public func resolve(_ conflict: FileConflict,
                        using handler: (FileConflict) async -> ConflictResolution) async -> ConflictResolution {
        await resolve(isTypeMismatch: !conflict.canOverwrite, allowsKeepBoth: true,
                      sourceInfo: conflict.sourceInfo, destinationInfo: conflict.destinationInfo,
                      askingAgain: conflict.isAskedAgain) {
            await handler(conflict)
        }
    }

    static func sourceIsNewer(_ source: ConflictItemInfo?, _ destination: ConflictItemInfo?) -> Bool? {
        guard let sourceDate = source?.modificationDate, let destinationDate = destination?.modificationDate else { return nil }
        return sourceDate > destinationDate
    }
}

/// Unique "keep both" names: `report.txt` → `report (2).txt`, `Folder` → `Folder (2)`.
public enum ConflictNaming {
    public static func keepBothName(for name: String, isDirectory: Bool, isTaken: (String) -> Bool) -> String {
        let (prefix, suffix) = keepBothParts(for: name, isDirectory: isDirectory)
        var index = 2
        while true {
            let candidate = "\(prefix)\(index)\(suffix)"
            if !isTaken(candidate) { return candidate }
            index += 1
        }
    }

    static func isKeepBothName(_ candidate: String, for name: String, isDirectory: Bool) -> Bool {
        let (prefix, suffix) = keepBothParts(for: name, isDirectory: isDirectory)
        guard candidate.hasPrefix(prefix), candidate.hasSuffix(suffix),
              candidate.count > prefix.count + suffix.count,
              let index = Int(candidate.dropFirst(prefix.count).dropLast(suffix.count)) else { return false }
        return index >= 2
    }

    static func baseName(forKeepBothName candidate: String, isDirectory: Bool) -> String? {
        let suffix = isDirectory ? "" : (candidate as NSString).pathExtension
        let stem = suffix.isEmpty ? candidate : (candidate as NSString).deletingPathExtension
        guard stem.hasSuffix(")"), let separator = stem.range(of: " (", options: .backwards),
              let number = Int(stem[separator.upperBound...].dropLast()), number >= 2 else { return nil }
        let base = stem[..<separator.lowerBound]
        return suffix.isEmpty ? String(base) : "\(base).\(suffix)"
    }

    private static func keepBothParts(for name: String, isDirectory: Bool) -> (prefix: String, suffix: String) {
        let nsName = name as NSString
        let pathExtension = isDirectory ? "" : nsName.pathExtension
        let stem = pathExtension.isEmpty ? name : nsName.deletingPathExtension
        return (stem + " (", pathExtension.isEmpty ? ")" : ")." + pathExtension)
    }
}

public enum FileOperationOutcome: Sendable, Equatable {
    case completed
    case skipped
    case failed(String)
    case cancelled
    case partialOutput(URL?, String)
}

public struct FileOperationItemResult: Sendable, Equatable {
    public let source: URL?
    public let destination: URL?
    public let outcome: FileOperationOutcome
    var undoReceipt: UndoReceipt?
    var restoredStamp: UndoReceipt.Stamp?
    var rollbackChange: UndoReceipt.Change?
    var ancestorChanges: [URL: UndoReceipt.AncestorUpdate] = [:]

    public init(source: URL?, destination: URL?, outcome: FileOperationOutcome) {
        self.source = source
        self.destination = destination
        self.outcome = outcome
    }
}

public struct FileOperationReport: Sendable, Equatable {
    public let items: [FileOperationItemResult]
    public let wasCancelled: Bool

    public init(items: [FileOperationItemResult], wasCancelled: Bool) {
        self.items = items
        self.wasCancelled = wasCancelled
    }
}

public struct FileOperationProgress: Sendable, Equatable {
    public let completedItems: Int
    public let totalItems: Int
    public let currentPath: String?
    public let bytesCopied: Int64
    /// Logical payload size. Nil means the operation cannot give a byte fraction.
    public let totalBytes: Int64?
    /// Payload covered so far, including the current attempt while it is in flight.
    public let completedBytes: Int64

    public init(completedItems: Int, totalItems: Int, currentPath: String?, bytesCopied: Int64,
                totalBytes: Int64? = nil, completedBytes: Int64? = nil) {
        self.completedItems = completedItems
        self.totalItems = totalItems
        self.currentPath = currentPath
        self.bytesCopied = bytesCopied
        self.totalBytes = totalBytes
        self.completedBytes = completedBytes ?? bytesCopied
    }

    /// A byte fraction is available only when every included operation has a byte total.
    public static func aggregate(_ operations: [Self], currentPath: String? = nil) -> Self {
        var totalBytes: Int64? = operations.isEmpty ? nil : 0
        var copied: Int64 = 0, covered: Int64 = 0
        var completedItems = 0, totalItems = 0
        for operation in operations {
            completedItems += operation.completedItems
            totalItems += operation.totalItems
            copied = addingBytes(copied, operation.bytesCopied)
            covered = addingBytes(covered, operation.completedBytes)
            if let subtotal = totalBytes, let size = operation.totalBytes {
                let (sum, overflow) = subtotal.addingReportingOverflow(size)
                totalBytes = overflow ? nil : sum
            } else {
                totalBytes = nil
            }
        }
        return Self(completedItems: completedItems, totalItems: totalItems, currentPath: currentPath,
                    bytesCopied: copied, totalBytes: totalBytes, completedBytes: covered)
    }

    static func addingBytes(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? .max : sum
    }
}

public protocol FileOperations: Sendable {
    func perform(
        _ operation: FileOperation,
        resolveConflict: @escaping @Sendable (FileConflict) async -> ConflictResolution,
        progress: @escaping @Sendable (FileOperationProgress) -> Void
    ) async -> FileOperationReport
}

public struct LocalFileOperations: FileOperations {
    private let capabilities: any FileSystemCapabilities
    private let operationSettings: OperationSettings
    /// Names that a caller's wider batch writes into the destination directory.
    private let batchReservedNames: Set<String>
    /// Set for automation API operations: a source that is about to be renamed, moved away, or
    /// removed is checked against these locations immediately before each of those steps.
    private let protectedLocations: ProtectedLocations?
    /// Set when the sources are in a work folder of an operation (an extraction that is handed
    /// over): only entries the folder records are transferred (`requireStaged`).
    private let stagedSources: StagedEntry.Folder?
    private let conflictResolutionGate = ConflictResolutionGate()

    public init(capabilities: any FileSystemCapabilities = DarwinFileSystemCapabilities()) {
        self.capabilities = capabilities
        operationSettings = .init()
        batchReservedNames = []
        protectedLocations = nil
        stagedSources = nil
    }

    private init(capabilities: any FileSystemCapabilities, settings: OperationSettings, batchReservedNames: Set<String>,
                 protectedLocations: ProtectedLocations?, stagedSources: StagedEntry.Folder? = nil) {
        self.capabilities = capabilities
        operationSettings = settings
        self.batchReservedNames = batchReservedNames
        self.protectedLocations = protectedLocations
        self.stagedSources = stagedSources
    }

    func withSettings(_ settings: OperationSettings) -> LocalFileOperations {
        LocalFileOperations(capabilities: capabilities, settings: settings, batchReservedNames: batchReservedNames,
                            protectedLocations: protectedLocations, stagedSources: stagedSources)
    }

    /// The sources are what `folder`, a work folder of the caller's, records. A source entry
    /// that is not recorded there (something another program put into the folder, or put in
    /// the place of an entry) is not copied, moved, or merged: its item fails and names it.
    /// A file is asked about when it is opened or directly before it is renamed, a folder
    /// that is renamed as a whole directly before that, with everything below it.
    func delivering(from folder: StagedEntry.Folder) -> LocalFileOperations {
        LocalFileOperations(capabilities: capabilities, settings: operationSettings, batchReservedNames: batchReservedNames,
                            protectedLocations: protectedLocations, stagedSources: folder)
    }

    /// Throws unless the source entry `info` describes is one the work folder records.
    private func requireStaged(_ info: stat, at path: @autoclosure () -> String) throws {
        guard let stagedSources, !stagedSources.contents.contains(StagedEntry.Identity(info)) else { return }
        throw Self.stagedEntryKept(at: path())
    }

    /// Before a source is renamed or cloned into the destination as it is: it must be
    /// recorded, and so must everything below it when it is a folder.
    private func requireStagedTree(_ info: stat, at url: @autoclosure () -> URL) throws {
        guard let stagedSources else { return }
        try requireStaged(info, at: url().path)
        if isDirectoryInfo(info) { try stagedSources.requireTree(at: url()) }
    }

    /// The same for the entry `name` in a folder that is held open, as it is now.
    private func requireStagedTree(named name: String, in directory: Int32, at url: @autoclosure () -> URL) throws {
        guard stagedSources != nil else { return }
        var info = stat()
        _ = try statAt(directory, name: name, path: url().path, into: &info)
        try requireStagedTree(info, at: url())
    }

    /// The failure for an entry in a work folder that is not the operation's and was left there.
    static func stagedEntryKept(at path: String) -> Error {
        OperationFailure.stagedFileKept(nil, StagedEntry.kept(at: path))
    }

    /// Keep Both names also avoid `names`, which other items of the caller's batch
    /// write into the same destination directory through separate `perform` calls.
    func reservingNames(_ names: Set<String>) -> LocalFileOperations {
        LocalFileOperations(capabilities: capabilities, settings: operationSettings,
                            batchReservedNames: Set(names.map(foldedName)), protectedLocations: protectedLocations,
                            stagedSources: stagedSources)
    }

    /// Checks every move or rename source against `protectedLocations` again immediately before
    /// it is renamed, moved away, or removed, because a path can come to name a protected folder
    /// while the operation waits for a conflict decision.
    func protecting(_ protectedLocations: ProtectedLocations?) -> LocalFileOperations {
        LocalFileOperations(capabilities: capabilities, settings: operationSettings,
                            batchReservedNames: batchReservedNames, protectedLocations: protectedLocations,
                            stagedSources: stagedSources)
    }

    public func perform(
        _ operation: FileOperation,
        resolveConflict: @escaping @Sendable (FileConflict) async -> ConflictResolution,
        progress: @escaping @Sendable (FileOperationProgress) -> Void
    ) async -> FileOperationReport {
        if case .undo(let transaction) = operation { return transaction.execute(progress: progress) }
        let items = workItems(for: operation)
        var results: [FileOperationItemResult] = []
        results.reserveCapacity(items.count)
        var wasCancelled = false
        let memory = ConflictDecisionMemory()
        // Keep Both names avoid every name this operation itself writes into the destination directory.
        let reservedNames = Set(items.compactMap { $0.kind == .copy || $0.kind == .move ? $0.destination : nil }
            .map { foldedName($0.lastPathComponent) }).union(batchReservedNames)
        let gate = conflictResolutionGate
        let resolveConflict: @Sendable (FileConflict) async -> ConflictResolution = { conflict in
            await gate.resolve(conflict) { await memory.resolve($0, using: resolveConflict) }
        }

        for (index, item) in items.enumerated() {
            if Task.isCancelled {
                wasCancelled = true
                results.append(contentsOf: items[index...].map { FileOperationItemResult(source: $0.source, destination: $0.destination, outcome: .cancelled) })
                break
            }
            let sourcePath = item.source?.path ?? item.destination?.path
            let movesData = item.kind == .copy || item.kind == .move || item.kind == .rename
            let transfer = movesData ? sourcePath.map {
                CopyProgressThrottle(completedItems: index, totalItems: items.count, currentPath: $0,
                                     reportsTotal: items.count == 1 && item.kind != .rename, progress: progress)
            } : nil
            progress(FileOperationProgress(completedItems: index, totalItems: items.count, currentPath: sourcePath, bytesCopied: 0))
            let result = await perform(item, reservedNames: reservedNames, resolveConflict: resolveConflict, transfer: transfer)
            transfer?.settle(result)
            results.append(result)
            if result.outcome == .cancelled {
                wasCancelled = true
                if index + 1 < items.count {
                    results.append(contentsOf: items[(index + 1)...].map { FileOperationItemResult(source: $0.source, destination: $0.destination, outcome: .cancelled) })
                }
                break
            }
            if transfer == nil {
                progress(FileOperationProgress(completedItems: index + 1, totalItems: items.count, currentPath: item.destination?.path, bytesCopied: 0))
            }
        }
        return FileOperationReport(items: results, wasCancelled: wasCancelled || Task.isCancelled)
    }

    private struct WorkItem: Sendable {
        let kind: Kind
        let source: URL?
        let destination: URL?
        var protectedLocations: ProtectedLocations?
    }

    private enum Kind: Sendable {
        case copy
        case move
        case rename
        case createDirectory
        case trash
    }
    private final class CopyCancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        /// The automation API operation this copy belongs to; read here because the copy's
        /// worker threads are not part of the operation's task.
        private let authority = OperationAuthority.current

        /// Before the next file or folder is begun: the one that is being copied may finish
        /// after the operation's permission was turned off, the next one is not started.
        func checkMayBegin() throws {
            try check()
            try authority?.requireFileChanges()
        }

        func cancel() {
            lock.lock()
            cancelled = true
            lock.unlock()
        }

        func check() throws {
            lock.lock()
            let wasCancelled = cancelled
            lock.unlock()
            if wasCancelled || Task.isCancelled { throw CancellationError() }
        }

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }
    }

    private final class CopyContext: @unchecked Sendable {
        let transfer: CopyProgressThrottle?
        let cancellation = CopyCancellation()
        /// Every entry this copy created, as it was created. A copy that is not kept is taken
        /// away entry by entry: what is in its folders and is not on this record stays.
        let contents = StagedEntry.Manifest()
        let undoVersions: UndoReceipt.CopyVersions?
        /// The automation extraction lease, captured before copying on worker threads.
        let extractionLease = ExpansionBudget.extraction

        init(transfer: CopyProgressThrottle?, recordsCopies: Bool = false) {
            self.transfer = transfer
            undoVersions = recordsCopies ? UndoReceipt.CopyVersions() : nil
        }
    }

    /// The entry a copy created under its output name, recorded when it is created: cleanup
    /// removes what has that name only while it is still this entry (`StagedEntry`).
    private final class CreatedOutput: @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: StagedEntry.Identity?
        var identity: StagedEntry.Identity? {
            get { lock.withLock { recorded } }
            set { lock.withLock { recorded = newValue } }
        }
    }
    private final class CopyProgressThrottle: @unchecked Sendable {
        private let completedItems: Int
        private let totalItems: Int
        private let currentPath: String
        private let reportsTotal: Bool
        private let progress: @Sendable (FileOperationProgress) -> Void
        private let lock = NSLock()
        private var lastReportTime = DispatchTime.now().uptimeNanoseconds
        private var lastReportBytes: Int64 = 0
        private var lastReportedCoverage: Int64 = 0
        private var copiedBytes: Int64 = 0
        private var coveredBytes: Int64 = 0
        private var expectedBytes: Int64?

        init(completedItems: Int, totalItems: Int, currentPath: String, reportsTotal: Bool,
             progress: @escaping @Sendable (FileOperationProgress) -> Void) {
            self.completedItems = completedItems
            self.totalItems = totalItems
            self.currentPath = currentPath
            self.reportsTotal = reportsTotal
            self.progress = progress
        }

        func expect(_ size: Int64?) {
            lock.withLock { expectedBytes = size }
        }

        func credit(_ size: Int64?) {
            guard let size else { return }
            lock.withLock { coveredBytes = FileOperationProgress.addingBytes(coveredBytes, size) }
        }

        func report(bytesCopied: Int64) {
            lock.withLock {
                copiedBytes = FileOperationProgress.addingBytes(copiedBytes, bytesCopied)
                coveredBytes = FileOperationProgress.addingBytes(coveredBytes, bytesCopied)
                let now = DispatchTime.now().uptimeNanoseconds
                if copiedBytes - lastReportBytes >= 1024 * 1024 || now - lastReportTime >= 50_000_000 {
                    publish()
                }
            }
        }

        var completedByteCount: Int64 { lock.withLock { coveredBytes } }

        func discard(_ size: Int64) {
            lock.withLock {
                guard size > 0 else { return }
                coveredBytes = max(0, coveredBytes - size)
                publish()
            }
        }

        func restoreCompletedBytes(_ checkpoint: Int64) {
            lock.withLock {
                guard coveredBytes != checkpoint else { return }
                coveredBytes = checkpoint
                publish()
            }
        }

        func flush() {
            lock.withLock {
                if copiedBytes != lastReportBytes || coveredBytes != lastReportedCoverage { publish() }
            }
        }

        func settle(_ result: FileOperationItemResult) {
            lock.withLock {
                let advanced = result.outcome == .cancelled ? 0 : 1
                publish(advanced: advanced, path: result.destination?.path)
            }
        }

        private func publish(advanced: Int = 0, path: String? = nil) {
            lastReportTime = DispatchTime.now().uptimeNanoseconds
            lastReportBytes = copiedBytes
            lastReportedCoverage = coveredBytes
            let total = reportsTotal ? expectedBytes.flatMap { coveredBytes <= $0 ? $0 : nil } : nil
            progress(FileOperationProgress(completedItems: completedItems + advanced, totalItems: totalItems,
                                           currentPath: path ?? currentPath, bytesCopied: copiedBytes,
                                           totalBytes: total, completedBytes: coveredBytes))
        }
    }
    private final class CopyWorkerResults: @unchecked Sendable {
        private let lock = NSLock()
        private var failures: [Int: Error] = [:]
        private var copied: [Int: CopiedEntry] = [:]

        func record(_ error: Error, at index: Int) {
            lock.lock()
            failures[index] = error
            lock.unlock()
        }

        func record(_ entry: CopiedEntry, at index: Int) {
            lock.lock()
            copied[index] = entry
            lock.unlock()
        }

        func entry(at index: Int) -> CopiedEntry? {
            lock.lock()
            defer { lock.unlock() }
            return copied[index]
        }

        func firstFailure() -> Error? {
            lock.lock()
            defer { lock.unlock() }
            return failures.keys.min().flatMap { failures[$0] }
        }

        func failure(at index: Int) -> Error? {
            lock.lock()
            defer { lock.unlock() }
            return failures[index]
        }
    }

    private final class CopyDirectoryWorkQueue: @unchecked Sendable {
        private let lock = NSLock()
        private let items: [(Int, CopyDirectoryItem)]
        private var nextIndex = 0

        init(_ items: [(Int, CopyDirectoryItem)]) { self.items = items }

        func next() -> (Int, CopyDirectoryItem)? {
            lock.lock()
            defer { lock.unlock() }
            guard nextIndex < items.count else { return nil }
            defer { nextIndex += 1 }
            return items[nextIndex]
        }
    }
    private enum DirectoryEntryAlias {
        case sameName
        case caseOnly
    }

    private func workItems(for operation: FileOperation) -> [WorkItem] {
        switch operation {
        case .undo: return [] // Handled as a single transaction before expanding work items.
        case .copy(let sources, let directory):
            return sources.map { WorkItem(kind: .copy, source: $0, destination: directory.appendingPathComponent($0.lastPathComponent)) }
        case .move(let sources, let directory):
            return sources.map { WorkItem(kind: .move, source: $0, destination: directory.appendingPathComponent($0.lastPathComponent)) }
        case .rename(let source, let destination):
            return [WorkItem(kind: .rename, source: source, destination: destination)]
        case .copyItem(let source, let destination):
            return [WorkItem(kind: .copy, source: source, destination: destination)]
        case .moveItem(let source, let destination):
            return [WorkItem(kind: .move, source: source, destination: destination)]
        case .createDirectory(let directory):
            return [WorkItem(kind: .createDirectory, source: nil, destination: directory)]
        case .trash(let sources, let protecting):
            return sources.map { WorkItem(kind: .trash, source: $0, destination: nil, protectedLocations: protecting) }
        }
    }

    private func perform(
        _ item: WorkItem,
        reservedNames: Set<String>,
        resolveConflict: @escaping @Sendable (FileConflict) async -> ConflictResolution,
        transfer: CopyProgressThrottle?,
        askedAgain: Int = 0
    ) async -> FileOperationItemResult {
        // An automation API operation whose permission was turned off does not begin another item.
        if let stopped = OperationAuthority.current.flatMap({ authority -> Error? in
            do { try item.kind == .trash ? authority.requireRemoval() : authority.requireFileChanges(); return nil } catch { return error }
        }) {
            return FileOperationItemResult(source: item.source, destination: item.destination, outcome: .failed(stopped.localizedDescription))
        }
        let request = item
        /// A Replace answer holds for the destination as it was when it was given. When the
        /// name holds something else by the time the replacement is ready (another entry, or
        /// the same one changed, if only in its permissions or attributes, which the change
        /// time cannot tell from rewritten content), the item starts over: the conflict is
        /// asked again about what is there now. A destination that keeps changing fails the item.
        let mayAskAgain = askedAgain < Self.repeatedQuestions
        func askAgain(becauseItChanged: Bool = true) async -> FileOperationItemResult {
            transfer?.restoreCompletedBytes(0)
            return await perform(request, reservedNames: reservedNames, resolveConflict: resolveConflict, transfer: transfer,
                                 askedAgain: askedAgain + (becauseItChanged ? 1 : 0))
        }
        var item = item
        var sourceInfo: stat?
        var replacementDestination: URL?
        /// For overwrites: the destination entry the decision was made about.
        var replacedDestinationInfo: stat?
        var undoReceipt: UndoReceipt?
        func moved(_ source: URL, _ destination: URL, before: UndoReceipt.Source?) -> FileOperationItemResult {
            var result = FileOperationItemResult(source: source, destination: destination, outcome: .completed)
            result.undoReceipt = .capture(item.kind == .rename ? .rename : .move, from: source, to: destination,
                                          expected: sourceInfo.map(StagedEntry.Identity.init), source: before)
            return result
        }
        var isCaseOnlyRename = false
        let interactiveRename = item.kind == .rename ? InteractiveRenameSource.current : nil
        if let source = item.source, let destination = item.destination {
            do {
                let currentSource = try withInteractiveRenameParent(of: source, matching: interactiveRename) {
                    try fileStat(source, in: $0)
                }
                sourceInfo = currentSource
                transfer?.expect(EntryVersion(info: currentSource).transferPayloadSize)
                if source.standardizedFileURL == destination.standardizedFileURL {
                    let outcome: FileOperationOutcome
                    switch item.kind {
                    case .copy: outcome = .failed(String(localized: "Source and destination are the same item.", bundle: .main, comment: "File operation item failure."))
                    default:
                        transfer?.credit(EntryVersion(info: currentSource).transferPayloadSize)
                        outcome = .completed
                    }
                    return FileOperationItemResult(source: source, destination: destination, outcome: outcome)
                }
                if pathExists(destination), let sourceInfo, let alias = try directoryEntryAlias(source, destination, sourceInfo: sourceInfo) {
                    switch (alias, item.kind) {
                    case (.sameName, .copy), (.caseOnly, .copy):
                        return FileOperationItemResult(source: source, destination: destination, outcome: .failed(String(localized: "Source and destination are the same item.", bundle: .main, comment: "File operation item failure.")))
                    case (.sameName, _):
                        transfer?.credit(EntryVersion(info: sourceInfo).transferPayloadSize)
                        return FileOperationItemResult(source: source, destination: destination, outcome: .completed)
                    case (.caseOnly, _):
                        isCaseOnlyRename = true
                    }
                }
                if !isCaseOnlyRename, let sourceInfo, try destinationIsInsideDirectory(source, destination, sourceInfo: sourceInfo) {
                    return FileOperationItemResult(source: source, destination: destination, outcome: .failed(OperationFailure.destinationInsideSource.localizedDescription))
                }
                if isCaseOnlyRename {
                    do {
                        let before = UndoReceipt.Source(source)
                        try protectedLocations?.validate(source)
                        try withMoveParents(of: source, to: destination, rename: interactiveRename) { sourceParent, _ in
                            try renameCaseOnly(source, to: destination, in: sourceParent, interactive: interactiveRename)
                        }
                        transfer?.credit(EntryVersion(info: currentSource).transferPayloadSize)
                        return moved(source, destination, before: before)
                    } catch let failure as PartialCaseRenameFailure {
                        return FileOperationItemResult(source: source, destination: failure.stagingURL, outcome: .partialOutput(failure.stagingURL, failure.localizedDescription))
                    }
                }
            } catch {
                return FileOperationItemResult(source: source, destination: destination, outcome: .failed(error.localizedDescription))
            }
        }
        // A new folder never replaces anything: `mkdir` below reports a taken name.
        if let destination = item.destination, !isCaseOnlyRename, item.kind != .createDirectory,
           let destinationInfo = try? fileStat(destination) {
            let isTransfer = item.kind == .copy || item.kind == .move
            if isTransfer, let source = item.source, let sourceInfo,
               isDirectoryInfo(sourceInfo), isDirectoryInfo(destinationInfo) {
                return await mergeDirectory(source, sourceInfo: sourceInfo, into: destination, isMove: item.kind == .move,
                                            resolveConflict: resolveConflict, transfer: transfer)
            }
            // A rename never replaces or merges a folder: only a file renamed onto a file may overwrite.
            let renamesOntoFolder = item.kind == .rename && isDirectoryInfo(destinationInfo)
            let conflict = FileConflict(source: item.source, destination: destination,
                                        sourceInfo: sourceInfo.map(ConflictItemInfo.init),
                                        destinationInfo: ConflictItemInfo(destinationInfo),
                                        allowsOverwrite: !renamesOntoFolder, isAskedAgain: askedAgain > 0)
            switch await resolveConflict(conflict) {
            case .skip, .skipAll:
                return FileOperationItemResult(source: item.source, destination: destination, outcome: .skipped)
            case .cancelRemaining:
                return FileOperationItemResult(source: item.source, destination: destination, outcome: .cancelled)
            case .keepBoth, .keepBothAll:
                let name = ConflictNaming.keepBothName(
                    for: destination.lastPathComponent, isDirectory: sourceInfo.map(isDirectoryInfo) ?? false
                ) {
                    reservedNames.contains(foldedName($0))
                        || pathExists(destination.deletingLastPathComponent().appendingPathComponent($0))
                }
                item = WorkItem(kind: item.kind, source: item.source,
                                destination: destination.deletingLastPathComponent().appendingPathComponent(name))
            case .replace, .replaceAll, .replaceAllOlder:
                if (isTransfer || item.kind == .rename) && conflict.isTypeMismatch {
                    return FileOperationItemResult(source: item.source, destination: destination,
                                                  outcome: .failed(OperationFailure.typeMismatch.localizedDescription))
                }
                if !conflict.allowsOverwrite {
                    return FileOperationItemResult(source: item.source, destination: destination,
                                                  outcome: .failed(OperationFailure.renameOntoFolder.localizedDescription))
                }
                replacementDestination = destination
                replacedDestinationInfo = destinationInfo
            }
        }

        do {
            try Task.checkCancellation()
            // A conflict sheet can stay open for long: the permission is asked again after it.
            if item.kind != .trash { try OperationAuthority.current?.requireFileChanges() }
            if item.kind == .copy || item.kind == .move, let source = item.source, let destination = item.destination {
                try requireTransferSource(source)
                try requireTransferDestination(destination.deletingLastPathComponent())
            }
            switch item.kind {
            case .copy:
                guard let source = item.source, let destination = item.destination else { throw OperationFailure.invalidRequest }
                let output = replacementDestination == nil ? destination : stagingSibling(for: destination)
                let created = CreatedOutput()
                let streamingBuffer = CopyContext(transfer: transfer, recordsCopies: replacementDestination == nil &&
                                                  UndoReceipt.Identity.parent(of: output) != nil)
                do {
                    let rootInfo = try sourceInfo ?? fileStat(source)
                    let isDirectory = rootInfo.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
                    let sourceIsUbiquitous = isUbiquitousSource(source)
                    var usedDirectoryClone = false
                    var publishedClone: UndoReceipt.Stamp?
                    if isDirectory {
                        let sourceVolume = try capabilities.volumeIdentifier(for: source)
                        let destinationVolume = try capabilities.volumeIdentifier(for: output.deletingLastPathComponent())
                        if sourceVolume == destinationVolume && !sourceIsUbiquitous {
                            try Task.checkCancellation()
                            usedDirectoryClone = operationSettings.cloneEnabled
                                ? try cloneDirectoryRoot(source, expected: rootInfo, to: output, created: created,
                                                         contents: streamingBuffer.contents,
                                                         forUndo: streamingBuffer.undoVersions != nil,
                                                         published: &publishedClone)
                                : false
                        }
                    }
                    if !usedDirectoryClone {
                        _ = try await withTaskCancellationHandler {
                            try copyNodeCoordinated(source, to: output, sourceInfo: rootInfo, isUbiquitous: sourceIsUbiquitous,
                                                    streamingBuffer: streamingBuffer, created: created)
                        } onCancel: {
                            streamingBuffer.cancellation.cancel()
                        }
                    }
                    if replacementDestination == nil, let versions = streamingBuffer.undoVersions,
                       !usedDirectoryClone || publishedClone != nil {
                        undoReceipt = .capture(.copy, from: source, to: output, expected: created.identity,
                                               created: streamingBuffer.contents,
                                               versions: usedDirectoryClone ? nil : versions,
                                               publishedClone: publishedClone)
                    }
                    if !usedDirectoryClone { transfer?.flush() }
                    if operationSettings.verifyCopiesWithChecksum {
                        // A post-clone listing cannot authorize recursive removal
                        // of a visible tree after a mismatch. Preserve it for review.
                        let discardIdentity = usedDirectoryClone && replacementDestination == nil ? nil : created.identity
                        do {
                            guard try copiedContentMatches(source, output) else {
                                transfer?.restoreCompletedBytes(0)
                                return FileOperationItemResult(source: source, destination: destination,
                                                              outcome: .failed(afterDiscarding(output, discardIdentity, streamingBuffer.contents, String(localized: "SHA-256 verification failed; the destination was not accepted.", bundle: .main, comment: "File operation item failure."))))
                            }
                        } catch {
                            transfer?.restoreCompletedBytes(0)
                            return FileOperationItemResult(source: source, destination: destination,
                                                          outcome: .failed(afterDiscarding(output, discardIdentity, streamingBuffer.contents, String(localized: "SHA-256 verification could not complete: \(error.localizedDescription)", bundle: .main, comment: "File operation item failure."))))
                        }
                    }
                    if replacementDestination != nil { try confirmReplacement(of: destination) }
                    if replacementDestination != nil,
                       let backup = try commitReplacement(output, created: created.identity, to: destination, expected: replacedDestinationInfo) {
                        return FileOperationItemResult(
                            source: source,
                            destination: destination,
                            outcome: .partialOutput(backup, String(localized: "Replacement was installed, but the previous destination could not be removed; it remains at \(backup.path).", bundle: .main, comment: "File operation item failure."))
                        )
                    }
                } catch {
                    // A staged replacement that is not put in place is removed, while its name
                    // still holds what this copy created. When it cannot be removed, or is not
                    // that entry any more, the item fails and names it, whatever ended it.
                    let leftover = replacementDestination == nil ? nil : discard(output, created.identity, streamingBuffer.contents)
                    if replacementDestination != nil { transfer?.restoreCompletedBytes(0) }
                    if leftover == nil, let again = askingAgain(after: error, isReplacement: replacementDestination != nil, mayAskAgain: mayAskAgain) {
                        return await askAgain(becauseItChanged: again)
                    }
                    let outcome: FileOperationOutcome
                    if let failure = error as? CopyFailure {
                        outcome = replacementDestination == nil
                            ? .partialOutput(failure.partialDirectory, failure.error.localizedDescription)
                            : replacementFailure(destination, error: failure.error, leftover: leftover)
                    } else {
                        let error = afterRepeatedQuestions(error, askedAgain: askedAgain)
                        outcome = replacementDestination.map { _ in replacementFailure(destination, error: error, leftover: leftover) }
                            ?? partialOrFailure(error, output: destination)
                    }
                    return FileOperationItemResult(source: source, destination: destination, outcome: outcome)
                }
            case .move, .rename:
                guard let source = item.source, let destination = item.destination else { throw OperationFailure.invalidRequest }
                if source.standardizedFileURL == destination.standardizedFileURL {
                    return FileOperationItemResult(source: source, destination: destination, outcome: .completed)
                }
                let sourceVolume = try capabilities.volumeIdentifier(for: source)
                let destinationVolume = try capabilities.volumeIdentifier(for: destination.deletingLastPathComponent())
                let sourceIsUbiquitous = isUbiquitousSource(source)
                if sourceVolume == destinationVolume {
                    try coordinateUbiquitousRead(at: source, isUbiquitous: sourceIsUbiquitous)
                }
                if sourceVolume == destinationVolume {
                    let before = replacementDestination == nil ? UndoReceipt.Source(source) : nil
                    try protectedLocations?.validate(source)
                    var payloadSize: Int64?
                    // The path must still name the item this operation, and any conflict decision,
                    // was about: same device, inode, and type.
                    if let sourceInfo {
                        let current = try fileStat(source)
                        guard sameIdentity(current, sourceInfo) else { throw OperationFailure.sourceChanged(source.path) }
                        try requireStagedTree(sourceInfo, at: source)
                        payloadSize = EntryVersion(info: current).transferPayloadSize
                        transfer?.expect(payloadSize)
                    }
                    if replacementDestination != nil {
                        try confirmReplacement(of: destination)
                        let backup = try withMoveParents(of: source, to: destination, rename: interactiveRename) { from, to in
                            try moveReplacingDestination(source, sourceInfo: sourceInfo, to: destination,
                                                         expected: replacedDestinationInfo, from: from, to: to,
                                                         interactive: interactiveRename)
                        }
                        transfer?.credit(payloadSize)
                        if let backup {
                            return FileOperationItemResult(
                                source: source,
                                destination: destination,
                                outcome: .partialOutput(backup, String(localized: "Move replacement was installed, but the previous destination could not be removed; it remains at \(backup.path).", bundle: .main, comment: "File operation item failure."))
                            )
                        }
                        return FileOperationItemResult(source: source, destination: destination, outcome: .completed)
                    }
                    // Coordinating an iCloud source can take long: the permission is asked again after it.
                    try OperationAuthority.current?.requireFileChanges()
                    let renameError: Int32 = try withMoveParents(of: source, to: destination, rename: interactiveRename) { from, to in
                        let code = exclusiveMoveError(source, to: destination, from: from, to: to, interactive: interactiveRename)
                        if let from, let interactiveRename, interactiveRename.localVersion?.isRegularFile == true,
                           canRetryRenameOnSMB(code, in: from) {
                            try renameUsingSMBReservation(source, to: destination, in: from) {
                                try requireSMBRenameSource(source, in: from, selection: interactiveRename)
                            }
                            return 0
                        }
                        return code
                    }
                    if renameError == 0 {
                        transfer?.credit(payloadSize)
                        return moved(source, destination, before: before)
                    }
                    if renameError != EXDEV || interactiveRename != nil { throw CorePOSIXError(code: renameError, path: destination.path) }
                }
                // An interactive rename is a change to a directory entry. In particular a
                // mounted volume root may name another device than its containing folder.
                if interactiveRename != nil { throw CorePOSIXError(code: EXDEV, path: destination.path) }
                let output = replacementDestination == nil ? destination : stagingSibling(for: destination)
                let created = CreatedOutput()
                let copied: CopiedEntry
                let streamingBuffer = CopyContext(transfer: transfer)
                try protectedLocations?.validate(source)
                do {
                    let moveSourceInfo = try sourceInfo ?? fileStat(source)
                    copied = try await withTaskCancellationHandler {
                        try copyNodeCoordinated(source, to: output, sourceInfo: moveSourceInfo, isUbiquitous: sourceIsUbiquitous,
                                                streamingBuffer: streamingBuffer, created: created)
                    } onCancel: {
                        streamingBuffer.cancellation.cancel()
                    }
                    transfer?.flush()
                    if operationSettings.verifyCopiesWithChecksum {
                        do {
                            guard try copiedContentMatches(source, output) else {
                                transfer?.restoreCompletedBytes(0)
                                return FileOperationItemResult(source: source, destination: destination,
                                                              outcome: .failed(afterDiscarding(output, created.identity, streamingBuffer.contents, String(localized: "SHA-256 verification failed; the source was kept.", bundle: .main, comment: "File operation item failure."))))
                            }
                        } catch {
                            transfer?.restoreCompletedBytes(0)
                            return FileOperationItemResult(source: source, destination: destination,
                                                          outcome: .failed(afterDiscarding(output, created.identity, streamingBuffer.contents, String(localized: "SHA-256 verification could not complete: \(error.localizedDescription)", bundle: .main, comment: "File operation item failure."))))
                        }
                    }
                    if replacementDestination != nil { try confirmReplacement(of: destination) }
                    if replacementDestination != nil,
                       let backup = try commitReplacement(output, created: created.identity, to: destination, expected: replacedDestinationInfo) {
                        return FileOperationItemResult(
                            source: source,
                            destination: destination,
                            outcome: .partialOutput(backup, String(localized: "Replacement was installed, but the previous destination could not be removed; it remains at \(backup.path).", bundle: .main, comment: "File operation item failure."))
                        )
                    }
                } catch {
                    let leftover = replacementDestination == nil ? nil : discard(output, created.identity, streamingBuffer.contents)
                    if replacementDestination != nil { transfer?.restoreCompletedBytes(0) }
                    if leftover == nil, let again = askingAgain(after: error, isReplacement: replacementDestination != nil, mayAskAgain: mayAskAgain) {
                        return await askAgain(becauseItChanged: again)
                    }
                    let error = afterRepeatedQuestions(error, askedAgain: askedAgain)
                    let outcome = replacementDestination.map { _ in replacementFailure(destination, error: error, leftover: leftover) }
                        ?? partialOrFailure(error, output: destination)
                    return FileOperationItemResult(source: source, destination: destination, outcome: outcome)
                }
                if Task.isCancelled {
                    return FileOperationItemResult(source: source, destination: destination, outcome: .partialOutput(destination, String(localized: "Copy completed, but the source was kept because the move was cancelled before source removal.", bundle: .main, comment: "File operation item failure.")))
                }
                var retained: [String] = []
                var hardLinks = HardLinkRemovals()
                do {
                    // The copy may finish after the permission was turned off; the source then stays.
                    try OperationAuthority.current?.requireFileChanges()
                    try protectedLocations?.validate(source)
                    let sourceParent = try openDirectory(source.deletingLastPathComponent())
                    defer { _ = Darwin.close(sourceParent) }
                    try requireTransferSource(source, in: sourceParent)
                    try removeCopiedEntry(copied, named: source.lastPathComponent, in: sourceParent, url: source,
                                          retained: &retained, hardLinks: &hardLinks,
                                          protecting: protectedLocations.map(HeldFolderProtection.init))
                } catch {
                    return FileOperationItemResult(source: source, destination: destination, outcome: .partialOutput(destination, String(localized: "Copy completed, but source removal failed: \(error.localizedDescription)", bundle: .main, comment: "File operation item failure.")))
                }
                if let kept = retained.first {
                    return FileOperationItemResult(source: source, destination: destination,
                                                  outcome: .partialOutput(destination, OperationFailure.sourceItemsRetained(kept).localizedDescription))
                }
            case .createDirectory:
                guard let destination = item.destination else { throw OperationFailure.invalidRequest }
                try makeDirectory(destination, mode: 0o755)
            case .trash:
                guard let source = item.source else { throw OperationFailure.invalidRequest }
                try item.protectedLocations?.validate(source)
                let before = UndoReceipt.Source(source)
                let expected = StagedEntry.identity(at: source)
                try OperationAuthority.current?.requireRemoval()
                try item.protectedLocations?.validate(source)
                var resultingURL: NSURL?
                try FileManager.default.trashItem(at: source, resultingItemURL: &resultingURL)
                var result = FileOperationItemResult(source: source, destination: resultingURL as URL?, outcome: .completed)
                if let target = resultingURL as URL? {
                    result.undoReceipt = .capture(.trash, from: source, to: target, expected: expected, source: before)
                }
                return result
            }
            var result = FileOperationItemResult(source: item.source, destination: item.destination, outcome: .completed)
            result.undoReceipt = undoReceipt
            return result
        } catch is CancellationError {
            return FileOperationItemResult(source: item.source, destination: item.destination, outcome: .cancelled)
        } catch OperationFailure.destinationChanged where replacementDestination != nil && mayAskAgain {
            // A move within the volume: the source was put back under its name.
            return await askAgain()
        } catch OperationFailure.answerWithdrawn {
            return await askAgain(becauseItChanged: false)
        } catch OperationFailure.stagedFileKept(let reason, let leftover) where interactiveRename != nil {
            let error = OperationFailure.stagedFileKept(reason, leftover)
            return FileOperationItemResult(source: item.source, destination: item.destination, outcome: .failed(error.localizedDescription))
        } catch {
            let error = afterRepeatedQuestions(error, askedAgain: askedAgain)
            let message: String
            if case .trash = item.kind, let source = item.source,
               let noTrashMessage = TrashOperationFailure.noTrashMessage(for: error, itemURL: source) {
                message = noTrashMessage
            } else {
                message = error.localizedDescription
            }
            let outcome = replacementDestination.map { _ in replacementFailure(item.destination!, error: error, leftover: nil) } ?? .failed(message)
            return FileOperationItemResult(source: item.source, destination: item.destination, outcome: outcome)
        }

    }
    /// How often a conflict is asked again because its destination changed after the answer.
    static let repeatedQuestions = 3

    /// Asked immediately before a file is replaced on an Overwrite answer, in an automation API
    /// operation: the operation must still be allowed to change files, and an answer its
    /// policy gave must still be one it may give. Otherwise the conflict is asked again.
    private func confirmReplacement(of destination: URL) throws {
        do { try OperationAuthority.confirmReplacement(of: destination.path) }
        catch is OperationAuthority.AnswerWithdrawn { throw OperationFailure.answerWithdrawn }
    }

    /// Whether the conflict is asked again after `error` ended a replacement, and whether that
    /// is because the destination changed; nil when the item fails with `error`.
    private func askingAgain(after error: Error, isReplacement: Bool, mayAskAgain: Bool) -> Bool? {
        switch error as? OperationFailure {
        case .destinationChanged? where isReplacement && mayAskAgain: return true
        case .answerWithdrawn?: return false
        default: return nil
        }
    }

    /// Removes something this operation wrote and does not keep: a staged replacement that was
    /// not put in place, or a copy that was not accepted. Only the entry the copy created is
    /// removed (`created`); whatever else has the name by now stays. Nil when nothing has the
    /// name any more; otherwise a sentence that names what stayed: the entry could not be
    /// removed (its folder stopped being writable, for example), or it is not the copy's.
    /// `contents` is what the copy created below `output`, when that is a folder.
    private func discard(_ output: URL, _ created: StagedEntry.Identity?, _ contents: StagedEntry.Manifest) -> String? {
        StagedEntry.remove(output, created: created, contents: contents)
    }

    /// `message`, followed by what stayed under `output`'s name when it was not removed.
    private func afterDiscarding(_ output: URL, _ created: StagedEntry.Identity?, _ contents: StagedEntry.Manifest, _ message: String) -> String {
        discard(output, created, contents).map { "\(message) \($0)" } ?? message
    }

    private func stagingSibling(for destination: URL) -> URL {
        destination.deletingLastPathComponent().appendingPathComponent(".wscommander-replace-\(UUID().uuidString)")
    }

    private func commitReplacement(_ staged: URL, created: StagedEntry.Identity?, to destination: URL, expected: stat?) throws -> URL? {
        let directory = try openDirectory(destination.deletingLastPathComponent())
        defer { _ = Darwin.close(directory) }
        try requireTransferDestination(destination.deletingLastPathComponent(), in: directory)
        return try commitReplacement(in: directory, staged: staged.lastPathComponent, created: created,
                                     destination: destination.lastPathComponent,
                                     destinationURL: destination, expected: expected)
    }

    /// Swaps the staged sibling into place and removes the displaced entry. With
    /// `expected`, the destination must still be the entry the conflict decision was
    /// made about, in the state it was in then — same device, inode, and type, and the
    /// same size and modification and change times — immediately before the swap, so
    /// neither another entry under the name nor content written to it since is lost.
    /// Only a displaced non-directory is unlinked, also for a rename, which never
    /// replaces a folder. Anything unexpected is kept and returned as the backup
    /// location. The staged name must still hold `created`, the entry that was staged:
    /// what took its name meanwhile is not put in the destination's place. A tiny
    /// window between the final check and the swap syscall is irreducible.
    private func commitReplacement(in directory: Int32, staged: String, created: StagedEntry.Identity?, destination: String,
                                   destinationURL: URL, expected: stat?) throws -> URL? {
        try Task.checkCancellation()
        func rename(_ from: String, _ to: String, _ flags: Int32) -> Int32 {
            from.withCString { from in to.withCString { Darwin.renameatx_np(directory, from, directory, $0, UInt32(flags)) } }
        }
        guard let created, StagedEntry.identity(named: staged, in: directory) == created else {
            throw OperationFailure.stagedEntryChanged
        }
        var current = stat()
        guard destination.withCString({ Darwin.fstatat(directory, $0, &current, AT_SYMLINK_NOFOLLOW) }) == 0 else {
            guard errno == ENOENT, rename(staged, destination, RENAME_EXCL) == 0 else {
                throw CorePOSIXError(code: errno, path: destinationURL.path)
            }
            return nil
        }
        if let expected, !sameContentVersion(current, expected) {
            throw OperationFailure.destinationChanged(destinationURL.path)
        }

        var backup = staged
        if rename(staged, destination, RENAME_SWAP) != 0 {
            backup = stagingSibling(for: destinationURL).lastPathComponent
            guard rename(destination, backup, RENAME_EXCL) == 0 else {
                throw CorePOSIXError(code: errno, path: destinationURL.path)
            }
            guard rename(staged, destination, RENAME_EXCL) == 0 else {
                let commitError = errno
                guard rename(backup, destination, RENAME_EXCL) == 0 else {
                    throw CorePOSIXError(code: errno, path: destinationURL.deletingLastPathComponent().appendingPathComponent(backup).path)
                }
                throw CorePOSIXError(code: commitError, path: destinationURL.path)
            }
        }
        let backupURL = destinationURL.deletingLastPathComponent().appendingPathComponent(backup)
        // Without a decision's record, the displaced entry is the one that had the name directly before the swap.
        let expected = expected ?? current
        var displaced = stat()
        guard backup.withCString({ Darwin.fstatat(directory, $0, &displaced, AT_SYMLINK_NOFOLLOW) }) == 0,
              sameIdentity(displaced, expected) else {
            return backupURL
        }
        guard !isDirectoryInfo(displaced), backup.withCString({ Darwin.unlinkat(directory, $0, 0) }) == 0 else {
            return backupURL
        }
        return nil
    }

    /// A local entry as it was when a question about it was asked: identity, size, and
    /// modification and change times.
    struct EntryVersion: @unchecked Sendable {
        fileprivate let info: stat
        var isRegularFile: Bool { info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) }
        var transferPayloadSize: Int64? {
            if isRegularFile {
                guard info.st_size >= 0, info.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
                return Int64(info.st_size)
            }
            // Local links are copied as directory entries. Their targets contribute no payload.
            return info.st_mode & mode_t(S_IFMT) == mode_t(S_IFLNK) ? 0 : nil
        }
        func matches(_ other: Self) -> Bool { sameContentVersion(info, other.info) }
        func matchesIdentity(_ other: Self) -> Bool {
            sameIdentity(info, other.info)
                && info.st_birthtimespec.tv_sec == other.info.st_birthtimespec.tv_sec
                && info.st_birthtimespec.tv_nsec == other.info.st_birthtimespec.tv_nsec
        }
    }

    /// The entry that has the name now, without following a symbolic link; nil when the name is free.
    func entryVersion(at url: URL) throws -> EntryVersion? {
        do { return EntryVersion(info: try fileStat(url)) }
        catch let error as CorePOSIXError where error.code == ENOENT { return nil }
    }

    typealias EntryAndParent = (version: EntryVersion, parent: StagedEntry.Identity)

    /// The foreground selection's identities are retained across the item's conflict waits.
    struct TransferPaths: Sendable {
        let source: EntryAndParent?
        let destination: EntryVersion?
    }
    @TaskLocal static var transferPaths: TransferPaths?

    /// Reads the entry through the same parent descriptor whose identity is recorded.
    func entryAndParent(at source: URL, in directory: Int32? = nil) throws -> EntryAndParent {
        let parentURL = source.deletingLastPathComponent()
        let parent = try directory ?? openDirectory(parentURL, flags: O_EXEC | O_DIRECTORY | O_CLOEXEC)
        defer { if directory == nil { _ = Darwin.close(parent) } }
        guard let identity = StagedEntry.identity(of: parent) else { throw CorePOSIXError(code: errno, path: parentURL.path) }
        return (EntryVersion(info: try fileStat(source, in: parent)), identity)
    }

    /// Reads the directory the path leads to, following symbolic links as the transfer will.
    func directoryVersion(at url: URL, in directory: Int32? = nil) throws -> EntryVersion {
        var info = stat()
        let status = if let directory { fstat(directory, &info) }
            else { url.withUnsafeFileSystemRepresentation { path in path.map { stat($0, &info) } ?? -1 } }
        guard status == 0 else {
            throw CorePOSIXError(code: errno, path: url.path)
        }
        guard isDirectoryInfo(info) else { throw CorePOSIXError(code: ENOTDIR, path: url.path) }
        return EntryVersion(info: info)
    }

    func requireTransferSource(_ source: URL, in parent: Int32? = nil) throws {
        guard let expected = Self.transferPaths?.source else { return }
        guard let current = try? entryAndParent(at: source, in: parent), current.parent == expected.parent,
              expected.version.matchesIdentity(current.version) else { throw OperationFailure.sourceChanged(source.path) }
    }

    func requireTransferDestination(_ folder: URL, in directory: Int32? = nil) throws {
        guard let expected = Self.transferPaths?.destination else { return }
        guard let current = try? directoryVersion(at: folder, in: directory), expected.matchesIdentity(current) else {
            throw OperationFailure.destinationFolderChanged(folder.path)
        }
    }

    /// For a selected transfer, validate the parents that the rename will actually use.
    private func withMoveParents<T>(of source: URL, to destination: URL, rename: InteractiveRenameSource?,
                                    _ perform: (Int32?, Int32?) throws -> T) throws -> T {
        if let rename {
            return try withInteractiveRenameParent(of: source, matching: rename) { try perform($0, $0) }
        }
        guard Self.transferPaths != nil else { return try perform(nil, nil) }
        let sourceParent = try openDirectory(source.deletingLastPathComponent(), flags: O_EXEC | O_DIRECTORY | O_CLOEXEC)
        defer { _ = Darwin.close(sourceParent) }
        let folder = destination.deletingLastPathComponent()
        let destinationParent = try openDirectory(folder, flags: O_EXEC | O_DIRECTORY | O_CLOEXEC)
        defer { _ = Darwin.close(destinationParent) }
        try requireTransferSource(source, in: sourceParent)
        try requireTransferDestination(folder, in: destinationParent)
        return try perform(sourceParent, destinationParent)
    }

    /// Follow the selected path to the original parent, then keep that directory open while
    /// checking the entry and applying the rename. A later alias change cannot redirect a write.
    private func withInteractiveRenameParent<T>(of source: URL, matching snapshot: InteractiveRenameSource?,
                                               _ perform: (Int32?) throws -> T) throws -> T {
        guard let snapshot else { return try perform(nil) }
        try Task.checkCancellation()
        let parent = try openDirectory(source.deletingLastPathComponent(), flags: O_EXEC | O_DIRECTORY | O_CLOEXEC)
        defer { _ = Darwin.close(parent) }
        guard let expectedParent = snapshot.localParent, StagedEntry.identity(of: parent) == expectedParent,
              let version = snapshot.localVersion, sameContentVersion(try fileStat(source, in: parent), version.info) else {
            throw InteractiveRenameError.sourceChanged
        }
        return try perform(parent)
    }

    /// Publishes `staged`, a finished file in the destination's folder that something other than
    /// this engine produced (a download, a new archive), under `destination`.
    ///
    /// `expected` is what the name held when the decision was made. Nil means the name was free:
    /// the file is installed only if it still is. Otherwise it is the file the user agreed to
    /// replace: it is replaced only while it is still that file in that state, so an entry that
    /// took its name, or content written to it since, is never lost.
    ///
    /// When the file is not installed because the name holds something else than the decision
    /// was made about (`nameTaken`, `destinationChanged`), the staged file stays the caller's,
    /// to ask again and try once more. In every other case the staged name is not the caller's
    /// any more: the file is installed; or the call throws and the staged file was removed, or
    /// the error says where it remains (also when it holds the displaced entry).
    ///
    /// `created` is the staged file as it was created (`StagedEntry`). Only that file is
    /// installed, and only that file is removed: when something else has the staged name by
    /// now, nothing is installed, that entry stays, and the error names it.
    func install(_ staged: URL, created: StagedEntry.Identity?, at destination: URL, replacing expected: EntryVersion?) throws -> Installation {
        guard let expected else {
            guard let created, StagedEntry.identity(at: staged) == created else {
                throw Self.discarding(staged, created: created, after: OperationFailure.stagedEntryChanged)
            }
            if renameExclusive(staged, to: destination) == 0 { return .installed }
            guard errno == EEXIST else {
                throw Self.discarding(staged, created: created, after: CorePOSIXError(code: errno, path: destination.path))
            }
            return .nameTaken
        }
        let backup: URL?
        do {
            guard expected.isRegularFile else { throw OperationFailure.typeMismatch }
            backup = try commitReplacement(staged, created: created, to: destination, expected: expected.info)
        } catch OperationFailure.destinationChanged {
            return .destinationChanged
        } catch {
            throw Self.discarding(staged, created: created, after: error)
        }
        if let backup { throw OperationFailure.previousDestinationKept(backup.path) }
        return .installed
    }

    /// What `install` did with a staged file.
    enum Installation {
        case installed
        /// The name was free when the decision was made and is taken now.
        case nameTaken
        /// The name holds another entry than the one that was to be replaced, or that entry changed.
        case destinationChanged
    }

    /// Removes a staged file that is not going to be installed, while its name still holds
    /// `created`, the file that was staged. Nil when nothing has the name any more; otherwise a
    /// sentence naming what stayed: the file could not be removed (its folder stopped being
    /// writable, for example), or what has the name is not the staged file and was kept.
    static func leftover(afterRemoving staged: URL, created: StagedEntry.Identity?) -> String? {
        StagedEntry.remove(staged, created: created)
    }

    /// The sentence that names a staged file an operation could not remove, local or on a server.
    static func stagedFileRemains(at path: String) -> String {
        String(localized: "A temporary file could not be removed and remains at \(path).", bundle: .main, comment: "Added to an operation's failure when the hidden file it wrote next to the destination could not be deleted. The placeholder is the file's full path.")
    }

    /// Removes the folder an operation created and worked in, with what it recorded there,
    /// while its name still holds that folder. Returns what to report: `error`, with what
    /// stayed; nil when there is nothing to report.
    static func discardingFolder(_ staging: StagedEntry.Folder, after error: Error?,
                                 validating validate: StagedEntry.RemovalCheck? = nil) -> Error? {
        guard let leftover = staging.remove(validating: validate) else { return error }
        return OperationFailure.stagedFileKept(error.flatMap { $0 is CancellationError ? nil : $0.localizedDescription }, leftover)
    }

    /// The error to report after `staged` was not installed: `error`, with what stayed under
    /// the staged name when the file was not removed.
    static func discarding(_ staged: URL, created: StagedEntry.Identity?, after error: Error) -> Error {
        guard let leftover = leftover(afterRemoving: staged, created: created) else { return error }
        return OperationFailure.stagedFileKept(error is CancellationError ? nil : error.localizedDescription, leftover)
    }

    /// The failure of a publication whose staged name no longer holds what the operation staged.
    static var stagedEntryChanged: Error { OperationFailure.stagedEntryChanged }

    /// The failure of an overwrite whose destination is no longer what the answer was given for,
    /// after the question about it was asked again as often as it is (`askedAgain` times).
    static func destinationChanged(_ destination: URL, askedAgain: Int = 0) -> Error {
        askedAgain > 0 ? OperationFailure.destinationKeptChanging(destination.path) : OperationFailure.destinationChanged(destination.path)
    }

    /// `error`, or what to report instead when it is the last of several refusals to replace a
    /// destination that changed after each answer.
    private func afterRepeatedQuestions(_ error: Error, askedAgain: Int) -> Error {
        guard askedAgain > 0, case .destinationChanged(let path)? = error as? OperationFailure else { return error }
        return OperationFailure.destinationKeptChanging(path)
    }

    /// Stages the source next to the destination and swaps it in. What was staged must be the
    /// item the conflict decision was about (`sourceInfo`), whatever its path came to name while
    /// the decision was pending; otherwise it is moved back and nothing is replaced.
    private func moveReplacingDestination(_ source: URL, sourceInfo: stat?, to destination: URL,
                                         expected: stat?, from sourceParent: Int32?, to destinationParent: Int32?,
                                         interactive: InteractiveRenameSource?) throws -> URL? {
        let staged = stagingSibling(for: destination)
        let code = exclusiveMoveError(source, to: staged, from: sourceParent, to: destinationParent, interactive: interactive)
        if let sourceParent, let interactive, let expected, interactive.localVersion?.isRegularFile == true,
           EntryVersion(info: expected).isRegularFile, canRetryRenameOnSMB(code, in: sourceParent) {
            return try replaceUsingSMBReservation(source, to: destination, expected: expected,
                                                  in: sourceParent, selection: interactive)
        }
        guard code == 0 else { throw CorePOSIXError(code: code, path: source.path) }
        // What the rename moved; only that entry is put in place, or given its name back.
        let moved = (try? fileStat(staged, in: destinationParent)).map(StagedEntry.Identity.init)
        do {
            if let sourceInfo, !sameIdentity(try fileStat(staged, in: destinationParent), sourceInfo) {
                throw OperationFailure.sourceChanged(source.path)
            }
            if let directory = destinationParent {
                return try commitReplacement(in: directory, staged: staged.lastPathComponent, created: moved,
                                             destination: destination.lastPathComponent, destinationURL: destination, expected: expected)
            }
            return try commitReplacement(staged, created: moved, to: destination, expected: expected)
        } catch {
            guard let current = try? fileStat(staged, in: destinationParent) else { throw error }
            guard let moved, StagedEntry.Identity(current) == moved else {
                throw OperationFailure.stagedFileKept(error.localizedDescription, StagedEntry.kept(at: staged.path))
            }
            if renameExclusive(staged, to: source, in: destinationParent, toDirectory: sourceParent) != 0 {
                throw CorePOSIXError(code: errno, path: staged.path)
            }
            throw error
        }
    }


    private func partialOrFailure(_ error: Error, output: URL?) -> FileOperationOutcome {
        // A cancelled operation must still tell the user where its retained work lives.
        if case OperationFailure.stagedFileKept = error { return .failed(error.localizedDescription) }
        if Task.isCancelled {
            if let output, pathExists(output) { return .partialOutput(output, String(localized: "Operation cancelled. Partial output was retained at \(output.path).", bundle: .main, comment: "File operation item failure.")) }
            return .cancelled
        }
        if let output, pathExists(output) { return .partialOutput(output, error.localizedDescription) }
        return .failed(error.localizedDescription)
    }
    /// `leftover` names a staged replacement that could not be removed; it is reported also
    /// when the operation was cancelled.
    private func replacementFailure(_ destination: URL, error: Error, leftover: String?) -> FileOperationOutcome {
        if Task.isCancelled { return leftover.map(FileOperationOutcome.failed) ?? .cancelled }
        let message = String(localized: "Replacement was not committed; the existing destination was preserved: \(error.localizedDescription)", bundle: .main, comment: "File operation item failure.")
        return .failed(leftover.map { "\(message) \($0)" } ?? message)
    }

    private func isUbiquitousSource(_ source: URL) -> Bool {
        (try? source.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem) == true
    }
    @discardableResult
    private func copyNodeCoordinated(_ source: URL, to destination: URL, sourceInfo: stat, isUbiquitous: Bool,
                                    streamingBuffer: CopyContext, created: CreatedOutput) throws -> CopiedEntry {
        try Task.checkCancellation()
        guard UbiquitousTransferPolicy.requiresCoordination(isUbiquitous: isUbiquitous) else {
            return try copyNode(source, to: destination, sourceInfo: sourceInfo, streamingBuffer: streamingBuffer,
                                created: created)
        }
        try FileManager.default.startDownloadingUbiquitousItem(at: source)
        var coordinationError: NSError?
        var copied: Result<CopiedEntry, Error>?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: source, options: [], error: &coordinationError) { coordinatedURL in
            copied = Result {
                let coordinatedInfo = try fileStat(coordinatedURL)
                return try copyNode(coordinatedURL, to: destination, sourceInfo: coordinatedInfo, streamingBuffer: streamingBuffer,
                                    created: created)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let copied else { throw CorePOSIXError(code: EIO, path: source.path) }
        return try copied.get()
    }
    private func coordinateUbiquitousRead(at source: URL, isUbiquitous: Bool) throws {
        try Task.checkCancellation()
        guard UbiquitousTransferPolicy.requiresCoordination(isUbiquitous: isUbiquitous) else { return }
        try FileManager.default.startDownloadingUbiquitousItem(at: source)
        var coordinationError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: source, options: [], error: &coordinationError) { _ in }
        if let coordinationError { throw coordinationError }
    }

    private func openDirectory(_ url: URL, flags: Int32 = O_RDONLY | O_DIRECTORY) throws -> Int32 {
        let descriptor = url.withUnsafeFileSystemRepresentation { path in path.map { Darwin.open($0, flags) } ?? -1 }
        guard descriptor >= 0 else { throw CorePOSIXError(code: errno, path: url.path) }
        return descriptor
    }

    private struct CopyDirectoryItem: @unchecked Sendable {
        let name: String
        let info: stat
    }

    /// Manifest of what a copy actually transferred: each source entry's `fstat`
    /// taken when it was opened for reading (identity plus size and modification and
    /// change times) and, for a directory, the children copied from it. A move
    /// removes only entries recorded here that are still unchanged.
    fileprivate struct CopiedEntry: @unchecked Sendable {
        let info: stat
        var children: [String: CopiedEntry] = [:]
        /// The entry the copy created for this one, as it was created (`StagedEntry`).
        var output: StagedEntry.Identity?
        var copiedPayloadSize: Int64?

        var payloadSize: Int64 {
            if let size = copiedPayloadSize ?? EntryVersion(info: info).transferPayloadSize { return size }
            return children.values.reduce(0) { FileOperationProgress.addingBytes($0, $1.payloadSize) }
        }
    }

    /// A local move source as it was before something other than this engine read it (an
    /// archive writer, an upload): every entry's identity, size, and modification and change
    /// times. `removeSource` takes away only entries that still match it.
    struct SourceSnapshot: Sendable {
        fileprivate let entry: CopiedEntry
    }

    /// Records `source` and everything below it without following symbolic links.
    func sourceSnapshot(of source: URL) throws -> SourceSnapshot {
        let parent = try openDirectory(source.deletingLastPathComponent())
        defer { _ = Darwin.close(parent) }
        try requireTransferSource(source, in: parent)
        return SourceSnapshot(entry: try snapshotEntry(named: source.lastPathComponent, in: parent, url: source))
    }

    /// Whether `source` is still the entry `snapshot` recorded, with the size and the
    /// modification and change times it had then. Folders are not looked into.
    func isUnchanged(_ source: URL, since snapshot: SourceSnapshot) -> Bool {
        guard let current = try? fileStat(source) else { return false }
        return sameIdentity(current, snapshot.entry.info) && sameContentVersion(current, snapshot.entry.info)
    }

    private func snapshotEntry(named name: String, in parent: Int32, url: URL) throws -> CopiedEntry {
        var info = stat()
        var entry = CopiedEntry(info: try statAt(parent, name: name, path: url.path, into: &info))
        guard isDirectoryInfo(info) else { return entry }
        let directory = name.withCString { Darwin.openat(parent, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
        guard directory >= 0 else { throw CorePOSIXError(code: errno, path: url.path) }
        defer { _ = Darwin.close(directory) }
        var opened = stat()
        guard Darwin.fstat(directory, &opened) == 0, sameIdentity(opened, info) else {
            throw OperationFailure.sourceChanged(url.path)
        }
        for child in try directoryItems(directory, url: url) {
            entry.children[child.name] = try snapshotEntry(named: child.name, in: directory,
                                                           url: url.appendingPathComponent(child.name))
        }
        return entry
    }

    /// What one operation's own unlinks did to hard-linked files, kept across the removals of
    /// all its source roots. Two names of one file can be separate roots (two selected entries
    /// packed into one archive): removing the first changes the file's change time, and the
    /// second, recorded before, counts as unchanged only with the first removal on record.
    final class OwnUnlinks: @unchecked Sendable {
        fileprivate var hardLinks = HardLinkRemovals()
        init() {}
    }

    /// Removes a move source that was read outside this engine, limited to the entries of
    /// `snapshot` that are unchanged since it was taken; folders are removed only when empty.
    /// Throws when anything stayed behind: an entry that was changed, replaced, or added.
    /// With `protecting` (automation API operations) the source and every folder below it is
    /// checked before each entry is taken out of it (see `removeCopiedEntry`). `ownUnlinks`
    /// is shared by the roots of one operation and used by one removal at a time.
    func removeSource(_ source: URL, unchangedSince snapshot: SourceSnapshot,
                      protecting protectedLocations: ProtectedLocations? = nil,
                      ownUnlinks: OwnUnlinks = OwnUnlinks()) throws {
        var retained: [String] = []
        try OperationAuthority.current?.requireFileChanges()
        try protectedLocations?.validate(source)
        let parent = try openDirectory(source.deletingLastPathComponent())
        defer { _ = Darwin.close(parent) }
        try requireTransferSource(source, in: parent)
        try removeCopiedEntry(snapshot.entry, named: source.lastPathComponent, in: parent, url: source,
                              retained: &retained, hardLinks: &ownUnlinks.hardLinks,
                              protecting: protectedLocations.map(HeldFolderProtection.init))
        if let kept = retained.first { throw OperationFailure.sourceItemsRetained(kept) }
    }

    /// Deletes `url` and everything below it for an automation API operation, without following
    /// symbolic links. Unlike a removal by path, it works on folders it holds open and asks,
    /// before it takes each entry out of one, where that folder is now: a folder that was moved
    /// onto a protected location while it was being emptied, or whose path names something
    /// else by now, ends the deletion with what is left in place.
    func removeItem(_ url: URL, protecting protectedLocations: ProtectedLocations) throws {
        try removeItem(url, protecting: HeldFolderProtection(protectedLocations))
    }

    func removeItem(_ url: URL, protecting protection: HeldFolderProtection) throws {
        try OperationAuthority.current?.requireRemoval()
        try protection.locations.validate(url)
        let parent = try openDirectory(url.deletingLastPathComponent())
        defer { _ = Darwin.close(parent) }
        try removeEntry(named: url.lastPathComponent, in: parent, url: url, protecting: protection, checkParent: {})
    }

    /// What the removal of a work folder asks about each folder it holds open, before it
    /// takes an entry out of it, in an automation API operation (`StagedEntry.Folder.remove`):
    /// the folder must not be at a protected location now, and its path must still name it.
    func heldFolderCheck(protecting protectedLocations: ProtectedLocations) -> (_ folder: Int32, _ path: String) throws -> Void {
        let protection = HeldFolderProtection(protectedLocations)
        return { folder, path in
            try validateHeldSource(folder, at: URL(fileURLWithPath: path, isDirectory: true), protecting: protection)
        }
    }

    /// `url` is only made for a folder and for an error: one is needed per entry otherwise.
    private func removeEntry(named name: String, in parent: Int32, url: @autoclosure () -> URL,
                             protecting protectedLocations: HeldFolderProtection,
                             checkParent: () throws -> Void) throws {
        try Task.checkCancellation()
        var info = stat()
        _ = try statAt(parent, name: name, path: url().path, into: &info)
        guard isDirectoryInfo(info) else {
            try checkParent()
            guard name.withCString({ Darwin.unlinkat(parent, $0, 0) }) == 0 else { throw CorePOSIXError(code: errno, path: url().path) }
            return
        }
        let url = url()
        let directory = name.withCString { Darwin.openat(parent, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
        guard directory >= 0 else { throw CorePOSIXError(code: errno, path: url.path) }
        defer { _ = Darwin.close(directory) }
        var opened = stat()
        guard Darwin.fstat(directory, &opened) == 0, sameIdentity(opened, info) else { throw OperationFailure.sourceChanged(url.path) }
        // Asked before every entry: the operation's permission, and where this folder is now.
        let authority = OperationAuthority.current
        let checkDirectory = {
            try authority?.requireRemoval()
            try validateHeldSource(directory, at: url, protecting: protectedLocations)
        }
        for child in try directoryItems(directory, url: url) {
            try removeEntry(named: child.name, in: directory, url: url.appendingPathComponent(child.name),
                            protecting: protectedLocations, checkParent: checkDirectory)
        }
        try checkDirectory()
        try checkParent()
        var current = stat()
        guard name.withCString({ Darwin.fstatat(parent, $0, &current, AT_SYMLINK_NOFOLLOW) }) == 0, sameIdentity(current, opened) else {
            throw OperationFailure.sourceChanged(url.path)
        }
        guard name.withCString({ Darwin.unlinkat(parent, $0, AT_REMOVEDIR) }) == 0 else { throw CorePOSIXError(code: errno, path: url.path) }
    }

    func copyWorkerCount(source: URL, destination: URL) -> Int {
        guard let sourceDescriptor = try? openDirectory(source),
              let destinationDescriptor = try? openDirectory(destination) else { return 2 }
        defer {
            _ = Darwin.close(sourceDescriptor)
            _ = Darwin.close(destinationDescriptor)
        }
        return copyWorkerCount(sourceDescriptor: sourceDescriptor, destinationDescriptor: destinationDescriptor)
    }

    private func copyWorkerCount(sourceDescriptor: Int32, destinationDescriptor: Int32) -> Int {
        var sourceVolume = statfs()
        var destinationVolume = statfs()
        let sourceIsLocal = Darwin.fstatfs(sourceDescriptor, &sourceVolume) == 0
            && sourceVolume.f_flags & UInt32(MNT_LOCAL) != 0
        let destinationIsLocal = Darwin.fstatfs(destinationDescriptor, &destinationVolume) == 0
            && destinationVolume.f_flags & UInt32(MNT_LOCAL) != 0
        let processorLimit = min(ProcessInfo.processInfo.activeProcessorCount, 8)
        guard sourceIsLocal, destinationIsLocal else { return min(processorLimit, 2) }
        return max(1, processorLimit)
    }

    private func bulkDirectoryItems(_ descriptor: Int32, path: String) throws -> [CopyDirectoryItem]? {
        let bufferSize = 64 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 16)
        defer { buffer.deallocate() }
        var attributes = attrlist()
        attributes.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = UInt32(ATTR_CMN_RETURNED_ATTRS) | UInt32(ATTR_CMN_NAME) | UInt32(ATTR_CMN_OBJTYPE) |
            UInt32(ATTR_CMN_MODTIME) | UInt32(ATTR_CMN_ACCTIME) | UInt32(ATTR_CMN_OWNERID) |
            UInt32(ATTR_CMN_GRPID) | UInt32(ATTR_CMN_ACCESSMASK) | UInt32(ATTR_CMN_FLAGS) |
            UInt32(ATTR_CMN_ERROR)
        attributes.fileattr = attrgroup_t(ATTR_FILE_DATALENGTH)
        var items: [CopyDirectoryItem] = []
        while true {
            try Task.checkCancellation()
            let count = Darwin.getattrlistbulk(descriptor, &attributes, buffer, bufferSize, 0)
            if count < 0 {
                if items.isEmpty && errno == ENOTSUP { return nil }
                throw CorePOSIXError(code: errno, path: path)
            }
            if count == 0 { return items.sorted { $0.name < $1.name } }
            items.reserveCapacity(items.count + Int(count))
            var cursor = buffer
            for _ in 0..<count {
                let recordLength = Int(cursor.loadUnaligned(as: UInt32.self))
                guard recordLength >= MemoryLayout<UInt32>.size + MemoryLayout<attribute_set_t>.size,
                      recordLength <= bufferSize else { throw CorePOSIXError(code: EIO, path: path) }
                let recordEnd = cursor.advanced(by: recordLength)
                var field = cursor.advanced(by: MemoryLayout<UInt32>.size)
                let returned = field.loadUnaligned(as: attribute_set_t.self)
                field = field.advanced(by: MemoryLayout<attribute_set_t>.size)
                var entryError: UInt32 = 0
                if returned.commonattr & attrgroup_t(ATTR_CMN_ERROR) != 0 {
                    entryError = field.loadUnaligned(as: UInt32.self)
                    field = field.advanced(by: MemoryLayout<UInt32>.size)
                }

                guard returned.commonattr & attrgroup_t(ATTR_CMN_NAME) != 0 else {
                    throw CorePOSIXError(code: EIO, path: path)
                }
                let nameReference = field.loadUnaligned(as: attrreference_t.self)
                let nameStart = field.advanced(by: Int(nameReference.attr_dataoffset))
                let nameLength = Int(nameReference.attr_length)
                guard nameLength > 0, nameStart >= field, nameStart.advanced(by: nameLength) <= recordEnd else {
                    throw CorePOSIXError(code: EIO, path: path)
                }
                let nameBytes = UnsafeBufferPointer(
                    start: nameStart.assumingMemoryBound(to: UInt8.self),
                    count: nameLength
                )
                let name = String(decoding: nameBytes.prefix { $0 != 0 }, as: UTF8.self)
                field = field.advanced(by: MemoryLayout<attrreference_t>.size)

                var info = stat()
                if returned.commonattr & attrgroup_t(ATTR_CMN_OBJTYPE) != 0 {
                    let objectType = field.loadUnaligned(as: fsobj_type_t.self)
                    field = field.advanced(by: MemoryLayout<fsobj_type_t>.size)
                    switch objectType {
                    case VREG.rawValue: info.st_mode |= mode_t(S_IFREG)
                    case VDIR.rawValue: info.st_mode |= mode_t(S_IFDIR)
                    case VLNK.rawValue: info.st_mode |= mode_t(S_IFLNK)
                    default: break
                    }
                }
                if returned.commonattr & attrgroup_t(ATTR_CMN_MODTIME) != 0 {
                    info.st_mtimespec = field.loadUnaligned(as: timespec.self)
                    field = field.advanced(by: MemoryLayout<timespec>.size)
                }
                if returned.commonattr & attrgroup_t(ATTR_CMN_ACCTIME) != 0 {
                    info.st_atimespec = field.loadUnaligned(as: timespec.self)
                    field = field.advanced(by: MemoryLayout<timespec>.size)
                }
                if returned.commonattr & attrgroup_t(ATTR_CMN_OWNERID) != 0 {
                    info.st_uid = field.loadUnaligned(as: uid_t.self)
                    field = field.advanced(by: MemoryLayout<uid_t>.size)
                }
                if returned.commonattr & attrgroup_t(ATTR_CMN_GRPID) != 0 {
                    info.st_gid = field.loadUnaligned(as: gid_t.self)
                    field = field.advanced(by: MemoryLayout<gid_t>.size)
                }
                if returned.commonattr & attrgroup_t(ATTR_CMN_ACCESSMASK) != 0 {
                    let mode = field.loadUnaligned(as: UInt32.self)
                    info.st_mode |= mode_t(mode)
                    field = field.advanced(by: MemoryLayout<UInt32>.size)
                }
                if returned.commonattr & attrgroup_t(ATTR_CMN_FLAGS) != 0 {
                    info.st_flags = field.loadUnaligned(as: UInt32.self)
                    field = field.advanced(by: MemoryLayout<UInt32>.size)
                }
                if returned.fileattr & attrgroup_t(ATTR_FILE_DATALENGTH) != 0 {
                    info.st_size = field.loadUnaligned(as: off_t.self)
                    field = field.advanced(by: MemoryLayout<off_t>.size)
                }
                guard entryError == 0 else { throw CorePOSIXError(code: Int32(entryError), path: path + "/" + name) }
                let requiredCommon = UInt32(ATTR_CMN_OBJTYPE) | UInt32(ATTR_CMN_MODTIME) |
                    UInt32(ATTR_CMN_ACCTIME) | UInt32(ATTR_CMN_OWNERID) | UInt32(ATTR_CMN_GRPID) |
                    UInt32(ATTR_CMN_ACCESSMASK) | UInt32(ATTR_CMN_FLAGS) | UInt32(ATTR_CMN_ERROR)
                let hasAllCommon = returned.commonattr & requiredCommon == requiredCommon
                let hasSize = returned.fileattr & UInt32(ATTR_FILE_DATALENGTH) != 0
                if !hasAllCommon || !hasSize {
                    let statResult = name.withCString { Darwin.fstatat(descriptor, $0, &info, AT_SYMLINK_NOFOLLOW) }
                    guard statResult == 0 else { throw CorePOSIXError(code: errno, path: path + "/" + name) }
                }
                guard field <= recordEnd else { throw CorePOSIXError(code: EIO, path: path + "/" + name) }
                items.append(CopyDirectoryItem(name: name, info: info))
                cursor = recordEnd
            }
        }
    }

    private func directoryItems(_ descriptor: Int32, url: URL) throws -> [CopyDirectoryItem] {
        if let bulk = try bulkDirectoryItems(descriptor, path: url.path) { return bulk }
        return try FileManager.default.contentsOfDirectory(atPath: url.path).sorted().map { name in
            var info = stat()
            _ = try statAt(descriptor, name: name, path: filePath(url, name), into: &info)
            return CopyDirectoryItem(name: name, info: info)
        }
    }

    private func filePath(_ parent: URL, _ name: String) -> String { parent.path + "/" + name }

    private func statAt(_ parent: Int32, name: String, path: @autoclosure () -> String, into info: inout stat) throws -> stat {
        let result = name.withCString { Darwin.fstatat(parent, $0, &info, AT_SYMLINK_NOFOLLOW) }
        guard result == 0 else { throw CorePOSIXError(code: errno, path: path()) }
        return info
    }

    private func copySymbolicLinkAt(_ sourceParent: Int32, _ sourceName: String,
                                    _ destinationParent: Int32, _ destinationName: String,
                                    sourceParentURL: URL) throws {
        var capacity = Int(MAXPATHLEN)
        while capacity <= 1_048_576 {
            var target = [CChar](repeating: 0, count: capacity)
            let readCount = sourceName.withCString { name in
                target.withUnsafeMutableBufferPointer { Darwin.readlinkat(sourceParent, name, $0.baseAddress!, $0.count) }
            }
            guard readCount >= 0 else {
                if errno == EINTR { continue }
                throw CorePOSIXError(code: errno, path: filePath(sourceParentURL, sourceName))
            }
            if readCount == capacity {
                capacity *= 2
                continue
            }
            target[readCount] = 0
            let result = destinationName.withCString { name in
                target.withUnsafeBufferPointer { Darwin.symlinkat($0.baseAddress!, destinationParent, name) }
            }
            guard result == 0 else { throw CorePOSIXError(code: errno, path: filePath(sourceParentURL, sourceName)) }
            return
        }
        throw CorePOSIXError(code: ENAMETOOLONG, path: filePath(sourceParentURL, sourceName))
    }

    private func copyNode(_ source: URL, to destination: URL, sourceInfo: stat, streamingBuffer: CopyContext,
                          created: CreatedOutput) throws -> CopiedEntry {
        let sourceParentURL = source.deletingLastPathComponent()
        let destinationParentURL = destination.deletingLastPathComponent()
        let sourceParent = try openDirectory(sourceParentURL)
        defer { _ = Darwin.close(sourceParent) }
        let destinationParent = try openDirectory(destinationParentURL)
        defer { _ = Darwin.close(destinationParent) }
        try requireTransferSource(source, in: sourceParent)
        try requireTransferDestination(destinationParentURL, in: destinationParent)
        streamingBuffer.transfer?.expect(EntryVersion(info: sourceInfo).transferPayloadSize)
        return try copyNodeAt(sourceParent: sourceParent, sourceName: source.lastPathComponent,
                              destinationParent: destinationParent, destinationName: destination.lastPathComponent,
                              sourceParentURL: sourceParentURL, destinationParentURL: destinationParentURL,
                              sourceInfo: sourceInfo, allowClone: true,
                              streamingBuffer: streamingBuffer, created: created, isSelectedRoot: true)
    }

    /// Clones a same-volume directory root from a descriptor that must still be the
    /// scanned source, so a root renamed or replaced during a conflict decision is
    /// never cloned in its place.
    private func cloneDirectoryRoot(_ source: URL, expected: stat, to output: URL, created: CreatedOutput,
                                    contents: StagedEntry.Manifest, forUndo: Bool,
                                    published: inout UndoReceipt.Stamp?) throws -> Bool {
        try requireTransferSource(source)
        let sourceDirectory = try openDirectoryNoFollow(source)
        defer { _ = Darwin.close(sourceDirectory) }
        var opened = stat()
        guard Darwin.fstat(sourceDirectory, &opened) == 0, sameIdentity(opened, expected) else {
            throw OperationFailure.sourceChanged(source.path)
        }
        // The clone takes the folder with everything in it, in one call.
        try requireStagedTree(opened, at: source)
        let destinationParent = try openDirectory(output.deletingLastPathComponent())
        defer { _ = Darwin.close(destinationParent) }
        try requireTransferDestination(output.deletingLastPathComponent(), in: destinationParent)
        // A whole-tree clone has no per-entry creation callbacks. Only the
        // native descriptor operation in a private workshop can issue a receipt.
        // Keep provider, archive delivery and unstaged copies on their original
        // path, without adopting anything from a publicly visible listing.
        if forUndo, capabilities is DarwinFileSystemCapabilities, stagedSources == nil,
           StagedEntry.recording == nil, ExpansionBudget.extraction == nil {
            try OperationAuthority.current?.requireFileChanges()
            if let result = try stageDirectoryClone(sourceDirectory, source: source, parent: destinationParent,
                                                    output: output, created: created, contents: contents,
                                                    published: &published) {
                return result
            }
        }
        try requireTransferDestination(output.deletingLastPathComponent(), in: destinationParent)
        try OperationAuthority.current?.requireFileChanges()
        guard try capabilities.cloneFile(sourceDescriptor: sourceDirectory, source: source,
                                         destinationDirectory: destinationParent,
                                         destinationName: output.lastPathComponent, destination: output) else { return false }
        created.identity = StagedEntry.identity(named: output.lastPathComponent, in: destinationParent)
        if !forUndo { StagedEntry.recordTree(named: output.lastPathComponent, in: destinationParent, into: contents) }
        return true
    }

    @TaskLocal static var beforeCloneSnapshot: (@Sendable (URL) -> Void)?
    @TaskLocal static var beforeClonePublication: (@Sendable (URL, URL) -> Void)?
    @TaskLocal static var afterClonePublication: (@Sendable (URL) -> Void)?

    /// Nil means a private workshop was unavailable. A failed publication
    /// never retries through the unguarded path or replaces an occupied name.
    private func stageDirectoryClone(_ sourceDirectory: Int32, source: URL, parent: Int32,
                                     output: URL, created: CreatedOutput, contents: StagedEntry.Manifest,
                                     published: inout UndoReceipt.Stamp?) throws -> Bool? {
        let folder = output.deletingLastPathComponent()
        let name = StagedEntry.Workshop.namePrefix + UUID().uuidString
        let workURL = folder.appendingPathComponent(name, isDirectory: true)
        guard mkdirat(parent, name, 0o700) == 0 else { return nil }
        let work = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard work >= 0 else { throw Self.stagedEntryKept(at: workURL.path) }
        defer { close(work) }
        var info = stat()
        guard fstat(work, &info) == 0 else { throw Self.stagedEntryKept(at: workURL.path) }
        let stage = StagedEntry.Folder(url: workURL, created: .init(info))
        let staged = workURL.appendingPathComponent("payload", isDirectory: true)
        func removeEmptyWorkshop() throws {
            guard StagedEntry.identity(named: name, in: parent) == stage.created,
                  unlinkat(parent, name, AT_REMOVEDIR) == 0 else { throw Self.stagedEntryKept(at: workURL.path) }
        }
        guard info.st_uid == geteuid(), info.st_mode & 0o7777 == 0o700,
              (try? Self.hasNoExtendedACL(work, path: workURL.path)) == true else {
            try removeEmptyWorkshop()
            return nil
        }
        var before: UndoReceipt.Stamp?
        var verifiedClone: UndoReceipt.CloneProof?
        var cloned = false
        let result: Bool?
        do {
            let original = UndoReceipt.CloneProof()
            let sourceStamp = UndoReceipt.Stamp.read(source, in: sourceDirectory, component: ".", collecting: original)
            try Task.checkCancellation()
            try requireTransferDestination(folder, in: parent)
            guard StagedEntry.identity(named: name, in: parent) == stage.created,
                  StagedEntry.identity(at: workURL) == stage.created else {
                throw Self.stagedEntryKept(at: workURL.path)
            }
            try OperationAuthority.current?.requireFileChanges()
            let start = clock_gettime_nsec_np(CLOCK_REALTIME)
            if try capabilities.cloneFile(sourceDescriptor: sourceDirectory, source: source,
                                          destinationDirectory: work, destinationName: "payload", destination: staged) {
                cloned = true
                Self.beforeCloneSnapshot?(staged)
                let end = clock_gettime_nsec_np(CLOCK_REALTIME)
                guard let identity = StagedEntry.identity(named: "payload", in: work) else {
                    throw Self.stagedEntryKept(at: staged.path)
                }
                if end >= start {
                    let copy = UndoReceipt.CloneProof(manifest: stage.contents, interval: start...end)
                    if let stamp = UndoReceipt.Stamp.read(staged, in: work, collecting: copy),
                       stamp.tree != nil, sourceStamp?.tree != nil, copy.finish() == original.finish() {
                        before = stamp
                        verifiedClone = copy
                    }
                }
                Self.beforeClonePublication?(staged, output)
                try Task.checkCancellation()
                if let before, UndoReceipt.Stamp.read(staged, in: work, created: stage.contents) != before {
                    throw Self.stagedEntryKept(at: staged.path)
                }
                try requireTransferDestination(folder, in: parent)
                guard StagedEntry.identity(named: name, in: parent) == stage.created,
                      StagedEntry.identity(at: workURL) == stage.created,
                      StagedEntry.identity(named: "payload", in: work) == identity else {
                    throw Self.stagedEntryKept(at: staged.path)
                }
                try Task.checkCancellation()
                try OperationAuthority.current?.requireFileChanges()
                guard renameatx_np(work, "payload", parent, output.lastPathComponent, UInt32(RENAME_EXCL)) == 0 else {
                    throw CorePOSIXError(code: errno, path: output.path)
                }
                created.identity = identity
                // Only the root ctime changes on publication. The child
                // identities and versions always come from the private tree.
                if let before, before.tree != nil, fstatat(parent, output.lastPathComponent, &info, AT_SYMLINK_NOFOLLOW) == 0 {
                    let after = UndoReceipt.Stamp(info, tree: before.tree)
                    if before.matchesAfterRename(after) {
                        contents.record(contentsOf: stage.contents)
                        published = after
                    }
                }
                Self.afterClonePublication?(output)
                result = true
            } else {
                result = false
            }
        } catch {
            // A manifest alone cannot distinguish an in-place edit to a file
            // or its resource fork. Never discard an unverifiable payload.
            if cloned {
                guard let before, before.tree != nil, let verifiedClone,
                      UndoReceipt.Stamp.read(staged, in: work, created: stage.contents) == before else {
                    throw Self.stagedEntryKept(at: staged.path)
                }
                throw Self.discardingFolder(stage, after: error, validating: verifiedClone.canRemove) ?? error
            }
            throw Self.discardingFolder(stage, after: error) ?? error
        }
        try removeEmptyWorkshop()
        return result
    }

    /// Copies one entry relative to open parent descriptors and returns the manifest
    /// of what was copied, recording each source entry's state when it was opened,
    /// before any of it was read. With `verifiesIdentity` (a selected root or an entry
    /// a conflict decision was made about) the opened source must still be the scanned
    /// entry; otherwise it must only still have the scanned type.
    @discardableResult
    private func copyNodeAt(
        sourceParent: Int32, sourceName: String, destinationParent: Int32, destinationName: String,
        sourceParentURL: URL, destinationParentURL: URL, sourceInfo: stat?, allowClone: Bool,
        verifiesIdentity: Bool = true,
        streamingBuffer: CopyContext, created: CreatedOutput? = nil, isSelectedRoot: Bool = false
    ) throws -> CopiedEntry {
        let created = created ?? CreatedOutput()
        try streamingBuffer.cancellation.checkMayBegin()
        var discoveredInfo = stat()
        let info = try sourceInfo ?? statAt(sourceParent, name: sourceName,
                                            path: filePath(sourceParentURL, sourceName), into: &discoveredInfo)
        let type = info.st_mode & mode_t(S_IFMT)
        func matchesScan(_ opened: stat) -> Bool {
            verifiesIdentity ? sameIdentity(opened, info) : opened.st_mode & mode_t(S_IFMT) == type
        }
        if type == mode_t(S_IFLNK) {
            var current = stat()
            _ = try statAt(sourceParent, name: sourceName, path: filePath(sourceParentURL, sourceName), into: &current)
            guard matchesScan(current) else { throw OperationFailure.sourceChanged(filePath(sourceParentURL, sourceName)) }
            try requireStaged(current, at: filePath(sourceParentURL, sourceName))
            try copySymbolicLinkAt(sourceParent, sourceName, destinationParent, destinationName,
                                   sourceParentURL: sourceParentURL)
            created.identity = StagedEntry.identity(named: destinationName, in: destinationParent)
            streamingBuffer.contents.record(created.identity)
            return CopiedEntry(info: current, output: created.identity)
        }
        if type == mode_t(S_IFDIR) {
            let source = sourceParentURL.appendingPathComponent(sourceName, isDirectory: true)
            let destination = destinationParentURL.appendingPathComponent(destinationName, isDirectory: true)
            let sourceDirectory = sourceName.withCString { Darwin.openat(sourceParent, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
            guard sourceDirectory >= 0 else { throw CorePOSIXError(code: errno, path: source.path) }
            defer { _ = Darwin.close(sourceDirectory) }
            var opened = stat()
            guard Darwin.fstat(sourceDirectory, &opened) == 0, matchesScan(opened) else {
                throw OperationFailure.sourceChanged(source.path)
            }
            try requireStaged(opened, at: source.path)
            let made = destinationName.withCString { Darwin.mkdirat(destinationParent, $0, 0o700) }
            guard made == 0 else { throw CorePOSIXError(code: errno, path: destination.path) }
            var entry = CopiedEntry(info: opened)
            do {
                let destinationDirectory = destinationName.withCString { Darwin.openat(destinationParent, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
                guard destinationDirectory >= 0 else { throw CorePOSIXError(code: errno, path: destination.path) }
                defer { _ = Darwin.close(destinationDirectory) }
                created.identity = StagedEntry.identity(of: destinationDirectory)
                streamingBuffer.contents.record(created.identity)
                entry.output = created.identity
                let children = try directoryItems(sourceDirectory, url: source)
                let workerResults = copyChildren(Array(children.enumerated()), from: sourceDirectory, to: destinationDirectory,
                                                 source: source, destination: destination, streamingBuffer: streamingBuffer)
                if let error = workerResults.firstFailure() { throw error }
                try streamingBuffer.cancellation.check()
                guard Darwin.fcopyfile(sourceDirectory, destinationDirectory, nil, UInt32(COPYFILE_METADATA)) == 0 else {
                    throw CorePOSIXError(code: errno, path: destination.path)
                }
                entry.children.reserveCapacity(children.count)
                for (index, child) in children.enumerated() {
                    if let copied = workerResults.entry(at: index) { entry.children[child.name] = copied }
                }
            } catch {
                throw CopyFailure(error: error, partialDirectory: destination)
            }
            return entry
        }
        guard type == mode_t(S_IFREG) else {
            throw OperationFailure.unsupportedFileType(filePath(sourceParentURL, sourceName))
        }
        let sourceDescriptor = sourceName.withCString { Darwin.openat(sourceParent, $0, O_RDONLY | O_NOFOLLOW) }
        guard sourceDescriptor >= 0 else { throw CorePOSIXError(code: errno, path: filePath(sourceParentURL, sourceName)) }
        defer { _ = Darwin.close(sourceDescriptor) }
        var opened = stat()
        guard Darwin.fstat(sourceDescriptor, &opened) == 0, matchesScan(opened) else {
            throw OperationFailure.sourceChanged(filePath(sourceParentURL, sourceName))
        }
        if isSelectedRoot { streamingBuffer.transfer?.expect(EntryVersion(info: opened).transferPayloadSize) }
        try requireStaged(opened, at: filePath(sourceParentURL, sourceName))
        if allowClone, operationSettings.cloneEnabled,
           try capabilities.cloneFile(sourceDescriptor: sourceDescriptor, source: sourceParentURL.appendingPathComponent(sourceName),
                                      destinationDirectory: destinationParent, destinationName: destinationName,
                                      destination: destinationParentURL.appendingPathComponent(destinationName)) {
            var outputInfo = stat()
            let output = try? statAt(destinationParent, name: destinationName,
                                     path: filePath(destinationParentURL, destinationName), into: &outputInfo)
            created.identity = output.map(StagedEntry.Identity.init)
            if let output { streamingBuffer.undoVersions?.record(output) }
            streamingBuffer.contents.record(created.identity)
            let size = Int64(output?.st_size ?? opened.st_size)
            if isSelectedRoot { streamingBuffer.transfer?.expect(size) }
            streamingBuffer.transfer?.credit(size)
            streamingBuffer.transfer?.flush()
            return CopiedEntry(info: opened, output: created.identity, copiedPayloadSize: size)
        }
        let size = try copyRegularFile(sourceDescriptor: sourceDescriptor, sourceName: sourceName,
                                       destinationParent: destinationParent, destinationName: destinationName,
                                       sourceParentURL: sourceParentURL, destinationParentURL: destinationParentURL,
                                       sourceInfo: opened, streamingBuffer: streamingBuffer, created: created,
                                       isSelectedRoot: isSelectedRoot)
        return CopiedEntry(info: opened, output: created.identity, copiedPayloadSize: size)
    }

    /// Copies absent children with bounded parallel workers for files and sequential
    /// recursion for directories; copied manifests and failures are recorded by child index.
    private func copyChildren(
        _ children: [(Int, CopyDirectoryItem)], from sourceDirectory: Int32, to destinationDirectory: Int32,
        source: URL, destination: URL, streamingBuffer: CopyContext
    ) -> CopyWorkerResults {
        let workerResults = CopyWorkerResults()
        let fileChildren = children.filter { !isDirectoryInfo($0.1.info) }
        let workQueue = CopyDirectoryWorkQueue(fileChildren)
        let queue = OperationQueue()
        // A budgeted copy checks the space needed for a whole file before writing.
        // Let the next worker measure free space only after that copy has finished.
        let workerLimit = streamingBuffer.extractionLease == nil
            ? copyWorkerCount(sourceDescriptor: sourceDirectory, destinationDescriptor: destinationDirectory) : 1
        let workerCount = min(workerLimit, fileChildren.count)
        queue.maxConcurrentOperationCount = max(1, workerCount)
        for _ in 0..<workerCount {
            queue.addOperation { [self] in
                while !streamingBuffer.cancellation.isCancelled,
                      let (index, child) = workQueue.next() {
                    do {
                        let copied = try copyNodeAt(
                            sourceParent: sourceDirectory, sourceName: child.name,
                            destinationParent: destinationDirectory, destinationName: child.name,
                            sourceParentURL: source, destinationParentURL: destination,
                            sourceInfo: child.info, allowClone: false, verifiesIdentity: false,
                            streamingBuffer: streamingBuffer
                        )
                        workerResults.record(copied, at: index)
                    } catch {
                        if streamingBuffer.cancellation.isCancelled { return }
                        workerResults.record(error, at: index)
                    }
                }
            }
        }
        queue.waitUntilAllOperationsAreFinished()
        for (index, child) in children where isDirectoryInfo(child.info) {
            if streamingBuffer.cancellation.isCancelled { break }
            do {
                let copied = try copyNodeAt(
                    sourceParent: sourceDirectory, sourceName: child.name,
                    destinationParent: destinationDirectory, destinationName: child.name,
                    sourceParentURL: source, destinationParentURL: destination,
                    sourceInfo: child.info, allowClone: false, verifiesIdentity: false, streamingBuffer: streamingBuffer
                )
                workerResults.record(copied, at: index)
            } catch {
                workerResults.record(error, at: index)
            }
        }
        return workerResults
    }

    private func copiedContentMatches(_ source: URL, _ destination: URL) throws -> Bool {
        try Task.checkCancellation()
        let sourceType = try fileStat(source).st_mode & mode_t(S_IFMT)
        let destinationType = try fileStat(destination).st_mode & mode_t(S_IFMT)
        guard sourceType == destinationType else { return false }
        switch sourceType {
        case mode_t(S_IFREG):
            return try Checksums.sha256(of: source).sha256 == Checksums.sha256(of: destination).sha256
        case mode_t(S_IFLNK):
            return try FileManager.default.destinationOfSymbolicLink(atPath: source.path)
                == FileManager.default.destinationOfSymbolicLink(atPath: destination.path)
        case mode_t(S_IFDIR):
            let sourceNames = try FileManager.default.contentsOfDirectory(atPath: source.path).sorted()
            let destinationNames = try FileManager.default.contentsOfDirectory(atPath: destination.path).sorted()
            guard sourceNames == destinationNames else { return false }
            for name in sourceNames {
                guard try copiedContentMatches(source.appendingPathComponent(name),
                                               destination.appendingPathComponent(name)) else { return false }
            }
            return true
        default:
            return false
        }
    }
    private func directoryEntryAlias(_ source: URL, _ destination: URL, sourceInfo: stat) throws -> DirectoryEntryAlias? {
        let destinationInfo = try fileStat(destination)
        guard sourceInfo.st_dev == destinationInfo.st_dev, sourceInfo.st_ino == destinationInfo.st_ino else { return nil }
        let sourceParent = source.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let destinationParent = destination.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let sourceParentInfo = try fileStat(sourceParent)
        let destinationParentInfo = try fileStat(destinationParent)
        guard sourceParentInfo.st_dev == destinationParentInfo.st_dev,
              sourceParentInfo.st_ino == destinationParentInfo.st_ino else { return nil }
        if source.lastPathComponent == destination.lastPathComponent { return .sameName }
        guard !capabilities.isCaseSensitive(at: sourceParent) else { return nil }
        let comparison = source.lastPathComponent.compare(
            destination.lastPathComponent,
            options: [.caseInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
        return comparison == .orderedSame ? .caseOnly : nil
    }

    private func destinationIsInsideDirectory(_ source: URL, _ destination: URL, sourceInfo: stat) throws -> Bool {
        let type = sourceInfo.st_mode & mode_t(S_IFMT)
        guard type == mode_t(S_IFDIR) else { return false }
        let sourceRoot = source.resolvingSymlinksInPath().standardizedFileURL.path
        let destinationParent = destination.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
        let destinationPath = destinationParent.appendingPathComponent(destination.lastPathComponent).standardizedFileURL.path
        return pathIsAtOrBelow(destinationPath, root: sourceRoot, caseSensitive: capabilities.isCaseSensitive(at: source))
    }

    private func renameCaseOnly(_ source: URL, to destination: URL, in directory: Int32? = nil,
                                interactive: InteractiveRenameSource?) throws {
        let temporary = source.deletingLastPathComponent().appendingPathComponent(".wscommander-rename-\(UUID().uuidString)")
        let code = exclusiveMoveError(source, to: temporary, from: directory, to: directory, interactive: interactive)
        if let directory, let interactive, let expected = interactive.localVersion, expected.isRegularFile,
           canRetryRenameOnSMB(code, in: directory) {
            try requireSMBRenameSource(source, in: directory, selection: interactive)
            guard let alias = try? fileStat(destination, in: directory), expected.matches(EntryVersion(info: alias)) else {
                throw InteractiveRenameError.destinationChanged
            }
            let error = Self.interactiveRenameSystem.rename(directory, source.lastPathComponent, destination.lastPathComponent, 0)
            guard error == 0 else { throw CorePOSIXError(code: error, path: destination.path) }
            return
        }
        guard code == 0 else { throw CorePOSIXError(code: code, path: source.path) }
        let moved = (try? fileStat(temporary, in: directory)).map(StagedEntry.Identity.init)
        guard renameExclusive(temporary, to: destination, in: directory) != 0 else { return }
        let destinationError = errno
        // Only the entry that was moved aside gets the name back, and it replaces nothing.
        guard let moved, let current = try? fileStat(temporary, in: directory), StagedEntry.Identity(current) == moved,
              renameExclusive(temporary, to: source, in: directory) == 0 else {
            throw PartialCaseRenameFailure(
                stagingURL: temporary,
                reason: String(localized: "Case-only rename failed (\(String(cString: strerror(destinationError)))) and restoring the original name also failed (\(String(cString: strerror(errno)))).", bundle: .main, comment: "File operation item failure.")
            )
        }
        throw CorePOSIXError(code: destinationError, path: destination.path)
    }

    struct InteractiveRenameSystem: Sendable {
        let isSMB: @Sendable (Int32) -> Bool
        /// Returns zero on success or an errno on failure.
        let rename: @Sendable (Int32, String, String, UInt32) -> Int32
        let readReservation: @Sendable (Int32, inout stat) -> Int32
        let closeReservationReader: @Sendable (Int32) -> Int32

        init(isSMB: @escaping @Sendable (Int32) -> Bool,
             rename: @escaping @Sendable (Int32, String, String, UInt32) -> Int32,
             readReservation: @escaping @Sendable (Int32, inout stat) -> Int32 = { Darwin.fstat($0, &$1) },
             closeReservationReader: @escaping @Sendable (Int32) -> Int32 = { Darwin.close($0) }) {
            self.isSMB = isSMB
            self.rename = rename
            self.readReservation = readReservation
            self.closeReservationReader = closeReservationReader
        }

        static let darwin = Self(isSMB: { directory in
            var mount = statfs()
            guard Darwin.fstatfs(directory, &mount) == 0 else { return false }
            return withUnsafeBytes(of: mount.f_fstypename) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) == "smbfs"
            }
        }, rename: { directory, source, target, flags in
            let result = flags == 0
                ? Darwin.renameat(directory, source, directory, target)
                : Darwin.renameatx_np(directory, source, directory, target, flags)
            return result == 0 ? 0 : errno
        })
    }

    @TaskLocal static var interactiveRenameSystem = InteractiveRenameSystem.darwin
    private static let smbReservationMode: mode_t = 0o600
    // Non-POSIX SMB mounts (Synology, Samba, Windows) synthesize owner-only 0700
    // permissions regardless of the requested 0600 create mode.
    private static let smbAllowedReservationMode: mode_t = mode_t(S_IRWXU)

    private func exclusiveMoveError(_ source: URL, to destination: URL, from: Int32?, to: Int32?,
                                    interactive: InteractiveRenameSource?) -> Int32 {
        if interactive != nil, let from, from == to {
            return Self.interactiveRenameSystem.rename(from, source.lastPathComponent, destination.lastPathComponent, UInt32(RENAME_EXCL))
        }
        return renameExclusive(source, to: destination, in: from, toDirectory: to) == 0 ? 0 : errno
    }

    private func canRetryRenameOnSMB(_ error: Int32, in directory: Int32) -> Bool {
        guard error == ENOTSUP || error == EOPNOTSUPP,
              OperationAuthority.current == nil, protectedLocations == nil else { return false }
        return Self.interactiveRenameSystem.isSMB(directory)
    }

    private func requireSMBRenameSource(_ source: URL, in directory: Int32, selection: InteractiveRenameSource) throws {
        try Task.checkCancellation()
        guard let expected = selection.localVersion, let current = try? fileStat(source, in: directory),
              expected.matches(EntryVersion(info: current)) else { throw InteractiveRenameError.sourceChanged }
    }

    /// SMB's native replacement can remove its target before the server rename fails. Move the
    /// approved occupant aside first, then publish to a reservation. If publication fails, the
    /// old item can only go back to a name we can still reserve.
    private func replaceUsingSMBReservation(_ source: URL, to destination: URL, expected: stat,
                                            in directory: Int32, selection: InteractiveRenameSource) throws -> URL? {
        // smbfs changes the server's Hidden attribute when a rename adds or drops a leading dot.
        let prefix = destination.lastPathComponent.hasPrefix(".") ? "." : ""
        let backup = destination.deletingLastPathComponent()
            .appendingPathComponent("\(prefix)\(InteractiveRenameSource.smbBackupNamePrefix)\(UUID().uuidString)")
        try renameUsingSMBReservation(destination, to: backup, in: directory) {
            try requireSMBRenameSource(source, in: directory, selection: selection)
            guard let occupant = try? fileStat(destination, in: directory), sameContentVersion(occupant, expected) else {
                throw OperationFailure.destinationChanged(destination.path)
            }
        }
        guard let saved = try? fileStat(backup, in: directory), sameIdentity(saved, expected) else {
            throw OperationFailure.stagedFileKept(nil, StagedEntry.kept(at: backup.path))
        }
        do {
            // Renaming can change ctime even without changing the file. Track its new version
            // for cleanup, and keep any update that slipped in while it was being set aside.
            var comparable = saved
            comparable.st_ctimespec = expected.st_ctimespec
            guard sameContentVersion(comparable, expected), saved.st_mode == expected.st_mode, saved.st_flags == expected.st_flags else {
                throw OperationFailure.destinationChanged(destination.path)
            }
            try renameUsingSMBReservation(source, to: destination, in: directory) {
                try requireSMBRenameSource(source, in: directory, selection: selection)
            }
        } catch {
            do {
                try renameUsingSMBReservation(backup, to: destination, in: directory) {
                    guard let current = try? fileStat(backup, in: directory), sameContentVersion(current, saved) else {
                        throw OperationFailure.stagedEntryChanged
                    }
                }
            } catch let restoreError {
                throw OperationFailure.stagedFileKept(
                    "\(error.localizedDescription) \(restoreError.localizedDescription)",
                    String(localized: "The previous destination could not be restored. Check the backup at \(backup.path).", bundle: .main, comment: "SMB rename rollback failure. The placeholder is the backup's full path.")
                )
            }
            throw error
        }
        guard let current = try? fileStat(backup, in: directory), sameContentVersion(current, saved),
              Darwin.unlinkat(directory, backup.lastPathComponent, 0) == 0 else { return backup }
        return nil
    }

    /// Claim a free name with an exclusive create, then let SMB replace only that reservation.
    /// Darwin has no public compare-and-rename call for smbfs. Like the source identity check,
    /// the reservation check and rename are separate syscalls.
    private func renameUsingSMBReservation(_ source: URL, to destination: URL, in directory: Int32,
                                          validateSource: () throws -> Void) throws {
        let name = destination.lastPathComponent
        let writer = Darwin.openat(directory, name, O_WRONLY | O_APPEND | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                                   Self.smbReservationMode)
        guard writer >= 0 else { throw CorePOSIXError(code: errno, path: destination.path) }
        var writerOpen = true
        defer { if writerOpen { _ = Darwin.close(writer) } }

        func readHandle(_ handle: Int32) throws -> stat {
            var info = stat()
            guard Self.interactiveRenameSystem.readReservation(handle, &info) == 0 else {
                throw CorePOSIXError(code: errno, path: destination.path)
            }
            return info
        }

        // Open a fresh read descriptor before taking the creating handle's baseline so
        // smbfs refreshes its vnode attribute cache from the server (macOS's post-create
        // com.apple.macl attachment can advance ctime after the SMB2 CREATE reply).
        func refreshReservationCache() throws {
            let reader = Darwin.openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard reader >= 0 else { throw CorePOSIXError(code: errno, path: destination.path) }
            _ = Darwin.close(reader)
        }

        let marker = Array("WS Commander rename reservation \(UUID().uuidString)\n".utf8)
        let empty: stat
        let emptyPath: stat
        do {
            try refreshReservationCache()
            empty = try readHandle(writer)
            guard isSMBReservation(empty, size: 0),
                  !hasCopyableExtendedAttributes(writer, unsupportedIsEmpty: true),
                  try smbReservationHasNoACL(writer, at: destination) else {
                throw InteractiveRenameError.destinationChanged
            }
            emptyPath = try fileStat(destination, in: directory)
            guard sameIdentity(emptyPath, empty), isSMBReservation(emptyPath, size: 0) else {
                throw InteractiveRenameError.destinationChanged
            }
            let afterEmptyPath = try readHandle(writer)
            // macOS can advance ctime slightly after openat while attaching com.apple.macl
            // before our marker write, so recheck identity, metadata, mtime, xattrs, and ACLs.
            guard isSMBReservation(afterEmptyPath, size: 0),
                  sameSMBReservationMetadata(afterEmptyPath, empty),
                  afterEmptyPath.st_mtimespec.tv_sec == empty.st_mtimespec.tv_sec,
                  afterEmptyPath.st_mtimespec.tv_nsec == empty.st_mtimespec.tv_nsec,
                  !hasCopyableExtendedAttributes(writer, unsupportedIsEmpty: true),
                  try smbReservationHasNoACL(writer, at: destination) else {
                throw InteractiveRenameError.destinationChanged
            }
            // This app's write uses the creating handle in append mode. Other SMB clients
            // can still write independently, so verification requires exactly our marker.
            let written = marker.withUnsafeBytes { Darwin.write(writer, $0.baseAddress, $0.count) }
            guard written == marker.count, Darwin.fsync(writer) == 0 else {
                throw CorePOSIXError(code: written >= 0 && written != marker.count ? EIO : errno, path: destination.path)
            }
            let writtenHandle = try readHandle(writer)
            // Our write can change size, mtime and ctime. Require the other metadata to
            // match the freshly created file before accepting a new version.
            guard isSMBReservation(writtenHandle, size: marker.count), sameSMBReservationMetadata(writtenHandle, empty),
                  !hasCopyableExtendedAttributes(writer, unsupportedIsEmpty: true),
                  try smbReservationHasNoACL(writer, at: destination) else {
                throw InteractiveRenameError.destinationChanged
            }
            // Close the write handle before verifying the marker so SMB2 CLOSE commits the
            // server's final write/change times immediately instead of letting a delayed
            // write-time update fire mid-verification.
            writerOpen = false
            guard Darwin.close(writer) == 0 else {
                throw CorePOSIXError(code: errno, path: destination.path)
            }
        } catch {
            throw OperationFailure.stagedFileKept(error.localizedDescription, StagedEntry.kept(at: destination.path))
        }

        let heldDescriptor = Darwin.openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard heldDescriptor >= 0 else {
            throw OperationFailure.stagedFileKept(CorePOSIXError(code: errno, path: destination.path).localizedDescription,
                                                  StagedEntry.kept(at: destination.path))
        }
        defer { _ = Darwin.close(heldDescriptor) }

        func descriptorIsUnchanged(_ expected: stat) -> Bool {
            guard let current = try? readHandle(heldDescriptor) else { return false }
            return sameSMBReservation(current, expected)
        }

        func namedVersion() throws -> stat {
            let namedDescriptor = Darwin.openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard namedDescriptor >= 0 else { throw CorePOSIXError(code: errno, path: destination.path) }
            defer { _ = Self.interactiveRenameSystem.closeReservationReader(namedDescriptor) }

            var info = stat()
            guard Darwin.fstat(namedDescriptor, &info) == 0,
                  sameIdentity(info, empty), isSMBReservation(info, size: marker.count) else {
                throw InteractiveRenameError.destinationChanged
            }
            var contents = [UInt8](repeating: 0, count: marker.count)
            let size = contents.withUnsafeMutableBytes { Darwin.read(namedDescriptor, $0.baseAddress, $0.count) }
            var afterRead = stat()
            guard size == marker.count, contents == marker,
                  !hasCopyableExtendedAttributes(namedDescriptor, unsupportedIsEmpty: true),
                  try smbReservationHasNoACL(namedDescriptor, at: destination),
                  Darwin.fstat(namedDescriptor, &afterRead) == 0,
                  sameSMBReservation(afterRead, info) else { throw InteractiveRenameError.destinationChanged }
            return afterRead
        }

        func pathIsUnchanged(_ expected: stat) -> Bool {
            guard let path = try? fileStat(destination, in: directory) else { return false }
            return sameSMBReservation(path, expected)
        }

        var reservation: (handle: stat, reader: stat, path: stat)?
        do {
            let named = try namedVersion()
            let opened = try readHandle(heldDescriptor)
            guard isSMBReservation(opened, size: marker.count), sameSMBReservationMetadata(opened, empty),
                  !hasCopyableExtendedAttributes(heldDescriptor, unsupportedIsEmpty: true),
                  try smbReservationHasNoACL(heldDescriptor, at: destination) else {
                throw InteractiveRenameError.destinationChanged
            }
            let path = try fileStat(destination, in: directory)
            guard sameSMBReservationMetadata(path, emptyPath), isSMBReservation(path, size: marker.count),
                  descriptorIsUnchanged(opened) else {
                throw InteractiveRenameError.destinationChanged
            }
            reservation = (opened, named, path)

            guard descriptorIsUnchanged(opened), let current = try? namedVersion(),
                  sameSMBReservation(current, named) else {
                throw InteractiveRenameError.destinationChanged
            }
            try validateSource()
            guard pathIsUnchanged(path) else { throw InteractiveRenameError.destinationChanged }
            let error = Self.interactiveRenameSystem.rename(directory, source.lastPathComponent, name, 0)
            guard error == 0 else { throw CorePOSIXError(code: error, path: destination.path) }
        } catch let renameError {
            // smbfs may already have removed the reservation. Remove it only while it
            // still has the version we created, leaving any competing entry in place.
            let current: stat
            do { current = try namedVersion() }
            catch let lookup as CorePOSIXError where lookup.code == ENOENT && reservation != nil { throw renameError }
            catch {
                throw OperationFailure.stagedFileKept(renameError.localizedDescription, StagedEntry.kept(at: destination.path))
            }
            guard let reservation, descriptorIsUnchanged(reservation.handle), sameSMBReservation(current, reservation.reader),
                  pathIsUnchanged(reservation.path) else {
                throw OperationFailure.stagedFileKept(renameError.localizedDescription, StagedEntry.kept(at: destination.path))
            }
            guard Darwin.unlinkat(directory, name, 0) == 0 else {
                throw OperationFailure.stagedFileKept(renameError.localizedDescription, Self.stagedFileRemains(at: destination.path))
            }
            throw renameError
        }
    }

    private func isSMBReservation(_ info: stat, size: Int) -> Bool {
        // A umask can narrow 0600, and non-POSIX SMB mounts synthesize owner-only 0700.
        // Group, other, or special mode bits cannot be vouched for as a private reservation.
        let unexpectedMode = info.st_mode & 0o7777 & ~Self.smbAllowedReservationMode
        return unexpectedMode == 0 && EntryVersion(info: info).isRegularFile
            && info.st_ino != 0 && info.st_size == size && info.st_nlink == 1
    }

    private func sameSMBReservation(_ current: stat, _ expected: stat) -> Bool {
        sameSMBReservationMetadata(current, expected) && sameContentVersion(current, expected)
    }

    private func sameSMBReservationMetadata(_ current: stat, _ expected: stat) -> Bool {
        current.st_nlink == expected.st_nlink && EntryVersion(info: current).matchesIdentity(EntryVersion(info: expected))
            && current.st_mode == expected.st_mode
            && current.st_uid == expected.st_uid && current.st_gid == expected.st_gid && current.st_flags == expected.st_flags
    }

    private func smbReservationHasNoACL(_ descriptor: Int32, at url: URL) throws -> Bool {
        try Self.hasNoExtendedACL(descriptor, path: url.path)
    }

    static func hasNoExtendedACL(_ descriptor: Int32, path: @autoclosure () -> String) throws -> Bool {
        guard let acl = Darwin.acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) else {
            let code = errno
            if code == ENOENT || code == ENOTSUP || code == EOPNOTSUPP { return true }
            throw CorePOSIXError(code: code, path: path())
        }
        defer { Darwin.acl_free(UnsafeMutableRawPointer(acl)) }
        // SMB can expose inherited or translated ACL entries on a new file. The
        // first snapshot cannot establish that those entries came from the create.
        var entry: acl_entry_t?
        if Darwin.acl_get_entry(acl, ACL_FIRST_ENTRY.rawValue, &entry) == 0 { return false }
        guard errno == EINVAL, Darwin.acl_valid(acl) == 0 else {
            throw CorePOSIXError(code: errno, path: path())
        }
        var flags: acl_flagset_t?
        guard Darwin.acl_get_flagset_np(UnsafeMutableRawPointer(acl), &flags) == 0, let flags else {
            throw CorePOSIXError(code: errno, path: path())
        }
        return Darwin.acl_get_flag_np(flags, ACL_FLAG_DEFER_INHERIT) == 0
            && Darwin.acl_get_flag_np(flags, ACL_FLAG_NO_INHERIT) == 0
    }

    private func renameExclusive(_ source: URL, to destination: URL, in directory: Int32? = nil,
                                 toDirectory: Int32? = nil) -> Int32 {
        if let directory {
            return source.lastPathComponent.withCString { sourceName in
                destination.lastPathComponent.withCString { destinationName in
                    Darwin.renameatx_np(directory, sourceName, toDirectory ?? directory, destinationName, UInt32(RENAME_EXCL))
                }
            }
        }
        return source.withUnsafeFileSystemRepresentation { sourcePath -> Int32 in
            guard let sourcePath else { return -1 }
            return destination.withUnsafeFileSystemRepresentation { destinationPath -> Int32 in
                guard let destinationPath else { return -1 }
                return Darwin.renamex_np(sourcePath, destinationPath, UInt32(RENAME_EXCL))
            }
        }
    }

    private func pathIsAtOrBelow(_ path: String, root: String, caseSensitive: Bool) -> Bool {
        if root == "/" { return path.hasPrefix("/") }
        if caseSensitive {
            return path == root || path.hasPrefix(root + "/")
        }
        let candidate = path as NSString
        let rootRange = candidate.range(of: root, options: [.anchored, .caseInsensitive], range: NSRange(location: 0, length: candidate.length), locale: Locale(identifier: "en_US_POSIX"))
        guard rootRange.location == 0 else { return false }
        if rootRange.length == candidate.length { return true }
        return candidate.substring(with: NSRange(location: rootRange.length, length: 1)) == "/"
    }

    private func copyRegularFile(
        sourceDescriptor: Int32, sourceName: String, destinationParent: Int32, destinationName: String,
        sourceParentURL: URL, destinationParentURL: URL, sourceInfo: stat,
        streamingBuffer: CopyContext, created: CreatedOutput, isSelectedRoot: Bool
    ) throws -> Int64 {
        try streamingBuffer.cancellation.check()
        let verifyStream = sourceInfo.st_size > 64 * 1024 && streamingBuffer.undoVersions != nil
        let destinationDescriptor = destinationName.withCString {
            Darwin.openat(destinationParent, $0, (verifyStream ? O_RDWR : O_WRONLY) | O_CREAT | O_EXCL | O_NOFOLLOW, sourceInfo.st_mode & 0o7777)
        }
        guard destinationDescriptor >= 0 else { throw CorePOSIXError(code: errno, path: filePath(destinationParentURL, destinationName)) }
        created.identity = StagedEntry.identity(of: destinationDescriptor)
        streamingBuffer.contents.record(created.identity)
        var keepOutput = false
        var streamed: CopyFileProgressContext?
        let deliveryLease = streamingBuffer.extractionLease?.leaseForDelivery()
        defer {
            // An unfinished file is removed while its name still holds the file that was created here.
            if !keepOutput {
                StagedEntry.unlink(destinationName, in: destinationParent, createdBy: destinationDescriptor)
                if let streamed { streamingBuffer.transfer?.discard(streamed.bytesReported) }
            }
            _ = Darwin.close(destinationDescriptor)
            withExtendedLifetime(deliveryLease) {}
        }
        try deliveryLease?.admit(Int(clamping: sourceInfo.st_size), into: destinationDescriptor)

        func outputSize() -> Int64 {
            // A source can change length after it is opened. Count what reached the destination.
            var info = stat()
            let haveInfo = Darwin.fstat(destinationDescriptor, &info) == 0
            if haveInfo && keepOutput { streamingBuffer.undoVersions?.record(info) }
            let size = Int64(haveInfo ? info.st_size : sourceInfo.st_size)
            if isSelectedRoot { streamingBuffer.transfer?.expect(size) }
            return size
        }

        if sourceInfo.st_size <= 64 * 1024 {
            let hasUserXattrs = hasCopyableExtendedAttributes(sourceDescriptor)
            let acl = Darwin.acl_get_fd_np(sourceDescriptor, ACL_TYPE_EXTENDED)
            if let acl { Darwin.acl_free(UnsafeMutableRawPointer(acl)) }
            if hasUserXattrs || acl != nil {
                guard Darwin.fcopyfile(sourceDescriptor, destinationDescriptor, nil,
                                       UInt32(COPYFILE_DATA | COPYFILE_METADATA)) == 0 else {
                    throw CorePOSIXError(code: errno, path: filePath(destinationParentURL, destinationName))
                }
            } else {
                guard Darwin.fcopyfile(sourceDescriptor, destinationDescriptor, nil, UInt32(COPYFILE_DATA)) == 0 else {
                    throw CorePOSIXError(code: errno, path: filePath(destinationParentURL, destinationName))
                }
                applyStatMetadata(sourceInfo, from: sourceDescriptor, to: destinationDescriptor)
            }
            keepOutput = true
            let size = outputSize()
            streamingBuffer.transfer?.report(bytesCopied: size)
            return size
        }
        var preallocation = fstore_t()
        preallocation.fst_flags = UInt32(F_ALLOCATECONTIG)
        preallocation.fst_posmode = F_PEOFPOSMODE
        preallocation.fst_offset = 0
        preallocation.fst_length = sourceInfo.st_size
        if Darwin.fcntl(destinationDescriptor, F_PREALLOCATE, &preallocation) != 0 {
            preallocation.fst_flags = UInt32(F_ALLOCATEALL)
            _ = Darwin.fcntl(destinationDescriptor, F_PREALLOCATE, &preallocation)
        }
        _ = Darwin.fcntl(sourceDescriptor, F_NOCACHE, 1)
        _ = Darwin.fcntl(destinationDescriptor, F_NOCACHE, 1)

        guard let copyState = Darwin.copyfile_state_alloc() else {
            throw CorePOSIXError(code: ENOMEM, path: filePath(destinationParentURL, destinationName))
        }
        defer { _ = Darwin.copyfile_state_free(copyState) }
        let callbackContext = CopyFileProgressContext(
            isCancelled: { streamingBuffer.cancellation.isCancelled },
            progress: { streamingBuffer.transfer?.report(bytesCopied: $0) }
        )
        streamed = callbackContext
        let callbackPointer = unsafeBitCast(copyfileProgressCallback, to: UnsafeRawPointer.self)
        let callbackStatus = Darwin.copyfile_state_set(copyState, UInt32(COPYFILE_STATE_STATUS_CB), callbackPointer)
        let contextPointer = Unmanaged.passUnretained(callbackContext).toOpaque()
        let contextStatus = Darwin.copyfile_state_set(copyState, UInt32(COPYFILE_STATE_STATUS_CTX), contextPointer)
        guard callbackStatus == 0, contextStatus == 0 else {
            throw CorePOSIXError(code: errno, path: filePath(destinationParentURL, destinationName))
        }
        let copied = Darwin.fcopyfile(sourceDescriptor, destinationDescriptor, copyState, UInt32(COPYFILE_DATA))
        if streamingBuffer.cancellation.isCancelled { throw CancellationError() }
        guard copied == 0 else { throw CorePOSIXError(code: errno, path: filePath(destinationParentURL, destinationName)) }
        let size = outputSize()
        callbackContext.report(totalBytes: size)
        try streamingBuffer.cancellation.check()
        guard Darwin.fcopyfile(sourceDescriptor, destinationDescriptor, nil, UInt32(COPYFILE_METADATA)) == 0 else {
            throw CorePOSIXError(code: errno, path: filePath(destinationParentURL, destinationName))
        }
        keepOutput = true
        streamingBuffer.undoVersions?.verifyStream(from: sourceDescriptor, expected: sourceInfo, to: destinationDescriptor)
        streamingBuffer.transfer?.discard(callbackContext.bytesReported - size)
        return size
    }

    private func hasCopyableExtendedAttributes(_ descriptor: Int32, unsupportedIsEmpty: Bool = false) -> Bool {
        withUnsafeTemporaryAllocation(of: CChar.self, capacity: 512) { names in
            let nameSize = Darwin.flistxattr(descriptor, names.baseAddress, names.count, 0)
            guard nameSize >= 0 else { return !(unsupportedIsEmpty && (errno == ENOTSUP || errno == EOPNOTSUPP)) }
            if nameSize == 0 { return false }

            // macOS automatically attaches these system-managed attributes (provenance
            // and TCC/MACL access tokens on protected or network volumes); the OS manages
            // them per file rather than as copyable user metadata.
            let bytes = UnsafeRawBufferPointer(start: names.baseAddress, count: nameSize)
            guard bytes.last == 0 else { return true }
            var start = 0
            while start < nameSize {
                guard let end = bytes[start..<nameSize].firstIndex(of: 0), end > start else { return true }
                let name = String(decoding: bytes[start..<end], as: UTF8.self)
                if name != "com.apple.provenance" && name != "com.apple.macl" { return true }
                start = end + 1
            }
            return false
        }
    }

    private func applyStatMetadata(_ sourceInfo: stat, from sourceDescriptor: Int32, to destinationDescriptor: Int32) {
        // COPYFILE_STAT copies owner, mode, access/modification times (with
        // nanosecond precision), and supported BSD flags. It does not copy birthtime.
        _ = Darwin.fchown(destinationDescriptor, sourceInfo.st_uid, sourceInfo.st_gid)

        var mode = sourceInfo.st_mode & 0o7777
        if mode & mode_t(S_ISUID | S_ISGID) != 0 {
            var sourceVolume = statfs()
            var destinationVolume = statfs()
            let sourceNoSetID = Darwin.fstatfs(sourceDescriptor, &sourceVolume) == 0
                && sourceVolume.f_flags & UInt32(MNT_NOSUID) != 0
            let destinationNoSetID = Darwin.fstatfs(destinationDescriptor, &destinationVolume) == 0
                && destinationVolume.f_flags & UInt32(MNT_NOSUID) != 0
            if sourceNoSetID || destinationNoSetID { mode &= ~mode_t(S_ISUID | S_ISGID) }
        }
        _ = Darwin.fchmod(destinationDescriptor, mode)

        var attributes = attrlist()
        attributes.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_MODTIME | ATTR_CMN_ACCTIME)
        var times = (modification: sourceInfo.st_mtimespec, access: sourceInfo.st_atimespec)
        _ = Darwin.fsetattrlist(destinationDescriptor, &attributes, &times, MemoryLayout.size(ofValue: times), 0)

        let omittedFlags = UInt32(UF_TRACKED | SF_RESTRICTED | SF_NOUNLINK | UF_DATAVAULT)
        let copiedFlags = sourceInfo.st_flags & ~omittedFlags
        if copiedFlags != 0 { _ = Darwin.fchflags(destinationDescriptor, copiedFlags) }
        if copiedFlags & UInt32(UF_COMPRESSED) != 0
            && copiedFlags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND) == 0 {
            _ = Darwin.fsetattrlist(destinationDescriptor, &attributes, &times, MemoryLayout.size(ofValue: times), 0)
        }
    }

    private func makeDirectory(_ url: URL, mode: mode_t) throws {
        let result = url.withUnsafeFileSystemRepresentation { path in path.map { Darwin.mkdir($0, mode) } ?? -1 }
        guard result == 0 else { throw CorePOSIXError(code: errno, path: url.path) }
    }



    /// Removes what `entry` records as copied from `name` inside `parent`, without
    /// resolving paths or following symbolic links. A file or link is unlinked only
    /// while its identity, size, and modification and change times still match the
    /// state it was copied in; a directory only when it is still the copied directory,
    /// after its recorded children, and only by `rmdir`, so anything added or changed
    /// during the move stays. Paths kept for that reason are appended to `retained`.
    /// Unlinking one name of a hard-linked file changes the shared inode's change time,
    /// so `hardLinks` records what this move's own unlinks did to it (see
    /// `HardLinkRemovals`).
    ///
    /// The removal works on folders it holds open, so with `protecting` (automation API
    /// operations) each of them is asked where it is now before every entry taken out of it
    /// (`validateHeldSource`): a folder moved onto a protected location while it is being
    /// emptied, with its old path created again, would otherwise be emptied there. `checkParent`
    /// is that question for `parent`, asked directly before `name` is unlinked or removed. A
    /// folder is removed only while its name still is the folder that was emptied, so a folder
    /// that took its place stays. A tiny window between the final check and the unlink is irreducible.
    private func removeCopiedEntry(_ entry: CopiedEntry, named name: String, in parent: Int32, url: @autoclosure () -> URL,
                                   retained: inout [String], hardLinks: inout HardLinkRemovals,
                                   protecting protectedLocations: HeldFolderProtection?,
                                   checkParent: () throws -> Void = {}) throws {
        try Task.checkCancellation()
        var current = stat()
        guard name.withCString({ Darwin.fstatat(parent, $0, &current, AT_SYMLINK_NOFOLLOW) }) == 0 else {
            if errno == ENOENT { return }
            throw CorePOSIXError(code: errno, path: url().path)
        }
        guard sameIdentity(current, entry.info) else {
            retained.append(url().path)
            return
        }
        guard isDirectoryInfo(current) else {
            guard sameContentVersion(current, entry.info)
                    || hardLinks.changedOnlyByOwnUnlinks(current: current, copied: entry.info) else {
                retained.append(url().path)
                return
            }
            // Another name keeps a hard-linked file's inode alive; a descriptor observes
            // the change time our unlink gives it, so that name can still be matched.
            let observer = current.st_nlink > 1 && current.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG)
                ? name.withCString { Darwin.openat(parent, $0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC) } : -1
            defer { if observer >= 0 { _ = Darwin.close(observer) } }
            try checkParent()
            guard name.withCString({ Darwin.unlinkat(parent, $0, 0) }) == 0 else {
                throw CorePOSIXError(code: errno, path: url().path)
            }
            var afterUnlink = stat()
            if observer >= 0, Darwin.fstat(observer, &afterUnlink) == 0, sameIdentity(afterUnlink, current) {
                hardLinks.record(unlinked: current, afterUnlink: afterUnlink)
            }
            return
        }
        let url = url()
        let directory = name.withCString { Darwin.openat(parent, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
        guard directory >= 0 else { throw CorePOSIXError(code: errno, path: url.path) }
        defer { _ = Darwin.close(directory) }
        var opened = stat()
        guard Darwin.fstat(directory, &opened) == 0, sameIdentity(opened, entry.info) else {
            retained.append(url.path)
            return
        }
        let retainedBefore = retained.count
        // Asked before every entry: the operation's permission, and where this folder is now.
        let authority = OperationAuthority.current
        let checkDirectory = {
            try authority?.requireFileChanges()
            if let protectedLocations { try validateHeldSource(directory, at: url, protecting: protectedLocations) }
        }
        for (childName, child) in entry.children {
            try removeCopiedEntry(child, named: childName, in: directory, url: url.appendingPathComponent(childName),
                                  retained: &retained, hardLinks: &hardLinks, protecting: protectedLocations,
                                  checkParent: checkDirectory)
        }
        try checkDirectory()
        try checkParent()
        // The name must still be the folder that was emptied: one that took its place stays.
        guard name.withCString({ Darwin.fstatat(parent, $0, &current, AT_SYMLINK_NOFOLLOW) }) == 0, sameIdentity(current, opened) else {
            if retained.count == retainedBefore { retained.append(url.path) }
            return
        }
        guard name.withCString({ Darwin.unlinkat(parent, $0, AT_REMOVEDIR) }) == 0 else {
            let code = errno
            guard code == ENOTEMPTY || code == EEXIST else { throw CorePOSIXError(code: code, path: url.path) }
            // Report the directory itself only when it holds entries that were never copied.
            if retained.count == retainedBefore { retained.append(url.path) }
            return
        }
    }

    private func pathExists(_ url: URL) -> Bool {
        (try? fileStat(url)) != nil
    }
}

// MARK: - Directory merge

extension LocalFileOperations {
    private final class MergeState: @unchecked Sendable {
        var transferred = 0
        var skipped = 0
        var failures: [String] = []
        /// Staged replacements that could not be removed; reported also when the merge is cancelled.
        var leftovers: [String] = []
        /// Source paths a move kept because they changed or appeared after they were copied.
        var retained: [String] = []
        var hardLinks = HardLinkRemovals()
    }

    private struct MergeContext {
        let isMove: Bool
        let sameVolume: Bool
        /// The source is an iCloud item; reads run inside file coordination.
        let coordinatesReads: Bool
        let copy: CopyContext
        let state: MergeState
        let resolve: @Sendable (FileConflict) async -> ConflictResolution
        /// Called before every step that takes an entry out of a held source folder (automation
        /// API moves): throws unless that folder is still at its path and is not a protected location.
        let checkSource: (_ directory: Int32, _ url: URL) throws -> Void
        /// The locations `checkSource` asks about; the removal of a copied subfolder asks the
        /// same of every folder it holds open below the merged one.
        let protectedLocations: HeldFolderProtection?
    }

    /// Merges a directory into an existing directory: absent entries are transferred,
    /// directory pairs recurse, and only non-directory clashes reach the conflict
    /// resolver. Destination-only entries are never removed. Every source and
    /// destination directory is held open by descriptor, so a path renamed or replaced
    /// while a decision is pending is never mistaken for the scanned entry. A move
    /// removes only what the copy manifest records as transferred and still unchanged,
    /// and removes directories only by `rmdir`; anything else stays and is reported.
    private func mergeDirectory(
        _ source: URL, sourceInfo: stat, into destination: URL, isMove: Bool,
        resolveConflict: @escaping @Sendable (FileConflict) async -> ConflictResolution,
        transfer: CopyProgressThrottle?
    ) async -> FileOperationItemResult {
        let state = MergeState()
        let copy = CopyContext(transfer: transfer)
        do {
            try Task.checkCancellation()
            let sameVolume = try isMove
                && capabilities.volumeIdentifier(for: source) == capabilities.volumeIdentifier(for: destination)
            let coordinatesReads = UbiquitousTransferPolicy.requiresCoordination(isUbiquitous: isUbiquitousSource(source))
            if coordinatesReads { try FileManager.default.startDownloadingUbiquitousItem(at: source) }
            let sourceDirectory = try openDirectoryNoFollow(source)
            defer { _ = Darwin.close(sourceDirectory) }
            let destinationDirectory = try openDirectoryNoFollow(destination)
            defer { _ = Darwin.close(destinationDirectory) }
            var opened = stat()
            guard Darwin.fstat(sourceDirectory, &opened) == 0, sameIdentity(opened, sourceInfo) else {
                throw OperationFailure.sourceChanged(source.path)
            }
            try requireStaged(opened, at: source.path)
            let protected = isMove ? protectedLocations.map(HeldFolderProtection.init) : nil
            try protected?.locations.validate(source)
            let context = MergeContext(isMove: isMove, sameVolume: sameVolume, coordinatesReads: coordinatesReads,
                                       copy: copy, state: state, resolve: resolveConflict,
                                       checkSource: { directory, url in
                                           try OperationAuthority.current?.requireFileChanges()
                                           if let protected { try validateHeldSource(directory, at: url, protecting: protected) }
                                       }, protectedLocations: protected)
            try await withTaskCancellationHandler {
                try await mergeContents(of: source, sourceDirectory, into: destination, destinationDirectory, context: context)
            } onCancel: {
                copy.cancellation.cancel()
            }
            transfer?.flush()
            try context.checkSource(sourceDirectory, source)
            if isMove && !removeEmptySourceDirectory(source, expected: sourceInfo) && state.skipped == 0
                && state.retained.isEmpty {
                // Nothing was skipped, so the source root holds entries that appeared during the move.
                state.retained.append(source.path)
            }
        } catch is CancellationError {
            return FileOperationItemResult(source: source, destination: destination,
                                          outcome: state.leftovers.first.map(FileOperationOutcome.failed) ?? .cancelled)
        } catch {
            state.failures.append(error.localizedDescription)
        }
        if Task.isCancelled {
            return FileOperationItemResult(source: source, destination: destination,
                                          outcome: state.leftovers.first.map(FileOperationOutcome.failed) ?? .cancelled)
        }
        let outcome: FileOperationOutcome
        if let failure = state.leftovers.first ?? state.failures.first {
            outcome = .failed(failure)
        } else if let kept = state.retained.first {
            outcome = .partialOutput(destination, OperationFailure.sourceItemsRetained(kept).localizedDescription)
        } else if state.transferred == 0 && state.skipped > 0 {
            outcome = .skipped
        } else {
            outcome = .completed
        }
        return FileOperationItemResult(source: source, destination: destination, outcome: outcome)
    }

    private func mergeContents(of source: URL, _ sourceDirectory: Int32,
                               into destination: URL, _ destinationDirectory: Int32,
                               context: MergeContext) async throws {
        try context.copy.cancellation.checkMayBegin()
        let children = try readingSource(source, context) { try directoryItems(sourceDirectory, url: source) }
        var absent: [(Int, CopyDirectoryItem)] = []
        var clashes: [(CopyDirectoryItem, stat)] = []
        var merges: [CopyDirectoryItem] = []
        for (index, child) in children.enumerated() {
            var existing = stat()
            if child.name.withCString({ Darwin.fstatat(destinationDirectory, $0, &existing, AT_SYMLINK_NOFOLLOW) }) == 0 {
                if isDirectoryInfo(child.info) && isDirectoryInfo(existing) {
                    merges.append(child)
                } else {
                    clashes.append((child, existing))
                }
            } else if errno == ENOENT {
                absent.append((index, child))
            } else {
                throw CorePOSIXError(code: errno, path: filePath(destination, child.name))
            }
        }
        // Keep Both names avoid existing destination entries and every name this
        // directory's source entries will still write there.
        var reservedNames = Set(children.map { foldedName($0.name) })

        // Ask about clashes first so decisions precede bulk work in this directory.
        for (child, scanned) in clashes {
            var existing = scanned
            var askedAgain = 0
            // Asked again when the destination is no longer what a Replace answer was given for.
            question: while true {
                try context.copy.cancellation.check()
                let childSource = source.appendingPathComponent(child.name)
                let childDestination = destination.appendingPathComponent(child.name)
                let conflict = FileConflict(source: childSource, destination: childDestination,
                                            sourceInfo: ConflictItemInfo(child.info),
                                            destinationInfo: ConflictItemInfo(existing), isAskedAgain: askedAgain > 0)
                switch await context.resolve(conflict) {
                case .skip, .skipAll:
                    context.state.skipped += 1
                case .cancelRemaining:
                    throw CancellationError()
                case .keepBoth, .keepBothAll:
                    let name = ConflictNaming.keepBothName(for: child.name, isDirectory: isDirectoryInfo(child.info)) { candidate in
                        var taken = stat()
                        return reservedNames.contains(foldedName(candidate))
                            || candidate.withCString { Darwin.fstatat(destinationDirectory, $0, &taken, AT_SYMLINK_NOFOLLOW) } == 0
                    }
                    reservedNames.insert(foldedName(name))
                    try transferChild(child, as: name, from: sourceDirectory, source: source,
                                      to: destinationDirectory, destination: destination, context: context)
                case .replace, .replaceAll, .replaceAllOlder:
                    if conflict.isTypeMismatch {
                        context.state.failures.append(String(localized: "\(childDestination.path): \(OperationFailure.typeMismatch.localizedDescription)", bundle: .main, comment: "File operation item failure."))
                    } else {
                        let replacement = try replaceChild(child, replacing: existing, from: sourceDirectory, source: source,
                                                           to: destinationDirectory, destination: destination, context: context,
                                                           mayAskAgain: askedAgain < Self.repeatedQuestions)
                        if replacement == .settled { break }
                        if replacement == .destinationChanged { askedAgain += 1 }
                        if child.name.withCString({ Darwin.fstatat(destinationDirectory, $0, &existing, AT_SYMLINK_NOFOLLOW) }) == 0 {
                            continue question
                        }
                        guard errno == ENOENT else { throw CorePOSIXError(code: errno, path: childDestination.path) }
                        // Nothing has the name any more, so nothing is replaced.
                        try transferChild(child, as: child.name, from: sourceDirectory, source: source,
                                          to: destinationDirectory, destination: destination, context: context)
                    }
                }
                break
            }
        }

        if context.isMove && context.sameVolume {
            for (_, child) in absent {
                try transferChild(child, as: child.name, from: sourceDirectory, source: source,
                                  to: destinationDirectory, destination: destination, context: context)
            }
        } else if !absent.isEmpty {
            let results = try readingSource(source, context) {
                copyChildren(absent, from: sourceDirectory, to: destinationDirectory,
                             source: source, destination: destination, streamingBuffer: context.copy)
            }
            try context.copy.cancellation.check()
            for (index, child) in absent {
                if let error = results.failure(at: index) {
                    context.state.failures.append(error.localizedDescription)
                    continue
                }
                guard let copied = results.entry(at: index) else { continue }
                try finishCopiedChild(child, copied: copied, output: destination.appendingPathComponent(child.name),
                                      from: sourceDirectory, source: source, context: context)
            }
        }

        for child in merges {
            try context.copy.cancellation.check()
            let childSource = source.appendingPathComponent(child.name, isDirectory: true)
            let childDestination = destination.appendingPathComponent(child.name, isDirectory: true)
            let childSourceDirectory = child.name.withCString { Darwin.openat(sourceDirectory, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
            guard childSourceDirectory >= 0 else {
                context.state.failures.append(CorePOSIXError(code: errno, path: childSource.path).localizedDescription)
                continue
            }
            defer { _ = Darwin.close(childSourceDirectory) }
            var opened = stat()
            guard Darwin.fstat(childSourceDirectory, &opened) == 0, sameIdentity(opened, child.info) else {
                context.state.failures.append(OperationFailure.sourceChanged(childSource.path).localizedDescription)
                continue
            }
            do { try requireStaged(opened, at: childSource.path) } catch {
                context.state.failures.append(error.localizedDescription)
                continue
            }
            let childDestinationDirectory = child.name.withCString { Darwin.openat(destinationDirectory, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
            guard childDestinationDirectory >= 0 else {
                context.state.failures.append(CorePOSIXError(code: errno, path: childDestination.path).localizedDescription)
                continue
            }
            defer { _ = Darwin.close(childDestinationDirectory) }
            try await mergeContents(of: childSource, childSourceDirectory,
                                    into: childDestination, childDestinationDirectory, context: context)
            if context.isMove {
                try context.checkSource(sourceDirectory, source)
                // rmdir semantics: a directory that still holds skipped entries stays.
                var current = stat()
                if child.name.withCString({ Darwin.fstatat(sourceDirectory, $0, &current, AT_SYMLINK_NOFOLLOW) }) == 0,
                   sameIdentity(current, child.info) {
                    _ = child.name.withCString { Darwin.unlinkat(sourceDirectory, $0, AT_REMOVEDIR) }
                }
            }
        }
    }

    /// Moves or copies one source child to a name that does not exist in the destination.
    private func transferChild(_ child: CopyDirectoryItem, as name: String,
                               from sourceDirectory: Int32, source: URL,
                               to destinationDirectory: Int32, destination: URL,
                               context: MergeContext) throws {
        try context.copy.cancellation.checkMayBegin()
        let childSource = source.appendingPathComponent(child.name)
        let output = destination.appendingPathComponent(name)
        if context.isMove && context.sameVolume {
            try context.checkSource(sourceDirectory, source)
            do { try requireStagedTree(named: child.name, in: sourceDirectory, at: childSource) } catch {
                context.state.failures.append(error.localizedDescription)
                return
            }
            let renamed = child.name.withCString { sourceName in
                name.withCString { Darwin.renameatx_np(sourceDirectory, sourceName, destinationDirectory, $0, UInt32(RENAME_EXCL)) }
            }
            if renamed == 0 {
                context.copy.transfer?.credit(EntryVersion(info: child.info).transferPayloadSize)
                context.state.transferred += 1
            } else {
                context.state.failures.append(CorePOSIXError(code: errno, path: output.path).localizedDescription)
            }
            return
        }
        let copied: CopiedEntry
        do {
            copied = try readingSource(childSource, context) {
                try copyNodeAt(sourceParent: sourceDirectory, sourceName: child.name,
                               destinationParent: destinationDirectory, destinationName: name,
                               sourceParentURL: source, destinationParentURL: destination,
                               sourceInfo: child.info, allowClone: !context.isMove, streamingBuffer: context.copy)
            }
        } catch {
            try context.copy.cancellation.check()
            context.state.failures.append(error.localizedDescription)
            return
        }
        try finishCopiedChild(child, copied: copied, output: output, from: sourceDirectory, source: source, context: context)
    }

    private enum ChildReplacement {
        /// Replaced, or failed with the failure recorded.
        case settled
        /// Nothing was replaced, because the destination is no longer the entry the decision was
        /// made about; the source is where it was and nothing staged is left.
        case destinationChanged
        /// Nothing was replaced, because the operation's policy gave the answer and may no longer.
        case answerWithdrawn
    }

    /// Replaces a destination file through a staged sibling so a failed or cancelled
    /// overwrite leaves the existing destination intact. The swap only proceeds while
    /// the destination is still the entry the decision was made about; with `mayAskAgain`
    /// a destination that is not is reported back instead of recorded as a failure.
    private func replaceChild(_ child: CopyDirectoryItem, replacing existing: stat,
                              from sourceDirectory: Int32, source: URL,
                              to destinationDirectory: Int32, destination: URL,
                              context: MergeContext, mayAskAgain: Bool) throws -> ChildReplacement {
        try context.copy.cancellation.checkMayBegin()
        let childSource = source.appendingPathComponent(child.name)
        let childDestination = destination.appendingPathComponent(child.name)
        let stagedName = stagingSibling(for: childDestination).lastPathComponent
        let created = CreatedOutput()
        /// Removes the staged copy while its name still holds it; when something stays under
        /// that name (the copy could not be removed, or it is another entry), records it.
        let removeStaged = { () -> Bool in
            guard let current = StagedEntry.identity(named: stagedName, in: destinationDirectory) else { return true }
            let stagedPath = destination.appendingPathComponent(stagedName).path
            var leftover = StagedEntry.kept(at: stagedPath), code = EEXIST
            if current == created.identity {
                guard stagedName.withCString({ Darwin.unlinkat(destinationDirectory, $0, 0) }) != 0, errno != ENOENT else { return true }
                code = errno
                leftover = Self.stagedFileRemains(at: stagedPath)
            }
            let message = self.replacementFailureMessage(CorePOSIXError(code: code, path: childDestination.path))
            context.state.leftovers.append("\(message) \(leftover)")
            return false
        }
        if context.isMove && context.sameVolume {
            try context.checkSource(sourceDirectory, source)
            do { try confirmReplacement(of: childDestination) } catch OperationFailure.answerWithdrawn { return .answerWithdrawn }
            do { try requireStagedTree(named: child.name, in: sourceDirectory, at: childSource) } catch {
                context.state.failures.append(replacementFailureMessage(error))
                return .settled
            }
            let staged = child.name.withCString { sourceName in
                stagedName.withCString { Darwin.renameatx_np(sourceDirectory, sourceName, destinationDirectory, $0, UInt32(RENAME_EXCL)) }
            }
            guard staged == 0 else {
                context.state.failures.append(replacementFailureMessage(CorePOSIXError(code: errno, path: childSource.path)))
                return .settled
            }
            do {
                var moved = stat()
                guard stagedName.withCString({ Darwin.fstatat(destinationDirectory, $0, &moved, AT_SYMLINK_NOFOLLOW) }) == 0 else {
                    throw OperationFailure.sourceChanged(childSource.path)
                }
                created.identity = StagedEntry.Identity(moved)
                guard sameIdentity(moved, child.info) else { throw OperationFailure.sourceChanged(childSource.path) }
                if let backup = try commitReplacement(in: destinationDirectory, staged: stagedName, created: created.identity,
                                                      destination: child.name,
                                                      destinationURL: childDestination, expected: existing) {
                    context.state.failures.append(String(localized: "Move replacement was installed, but the previous destination could not be removed; it remains at \(backup.path).", bundle: .main, comment: "File operation item failure."))
                }
                context.copy.transfer?.credit(EntryVersion(info: moved).transferPayloadSize)
                context.state.transferred += 1
            } catch {
                // Only the entry that was moved there gets its name back, and it replaces nothing.
                let isMovedEntry = created.identity != nil && StagedEntry.identity(named: stagedName, in: destinationDirectory) == created.identity
                let restored = !isMovedEntry ? -1 : stagedName.withCString { stagedName in
                    child.name.withCString { Darwin.renameatx_np(destinationDirectory, stagedName, sourceDirectory, $0, UInt32(RENAME_EXCL)) }
                }
                if restored != 0 {
                    context.state.failures.append(String(localized: "The source could not be restored after a failed replacement; it remains at \(destination.appendingPathComponent(stagedName).path).", bundle: .main, comment: "File operation item failure."))
                }
                try context.copy.cancellation.check()
                if restored == 0, mayAskAgain, case .destinationChanged? = error as? OperationFailure { return .destinationChanged }
                context.state.failures.append(replacementFailureMessage(afterRepeatedQuestions(error, askedAgain: mayAskAgain ? 0 : 1)))
            }
            return .settled
        }
        let checkpoint = context.copy.transfer?.completedByteCount
        var installed = false
        defer {
            if !installed, let checkpoint { context.copy.transfer?.restoreCompletedBytes(checkpoint) }
        }
        let copied: CopiedEntry
        do {
            copied = try readingSource(childSource, context) {
                try copyNodeAt(sourceParent: sourceDirectory, sourceName: child.name,
                               destinationParent: destinationDirectory, destinationName: stagedName,
                               sourceParentURL: source, destinationParentURL: destination,
                               sourceInfo: child.info, allowClone: !context.isMove, streamingBuffer: context.copy,
                               created: created)
            }
            try context.copy.cancellation.check()
            if operationSettings.verifyCopiesWithChecksum,
               try !copiedContentMatches(childSource, destination.appendingPathComponent(stagedName)) {
                _ = removeStaged()
                let verificationFailure = String(localized: "SHA-256 verification failed; the destination was not accepted.", bundle: .main, comment: "File operation item failure.")
                context.state.failures.append(String(localized: "\(childDestination.path): \(verificationFailure)", bundle: .main, comment: "File operation item failure."))
                return .settled
            }
            try confirmReplacement(of: childDestination)
            if let backup = try commitReplacement(in: destinationDirectory, staged: stagedName, created: created.identity,
                                                  destination: child.name,
                                                  destinationURL: childDestination, expected: existing) {
                context.state.failures.append(String(localized: "Replacement was installed, but the previous destination could not be removed; it remains at \(backup.path).", bundle: .main, comment: "File operation item failure."))
            }
            installed = true
        } catch {
            let removed = removeStaged()
            try context.copy.cancellation.check()
            if error is CancellationError { throw error }
            // The conflict is asked again only when nothing staged is left.
            if removed, case .answerWithdrawn? = error as? OperationFailure { return .answerWithdrawn }
            if removed, mayAskAgain, case .destinationChanged? = error as? OperationFailure { return .destinationChanged }
            context.state.failures.append(replacementFailureMessage(afterRepeatedQuestions(error, askedAgain: mayAskAgain ? 0 : 1)))
            return .settled
        }
        try removeTransferredSource(child, copied: copied, from: sourceDirectory, source: source, context: context)
        return .settled
    }

    /// Verifies a completed copy when requested, then removes the move source.
    private func finishCopiedChild(_ child: CopyDirectoryItem, copied: CopiedEntry, output: URL,
                                   from sourceDirectory: Int32, source: URL, context: MergeContext) throws {
        if operationSettings.verifyCopiesWithChecksum {
            let childSource = source.appendingPathComponent(child.name)
            let matches: Bool
            do { matches = try copiedContentMatches(childSource, output) }
            catch {
                context.copy.transfer?.discard(copied.payloadSize)
                context.state.failures.append(afterDiscarding(output, copied.output, context.copy.contents, String(localized: "SHA-256 verification could not complete: \(error.localizedDescription)", bundle: .main, comment: "File operation item failure.")))
                return
            }
            guard matches else {
                context.copy.transfer?.discard(copied.payloadSize)
                let verificationFailure = String(localized: "SHA-256 verification failed; the destination was not accepted.", bundle: .main, comment: "File operation item failure.")
                context.state.failures.append(afterDiscarding(output, copied.output, context.copy.contents, String(localized: "\(output.path): \(verificationFailure)", bundle: .main, comment: "File operation item failure.")))
                return
            }
        }
        try removeTransferredSource(child, copied: copied, from: sourceDirectory, source: source, context: context)
    }

    /// Removes a transferred move source relative to its scanned parent directory,
    /// limited to what the copy manifest records and still unchanged.
    private func removeTransferredSource(_ child: CopyDirectoryItem, copied: CopiedEntry, from sourceDirectory: Int32,
                                         source: URL, context: MergeContext) throws {
        context.state.transferred += 1
        guard context.isMove else { return }
        try context.copy.cancellation.check()
        do {
            try removeCopiedEntry(copied, named: child.name, in: sourceDirectory, url: source.appendingPathComponent(child.name),
                                  retained: &context.state.retained, hardLinks: &context.state.hardLinks,
                                  protecting: context.protectedLocations,
                                  checkParent: { try context.checkSource(sourceDirectory, source) })
        }
        catch is CancellationError { throw CancellationError() }
        catch { context.state.failures.append(String(localized: "Copy completed, but source removal failed: \(error.localizedDescription)", bundle: .main, comment: "File operation item failure.")) }
    }

    /// Runs synchronous source reads inside an NSFileCoordinator read of `url` for
    /// iCloud sources; ordinary local sources run `body` directly.
    private func readingSource<T>(_ url: URL, _ context: MergeContext, _ body: () throws -> T) throws -> T {
        guard context.coordinatesReads else { return try body() }
        var coordinationError: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordinationError) { _ in
            result = Result { try body() }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CorePOSIXError(code: EIO, path: url.path) }
        return try result.get()
    }

    private func replacementFailureMessage(_ error: Error) -> String {
        String(localized: "Replacement was not committed; the existing destination was preserved: \(error.localizedDescription)", bundle: .main, comment: "File operation item failure.")
    }

    /// The merge works on directories it holds open, so a check of the path alone can pass while
    /// the held directory is somewhere else by now, for example moved to the home folder's path
    /// with its old path created again. The entries a step takes out are those of the held
    /// directory: it must not be a protected location where it is now (`F_GETPATH`), and its
    /// path must still name it (same device, inode, and type).
    ///
    /// This is asked before every entry that is taken out, so it has to be cheap. Where the held
    /// directory is now, and what the home folder's path resolves to, are read every time. The
    /// protected locations themselves (the entries of `/`, the volumes, the folders above the home
    /// folder) are read only for a location that was not found unprotected before with the same
    /// home folder: whether a location is protected depends on nothing else that a program
    /// without root rights can change, except a volume mounted over it, and then the path no
    /// longer names the held directory, which is checked every time as well.
    private func validateHeldSource(_ directory: Int32, at url: URL, protecting protection: HeldFolderProtection) throws {
        var held = stat()
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard Darwin.fstat(directory, &held) == 0, Darwin.fcntl(directory, F_GETPATH, &buffer) == 0 else {
            throw OperationFailure.sourceChanged(url.path)
        }
        let location = String(cString: buffer), home = protection.locations.resolvedHomeDirectory
        if !protection.foundUnprotected(location, home: home) {
            try protection.locations.validate(URL(fileURLWithPath: location, isDirectory: true))
            protection.noteUnprotected(location, home: home)
        }
        guard let current = try? fileStat(url), sameIdentity(current, held) else {
            throw OperationFailure.sourceChanged(url.path)
        }
    }

    private func openDirectoryNoFollow(_ url: URL) throws -> Int32 {
        let descriptor = url.withUnsafeFileSystemRepresentation { path in
            path.map { Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) } ?? -1
        }
        guard descriptor >= 0 else { throw CorePOSIXError(code: errno, path: url.path) }
        return descriptor
    }

    /// Removes the merge root only if it is empty and still the directory that was
    /// merged; returns whether that directory is gone.
    private func removeEmptySourceDirectory(_ url: URL, expected: stat) -> Bool {
        guard let current = try? fileStat(url), sameIdentity(current, expected) else { return true }
        return url.withUnsafeFileSystemRepresentation { path in path.map { Darwin.rmdir($0) } ?? -1 } == 0
    }
}

private func isDirectoryInfo(_ info: stat) -> Bool {
    info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
}

/// Same filesystem object: device, inode, and file type all match.
private func sameIdentity(_ lhs: stat, _ rhs: stat) -> Bool {
    lhs.st_dev == rhs.st_dev && lhs.st_ino == rhs.st_ino
        && lhs.st_mode & mode_t(S_IFMT) == rhs.st_mode & mode_t(S_IFMT)
}

/// Same object in the same content version: identity, size, and modification and
/// status-change times all match, so no write, truncation, or metadata change happened.
private func sameContentVersion(_ lhs: stat, _ rhs: stat) -> Bool {
    sameIdentity(lhs, rhs) && lhs.st_size == rhs.st_size
        && lhs.st_mtimespec.tv_sec == rhs.st_mtimespec.tv_sec && lhs.st_mtimespec.tv_nsec == rhs.st_mtimespec.tv_nsec
        && lhs.st_ctimespec.tv_sec == rhs.st_ctimespec.tv_sec && lhs.st_ctimespec.tv_nsec == rhs.st_ctimespec.tv_nsec
}

/// Hard-linked files a move unlinked a name of, by device and inode. Our own unlink
/// changes the shared inode's change time, so each inode keeps the chain of versions
/// it went through: the verified version a name was unlinked in, followed by the
/// state each of our unlinks left. A remaining name counts as unchanged only while
/// the file is still exactly as our last unlink left it and that name was copied in
/// one of the chained versions; any other write or metadata change differs in size,
/// modification or change time, so that name is kept.
private struct HardLinkRemovals {
    private struct Key: Hashable {
        let device: dev_t
        let inode: ino_t
        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
        }
    }

    private var chains: [Key: [stat]] = [:]

    /// Whether `current` differs from the `copied` version only by this move's own unlinks.
    func changedOnlyByOwnUnlinks(current: stat, copied: stat) -> Bool {
        guard let chain = chains[Key(current)], let latest = chain.last, sameContentVersion(current, latest) else { return false }
        return chain.contains { sameContentVersion(copied, $0) }
    }

    /// Records that a name was unlinked while the file was in the verified version `unlinked`.
    mutating func record(unlinked: stat, afterUnlink: stat) {
        let key = Key(afterUnlink)
        if let chain = chains[key], let latest = chain.last, sameContentVersion(unlinked, latest) {
            chains[key] = chain + [afterUnlink]
        } else {
            chains[key] = [unlinked, afterUnlink]
        }
    }
}

/// Case- and normalization-insensitive name key, so reserved Keep Both names also
/// hold on case-insensitive volumes.
private func foldedName(_ name: String) -> String {
    name.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive], locale: nil)
}

private struct CopyFailure: LocalizedError {
    let error: Error
    let partialDirectory: URL
    var errorDescription: String? { String(localized: "\(error.localizedDescription); partial directory retained at \(partialDirectory.path)", bundle: .main, comment: "File operation item failure.") }
}
private struct PartialCaseRenameFailure: LocalizedError {
    let stagingURL: URL
    let reason: String
    var errorDescription: String? { reason }
}


private enum OperationFailure: Error, LocalizedError {
    case invalidRequest
    case unsupportedFileType(String)
    case destinationInsideSource
    case typeMismatch
    case renameOntoFolder
    case destinationChanged(String)
    case destinationFolderChanged(String)
    case destinationKeptChanging(String)
    /// The operation's policy answered Overwrite and may no longer; never shown, the conflict is asked again.
    case answerWithdrawn
    case previousDestinationKept(String)
    /// What failed, if anything did, and the sentence that names the staged file that remains.
    case stagedFileKept(String?, String)
    /// The staged name no longer holds the entry the operation staged; nothing is put in place.
    case stagedEntryChanged
    case sourceChanged(String)
    case sourceItemsRetained(String)

    var errorDescription: String? {
        switch self {
        case .destinationChanged(let path): return String(localized: "The destination changed while the conflict decision was pending, so it was not replaced: \(path)", bundle: .main, comment: "File operation error when an overwrite target was replaced by another item before the overwrite.")
        case .destinationFolderChanged(let path): return String(localized: "The destination folder changed during the transfer: \(path)", bundle: .main, comment: "Transfer error when the selected destination path leads to a different folder.")
        case .stagedFileKept(let reason, let leftover): return reason.map { "\($0) \(leftover)" } ?? leftover
        case .answerWithdrawn: return OperationAuthority.Revoked().localizedDescription
        case .stagedEntryChanged: return String(localized: "The temporary item this operation prepared was replaced by something else before it could be put in place.", bundle: .main, comment: "File operation error when the hidden temporary file or folder an operation wrote is no longer under its name, so nothing was published.")
        case .destinationKeptChanging(let path): return String(localized: "The destination changed again after each answer about it, so it was not replaced: \(path)", bundle: .main, comment: "File operation error when an overwrite target changed after the conflict was answered, was asked about again, and changed again each time.")
        case .previousDestinationKept(let path): return String(localized: "Replacement was installed, but the previous destination could not be removed; it remains at \(path).", bundle: .main, comment: "File operation item failure.")
        case .sourceChanged(let path): return String(localized: "The source changed during the transfer, so it was kept: \(path)", bundle: .main, comment: "File operation error when a move source no longer matches the item that was copied.")
        case .sourceItemsRetained(let path): return String(localized: "Some items were left in the source because they changed during the move: \(path)", bundle: .main, comment: "Partial move result when source entries changed or appeared after they were copied, so they were not removed.")
        case .typeMismatch: return String(localized: "A file and a folder with the same name cannot replace each other.", bundle: .main, comment: "File operation error when a conflict pairs a file with a folder.")
        case .renameOntoFolder: return String(localized: "A rename never replaces or merges a folder. Choose another name, or move the folder (F6) to merge it.", bundle: .main, comment: "File operation error when a rename's new name is taken by a folder.")
        case .invalidRequest: return String(localized: "The file operation request is incomplete.", bundle: .main, comment: "File operation error for an incomplete request.")
        case .unsupportedFileType(let path): return String(localized: "Unsupported filesystem object: \(path)", bundle: .main, comment: "File operation error for an unsupported filesystem object.")
        case .destinationInsideSource: return String(localized: "A directory cannot be copied, moved, or renamed into its own descendant.", bundle: .main, comment: "File operation error when a directory is targeted inside itself.")
        }
    }
}


private func mountedVolumeName(for url: URL) -> String? {
    let path = url.standardizedFileURL.path
    var bestMatch: URL?
    for volume in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil) ?? [] {
        let volumePath = volume.standardizedFileURL.path
        let containsPath = path == volumePath
            || (volumePath == "/" ? path.hasPrefix("/") : path.hasPrefix(volumePath + "/"))
        if containsPath && (bestMatch == nil || volumePath.count > bestMatch!.path.count) {
            bestMatch = volume
        }
    }
    guard let name = bestMatch?.lastPathComponent, !name.isEmpty, name != "/" else { return nil }
    return name
}


private func fileStat(_ url: URL, in directory: Int32? = nil) throws -> stat {
    var info = stat()
    let result: Int32
    if let directory {
        result = url.lastPathComponent.withCString { Darwin.fstatat(directory, $0, &info, AT_SYMLINK_NOFOLLOW) }
    } else {
        result = url.withUnsafeFileSystemRepresentation { path in path.map { Darwin.lstat($0, &info) } ?? -1 }
    }
    guard result == 0 else { throw CorePOSIXError(code: errno, path: url.path) }
    return info
}
