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
    func isCaseSensitive(at url: URL) -> Bool
}

public extension FileSystemCapabilities {
    func isCaseSensitive(at url: URL) -> Bool { true }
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
    case copy(sources: [URL], destinationDirectory: URL)
    case move(sources: [URL], destinationDirectory: URL)
    case rename(source: URL, destination: URL)
    case createDirectory(at: URL)
    case trash(sources: [URL])
}

public enum ConflictResolution: Sendable {
    case skip
    case replace
    case cancelRemaining
}

public struct FileConflict: Sendable, Equatable {
    public let source: URL?
    public let destination: URL

    public init(source: URL?, destination: URL) {
        self.source = source
        self.destination = destination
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

    public init(completedItems: Int, totalItems: Int, currentPath: String?, bytesCopied: Int64) {
        self.completedItems = completedItems
        self.totalItems = totalItems
        self.currentPath = currentPath
        self.bytesCopied = bytesCopied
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
    private let conflictResolutionGate = ConflictResolutionGate()

    public init(capabilities: any FileSystemCapabilities = DarwinFileSystemCapabilities()) {
        self.capabilities = capabilities
        operationSettings = .init()
    }

    private init(capabilities: any FileSystemCapabilities, settings: OperationSettings) {
        self.capabilities = capabilities
        operationSettings = settings
    }

    func withSettings(_ settings: OperationSettings) -> LocalFileOperations {
        LocalFileOperations(capabilities: capabilities, settings: settings)
    }

    public func perform(
        _ operation: FileOperation,
        resolveConflict: @escaping @Sendable (FileConflict) async -> ConflictResolution,
        progress: @escaping @Sendable (FileOperationProgress) -> Void
    ) async -> FileOperationReport {
        let items = workItems(for: operation)
        var results: [FileOperationItemResult] = []
        results.reserveCapacity(items.count)
        var wasCancelled = false

        for (index, item) in items.enumerated() {
            if Task.isCancelled {
                wasCancelled = true
                results.append(contentsOf: items[index...].map { FileOperationItemResult(source: $0.source, destination: $0.destination, outcome: .cancelled) })
                break
            }
            progress(FileOperationProgress(completedItems: index, totalItems: items.count, currentPath: item.source?.path ?? item.destination?.path, bytesCopied: 0))
            let result = await perform(item, resolveConflict: resolveConflict, progress: progress, completedItems: index, totalItems: items.count)
            results.append(result)
            if result.outcome == .cancelled {
                wasCancelled = true
                if index + 1 < items.count {
                    results.append(contentsOf: items[(index + 1)...].map { FileOperationItemResult(source: $0.source, destination: $0.destination, outcome: .cancelled) })
                }
                break
            }
            progress(FileOperationProgress(completedItems: index + 1, totalItems: items.count, currentPath: item.destination?.path, bytesCopied: 0))
        }
        return FileOperationReport(items: results, wasCancelled: wasCancelled || Task.isCancelled)
    }

    private struct WorkItem: Sendable {
        let kind: Kind
        let source: URL?
        let destination: URL?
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
        let cancellation: CopyCancellation
        init(cancellation: CopyCancellation = CopyCancellation()) {
            self.cancellation = cancellation
        }
    }
    private final class CopyProgressThrottle: @unchecked Sendable {
        private let completedItems: Int
        private let totalItems: Int
        private let currentPath: String
        private let progress: @Sendable (FileOperationProgress) -> Void
        private let lock = NSLock()
        private var lastReportTime = DispatchTime.now().uptimeNanoseconds
        private var lastReportBytes: Int64 = 0
        private var totalBytes: Int64 = 0

        init(completedItems: Int, totalItems: Int, currentPath: String,
             progress: @escaping @Sendable (FileOperationProgress) -> Void) {
            self.completedItems = completedItems
            self.totalItems = totalItems
            self.currentPath = currentPath
            self.progress = progress
        }

        func report(bytesCopied: Int64) {
            lock.lock()
            totalBytes += bytesCopied
            let now = DispatchTime.now().uptimeNanoseconds
            guard totalBytes - lastReportBytes >= 1024 * 1024 || now - lastReportTime >= 50_000_000 else {
                lock.unlock()
                return
            }
            lastReportTime = now
            lastReportBytes = totalBytes
            progress(FileOperationProgress(completedItems: completedItems, totalItems: totalItems,
                                           currentPath: currentPath, bytesCopied: totalBytes))
            lock.unlock()
        }

        func finish() {
            lock.lock()
            defer { lock.unlock() }
            guard totalBytes != lastReportBytes else { return }
            lastReportTime = DispatchTime.now().uptimeNanoseconds
            lastReportBytes = totalBytes
            progress(FileOperationProgress(completedItems: completedItems, totalItems: totalItems,
                                           currentPath: currentPath, bytesCopied: totalBytes))
        }
    }
    private final class CopyWorkerResults: @unchecked Sendable {
        private let lock = NSLock()
        private var failures: [Int: Error] = [:]

        func record(_ error: Error, at index: Int) {
            lock.lock()
            failures[index] = error
            lock.unlock()
        }

        func firstFailure() -> Error? {
            lock.lock()
            defer { lock.unlock() }
            return failures.keys.min().flatMap { failures[$0] }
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
        case .copy(let sources, let directory):
            return sources.map { WorkItem(kind: .copy, source: $0, destination: directory.appendingPathComponent($0.lastPathComponent)) }
        case .move(let sources, let directory):
            return sources.map { WorkItem(kind: .move, source: $0, destination: directory.appendingPathComponent($0.lastPathComponent)) }
        case .rename(let source, let destination):
            return [WorkItem(kind: .rename, source: source, destination: destination)]
        case .createDirectory(let directory):
            return [WorkItem(kind: .createDirectory, source: nil, destination: directory)]
        case .trash(let sources):
            return sources.map { WorkItem(kind: .trash, source: $0, destination: nil) }
        }
    }

    private func perform(
        _ item: WorkItem,
        resolveConflict: @Sendable (FileConflict) async -> ConflictResolution,
        progress: @escaping @Sendable (FileOperationProgress) -> Void,
        completedItems: Int,
        totalItems: Int
    ) async -> FileOperationItemResult {
        let streamingBuffer = CopyContext()
        var sourceInfo: stat?
        var replacementDestination: URL?
        var isCaseOnlyRename = false
        if let source = item.source, let destination = item.destination {
            do {
                sourceInfo = try fileStat(source)
                if source.standardizedFileURL == destination.standardizedFileURL {
                    let outcome: FileOperationOutcome
                    switch item.kind {
                    case .copy: outcome = .failed(String(localized: "Source and destination are the same item.", bundle: .main, comment: "File operation item failure."))
                    default: outcome = .completed
                    }
                    return FileOperationItemResult(source: source, destination: destination, outcome: outcome)
                }
                if pathExists(destination), let sourceInfo, let alias = try directoryEntryAlias(source, destination, sourceInfo: sourceInfo) {
                    switch (alias, item.kind) {
                    case (.sameName, .copy), (.caseOnly, .copy):
                        return FileOperationItemResult(source: source, destination: destination, outcome: .failed(String(localized: "Source and destination are the same item.", bundle: .main, comment: "File operation item failure.")))
                    case (.sameName, _):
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
                        try renameCaseOnly(source, to: destination)
                        return FileOperationItemResult(source: source, destination: destination, outcome: .completed)
                    } catch let failure as PartialCaseRenameFailure {
                        return FileOperationItemResult(source: source, destination: failure.stagingURL, outcome: .partialOutput(failure.stagingURL, failure.localizedDescription))
                    }
                }
            } catch {
                return FileOperationItemResult(source: source, destination: destination, outcome: .failed(error.localizedDescription))
            }
        }
        if let destination = item.destination, pathExists(destination), !isCaseOnlyRename {
            switch await conflictResolutionGate.resolve(FileConflict(source: item.source, destination: destination), using: resolveConflict) {
            case .skip:
                return FileOperationItemResult(source: item.source, destination: destination, outcome: .skipped)
            case .cancelRemaining:
                return FileOperationItemResult(source: item.source, destination: destination, outcome: .cancelled)
            case .replace:
                replacementDestination = destination
            }
        }

        do {
            try Task.checkCancellation()
            switch item.kind {
            case .copy:
                guard let source = item.source, let destination = item.destination else { throw OperationFailure.invalidRequest }
                var bytesCopied: Int64 = 0
                let output = replacementDestination == nil ? destination : stagingSibling(for: destination)
                do {
                    let rootInfo = try sourceInfo ?? fileStat(source)
                    let isDirectory = rootInfo.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
                    let sourceIsUbiquitous = isUbiquitousSource(source)
                    var usedDirectoryClone = false
                    if isDirectory {
                        let sourceVolume = try capabilities.volumeIdentifier(for: source)
                        let destinationVolume = try capabilities.volumeIdentifier(for: output.deletingLastPathComponent())
                        if sourceVolume == destinationVolume && !sourceIsUbiquitous {
                            try Task.checkCancellation()
                            usedDirectoryClone = operationSettings.cloneEnabled
                                ? try capabilities.cloneFile(from: source, to: output)
                                : false
                        }
                    }
                    if !usedDirectoryClone {
                        let throttle = CopyProgressThrottle(completedItems: completedItems, totalItems: totalItems, currentPath: source.path, progress: progress)
                        try await withTaskCancellationHandler {
                            try copyNodeCoordinated(source, to: output, sourceInfo: rootInfo, isUbiquitous: sourceIsUbiquitous,
                                                    streamingBuffer: streamingBuffer, bytesCopied: &bytesCopied) { currentBytes in
                                throttle.report(bytesCopied: currentBytes)
                            }
                        } onCancel: {
                            streamingBuffer.cancellation.cancel()
                        }
                        throttle.finish()
                    }
                    if operationSettings.verifyCopiesWithChecksum {
                        do {
                            guard try copiedContentMatches(source, output) else {
                                try? FileManager.default.removeItem(at: output)
                                return FileOperationItemResult(source: source, destination: destination,
                                                              outcome: .failed(String(localized: "SHA-256 verification failed; the destination was not accepted.", bundle: .main, comment: "File operation item failure.")))
                            }
                        } catch {
                            try? FileManager.default.removeItem(at: output)
                            return FileOperationItemResult(source: source, destination: destination,
                                                          outcome: .failed(String(localized: "SHA-256 verification could not complete: \(error.localizedDescription)", bundle: .main, comment: "File operation item failure.")))
                        }
                    }
                    if replacementDestination != nil,
                       let backup = try commitReplacement(output, to: destination) {
                        return FileOperationItemResult(
                            source: source,
                            destination: destination,
                            outcome: .partialOutput(backup, String(localized: "Replacement was installed, but the previous destination could not be removed; it remains at \(backup.path).", bundle: .main, comment: "File operation item failure."))
                        )
                    }
                } catch let failure as CopyFailure {
                    if replacementDestination != nil { try? FileManager.default.removeItem(at: output) }
                    let outcome: FileOperationOutcome = replacementDestination == nil
                        ? .partialOutput(failure.partialDirectory, failure.error.localizedDescription)
                        : replacementFailure(destination, error: failure.error)
                    return FileOperationItemResult(source: source, destination: destination, outcome: outcome)
                } catch {
                    if replacementDestination != nil { try? FileManager.default.removeItem(at: output) }
                    let outcome = replacementDestination.map { _ in replacementFailure(destination, error: error) } ?? partialOrFailure(error, output: destination)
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
                    if replacementDestination != nil {
                        if let backup = try moveReplacingDestination(source, to: destination) {
                            return FileOperationItemResult(
                                source: source,
                                destination: destination,
                                outcome: .partialOutput(backup, String(localized: "Move replacement was installed, but the previous destination could not be removed; it remains at \(backup.path).", bundle: .main, comment: "File operation item failure."))
                            )
                        }
                        return FileOperationItemResult(source: source, destination: destination, outcome: .completed)
                    }
                    let renamed = renameExclusive(source, to: destination)
                    if renamed == 0 { return FileOperationItemResult(source: source, destination: destination, outcome: .completed) }
                    if errno != EXDEV { throw CorePOSIXError(code: errno, path: destination.path) }
                }
                var bytesCopied: Int64 = 0
                let output = replacementDestination == nil ? destination : stagingSibling(for: destination)
                do {
                    let throttle = CopyProgressThrottle(completedItems: completedItems, totalItems: totalItems, currentPath: source.path, progress: progress)
                    let moveSourceInfo = try sourceInfo ?? fileStat(source)
                    try copyNodeCoordinated(source, to: output, sourceInfo: moveSourceInfo, isUbiquitous: sourceIsUbiquitous,
                                            streamingBuffer: streamingBuffer, bytesCopied: &bytesCopied) { currentBytes in
                        throttle.report(bytesCopied: currentBytes)
                    }
                    if operationSettings.verifyCopiesWithChecksum {
                        do {
                            guard try copiedContentMatches(source, output) else {
                                try? FileManager.default.removeItem(at: output)
                                return FileOperationItemResult(source: source, destination: destination,
                                                              outcome: .failed(String(localized: "SHA-256 verification failed; the source was kept.", bundle: .main, comment: "File operation item failure.")))
                            }
                        } catch {
                            try? FileManager.default.removeItem(at: output)
                            return FileOperationItemResult(source: source, destination: destination,
                                                          outcome: .failed(String(localized: "SHA-256 verification could not complete: \(error.localizedDescription)", bundle: .main, comment: "File operation item failure.")))
                        }
                    }
                    if replacementDestination != nil,
                       let backup = try commitReplacement(output, to: destination) {
                        return FileOperationItemResult(
                            source: source,
                            destination: destination,
                            outcome: .partialOutput(backup, String(localized: "Replacement was installed, but the previous destination could not be removed; it remains at \(backup.path).", bundle: .main, comment: "File operation item failure."))
                        )
                    }
                } catch {
                    if replacementDestination != nil { try? FileManager.default.removeItem(at: output) }
                    let outcome = replacementDestination.map { _ in replacementFailure(destination, error: error) } ?? partialOrFailure(error, output: destination)
                    return FileOperationItemResult(source: source, destination: destination, outcome: outcome)
                }
                if Task.isCancelled {
                    return FileOperationItemResult(source: source, destination: destination, outcome: .partialOutput(destination, String(localized: "Copy completed, but the source was kept because the move was cancelled before source removal.", bundle: .main, comment: "File operation item failure.")))
                }
                do { try removeNode(source) }
                catch { return FileOperationItemResult(source: source, destination: destination, outcome: .partialOutput(destination, String(localized: "Copy completed, but source removal failed: \(error.localizedDescription)", bundle: .main, comment: "File operation item failure."))) }
            case .createDirectory:
                guard let destination = item.destination else { throw OperationFailure.invalidRequest }
                try makeDirectory(destination, mode: 0o755)
            case .trash:
                guard let source = item.source else { throw OperationFailure.invalidRequest }
                var resultingURL: NSURL?
                try FileManager.default.trashItem(at: source, resultingItemURL: &resultingURL)
                return FileOperationItemResult(source: source, destination: resultingURL as URL?, outcome: .completed)
            }
            return FileOperationItemResult(source: item.source, destination: item.destination, outcome: .completed)
        } catch is CancellationError {
            return FileOperationItemResult(source: item.source, destination: item.destination, outcome: .cancelled)
        } catch {
            let message: String
            if case .trash = item.kind, let source = item.source,
               let noTrashMessage = TrashOperationFailure.noTrashMessage(for: error, itemURL: source) {
                message = noTrashMessage
            } else {
                message = error.localizedDescription
            }
            let outcome = replacementDestination.map { _ in replacementFailure(item.destination!, error: error) } ?? .failed(message)
            return FileOperationItemResult(source: item.source, destination: item.destination, outcome: outcome)
        }

    }
    private func stagingSibling(for destination: URL) -> URL {
        destination.deletingLastPathComponent().appendingPathComponent(".wscommander-replace-\(UUID().uuidString)")
    }

    private func commitReplacement(_ staged: URL, to destination: URL) throws -> URL? {
        try Task.checkCancellation()
        if !pathExists(destination) {
            guard renameExclusive(staged, to: destination) == 0 else {
                throw CorePOSIXError(code: errno, path: destination.path)
            }
            return nil
        }

        let swapped = staged.withUnsafeFileSystemRepresentation { stagedPath -> Int32 in
            guard let stagedPath else { return -1 }
            return destination.withUnsafeFileSystemRepresentation { destinationPath in
                guard let destinationPath else { return -1 }
                return Darwin.renamex_np(stagedPath, destinationPath, UInt32(RENAME_SWAP))
            }
        }
        if swapped == 0 {
            do { try FileManager.default.removeItem(at: staged) }
            catch { return staged }
            return nil
        }

        let backup = stagingSibling(for: destination)
        guard renameExclusive(destination, to: backup) == 0 else {
            throw CorePOSIXError(code: errno, path: destination.path)
        }
        guard renameExclusive(staged, to: destination) == 0 else {
            let commitError = errno
            guard renameExclusive(backup, to: destination) == 0 else {
                throw CorePOSIXError(code: errno, path: backup.path)
            }
            throw CorePOSIXError(code: commitError, path: destination.path)
        }
        do { try FileManager.default.removeItem(at: backup) }
        catch { return backup }
        return nil
    }

    private func moveReplacingDestination(_ source: URL, to destination: URL) throws -> URL? {
        let staged = stagingSibling(for: destination)
        guard renameExclusive(source, to: staged) == 0 else {
            throw CorePOSIXError(code: errno, path: source.path)
        }
        do {
            return try commitReplacement(staged, to: destination)
        } catch {
            if pathExists(staged), renameExclusive(staged, to: source) != 0 {
                throw CorePOSIXError(code: errno, path: staged.path)
            }
            throw error
        }
    }


    private func partialOrFailure(_ error: Error, output: URL?) -> FileOperationOutcome {
        if Task.isCancelled {
            if let output, pathExists(output) { return .partialOutput(output, String(localized: "Operation cancelled. Partial output was retained at \(output.path).", bundle: .main, comment: "File operation item failure.")) }
            return .cancelled
        }
        if let output, pathExists(output) { return .partialOutput(output, error.localizedDescription) }
        return .failed(error.localizedDescription)
    }
    private func replacementFailure(_ destination: URL, error: Error) -> FileOperationOutcome {
        if Task.isCancelled { return .cancelled }
        return .failed(String(localized: "Replacement was not committed; the existing destination was preserved: \(error.localizedDescription)", bundle: .main, comment: "File operation item failure."))
    }

    private func isUbiquitousSource(_ source: URL) -> Bool {
        (try? source.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem) == true
    }
    private func copyNodeCoordinated(_ source: URL, to destination: URL, sourceInfo: stat, isUbiquitous: Bool,
                                    streamingBuffer: CopyContext, bytesCopied: inout Int64,
                                    progress: @escaping @Sendable (Int64) -> Void) throws {
        try Task.checkCancellation()
        guard UbiquitousTransferPolicy.requiresCoordination(isUbiquitous: isUbiquitous) else {
            try copyNode(source, to: destination, sourceInfo: sourceInfo, streamingBuffer: streamingBuffer,
                         bytesCopied: &bytesCopied, progress: progress)
            return
        }
        try FileManager.default.startDownloadingUbiquitousItem(at: source)
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: source, options: [], error: &coordinationError) { coordinatedURL in
            do {
                let coordinatedInfo = try fileStat(coordinatedURL)
                try copyNode(coordinatedURL, to: destination, sourceInfo: coordinatedInfo, streamingBuffer: streamingBuffer,
                             bytesCopied: &bytesCopied, progress: progress)
            } catch {
                copyError = error
            }
        }
        if let coordinationError { throw coordinationError }
        if let copyError { throw copyError }
    }
    private func coordinateUbiquitousRead(at source: URL, isUbiquitous: Bool) throws {
        try Task.checkCancellation()
        guard UbiquitousTransferPolicy.requiresCoordination(isUbiquitous: isUbiquitous) else { return }
        try FileManager.default.startDownloadingUbiquitousItem(at: source)
        var coordinationError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: source, options: [], error: &coordinationError) { _ in }
        if let coordinationError { throw coordinationError }
    }

    private func openDirectory(_ url: URL) throws -> Int32 {
        let descriptor = url.withUnsafeFileSystemRepresentation { path in path.map { Darwin.open($0, O_RDONLY | O_DIRECTORY) } ?? -1 }
        guard descriptor >= 0 else { throw CorePOSIXError(code: errno, path: url.path) }
        return descriptor
    }

    private struct CopyDirectoryItem: @unchecked Sendable {
        let name: String
        let info: stat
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

    private func copyNode(_ source: URL, to destination: URL, sourceInfo: stat? = nil, streamingBuffer: CopyContext, bytesCopied: inout Int64, progress: @escaping @Sendable (Int64) -> Void) throws {
        let sourceParentURL = source.deletingLastPathComponent()
        let destinationParentURL = destination.deletingLastPathComponent()
        let sourceParent = try openDirectory(sourceParentURL)
        defer { _ = Darwin.close(sourceParent) }
        let destinationParent = try openDirectory(destinationParentURL)
        defer { _ = Darwin.close(destinationParent) }
        try copyNodeAt(sourceParent: sourceParent, sourceName: source.lastPathComponent,
                       destinationParent: destinationParent, destinationName: destination.lastPathComponent,
                       sourceParentURL: sourceParentURL, destinationParentURL: destinationParentURL,
                       sourceInfo: sourceInfo, allowClone: true,
                       streamingBuffer: streamingBuffer, bytesCopied: &bytesCopied, progress: progress)
    }

    private func copyNodeAt(
        sourceParent: Int32, sourceName: String, destinationParent: Int32, destinationName: String,
        sourceParentURL: URL, destinationParentURL: URL, sourceInfo: stat?, allowClone: Bool,
        streamingBuffer: CopyContext, bytesCopied: inout Int64, progress: @escaping @Sendable (Int64) -> Void
    ) throws {
        try streamingBuffer.cancellation.check()
        var discoveredInfo = stat()
        let info = try sourceInfo ?? statAt(sourceParent, name: sourceName,
                                            path: filePath(sourceParentURL, sourceName), into: &discoveredInfo)
        let type = info.st_mode & mode_t(S_IFMT)
        if type == mode_t(S_IFLNK) {
            try copySymbolicLinkAt(sourceParent, sourceName, destinationParent, destinationName,
                                   sourceParentURL: sourceParentURL)
            return
        }
        if type == mode_t(S_IFDIR) {
            let created = destinationName.withCString { Darwin.mkdirat(destinationParent, $0, 0o700) }
            guard created == 0 else { throw CorePOSIXError(code: errno, path: filePath(destinationParentURL, destinationName)) }
            let source = sourceParentURL.appendingPathComponent(sourceName, isDirectory: true)
            let destination = destinationParentURL.appendingPathComponent(destinationName, isDirectory: true)
            do {
                let sourceDirectory = sourceName.withCString { Darwin.openat(sourceParent, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
                guard sourceDirectory >= 0 else { throw CorePOSIXError(code: errno, path: source.path) }
                defer { _ = Darwin.close(sourceDirectory) }
                let destinationDirectory = destinationName.withCString { Darwin.openat(destinationParent, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
                guard destinationDirectory >= 0 else { throw CorePOSIXError(code: errno, path: destination.path) }
                defer { _ = Darwin.close(destinationDirectory) }
                let children: [CopyDirectoryItem]
                if let bulk = try bulkDirectoryItems(sourceDirectory, path: source.path) {
                    children = bulk
                } else {
                    children = try FileManager.default.contentsOfDirectory(atPath: source.path).sorted().map { name in
                        var info = stat()
                        _ = try statAt(sourceDirectory, name: name, path: filePath(source, name), into: &info)
                        return CopyDirectoryItem(name: name, info: info)
                    }
                }
                let workerResults = CopyWorkerResults()
                let fileChildren = children.enumerated().filter { $0.element.info.st_mode & mode_t(S_IFMT) != mode_t(S_IFDIR) }
                let workQueue = CopyDirectoryWorkQueue(fileChildren)
                let queue = OperationQueue()
                let workerCount = min(copyWorkerCount(sourceDescriptor: sourceDirectory, destinationDescriptor: destinationDirectory), fileChildren.count)
                queue.maxConcurrentOperationCount = max(1, workerCount)
                for _ in 0..<workerCount {
                    queue.addOperation { [self] in
                        while !streamingBuffer.cancellation.isCancelled,
                              let (index, child) = workQueue.next() {
                            do {
                                var childBytesCopied: Int64 = 0
                                try copyNodeAt(
                                    sourceParent: sourceDirectory, sourceName: child.name,
                                    destinationParent: destinationDirectory, destinationName: child.name,
                                    sourceParentURL: source, destinationParentURL: destination,
                                    sourceInfo: child.info, allowClone: false, streamingBuffer: CopyContext(cancellation: streamingBuffer.cancellation),
                                    bytesCopied: &childBytesCopied, progress: progress
                                )
                            } catch {
                                if streamingBuffer.cancellation.isCancelled { return }
                                workerResults.record(error, at: index)
                            }
                        }
                    }
                }
                queue.waitUntilAllOperationsAreFinished()
                for (index, child) in children.enumerated()
                    where child.info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) {
                    if streamingBuffer.cancellation.isCancelled { break }
                    do {
                        try copyNodeAt(
                            sourceParent: sourceDirectory, sourceName: child.name,
                            destinationParent: destinationDirectory, destinationName: child.name,
                            sourceParentURL: source, destinationParentURL: destination,
                            sourceInfo: child.info, allowClone: false, streamingBuffer: streamingBuffer,
                            bytesCopied: &bytesCopied, progress: progress
                        )
                    } catch {
                        workerResults.record(error, at: index)
                    }
                }
                if let error = workerResults.firstFailure() { throw error }
                try streamingBuffer.cancellation.check()
                guard Darwin.fcopyfile(sourceDirectory, destinationDirectory, nil, UInt32(COPYFILE_METADATA)) == 0 else {
                    throw CorePOSIXError(code: errno, path: destination.path)
                }
            } catch {
                throw CopyFailure(error: error, partialDirectory: destination)
            }
            return
        }
        guard type == mode_t(S_IFREG) else {
            throw OperationFailure.unsupportedFileType(filePath(sourceParentURL, sourceName))
        }
        if allowClone, operationSettings.cloneEnabled {
            let source = sourceParentURL.appendingPathComponent(sourceName)
            let destination = destinationParentURL.appendingPathComponent(destinationName)
            if try capabilities.cloneFile(from: source, to: destination) {
                bytesCopied += Int64(info.st_size)
                progress(Int64(info.st_size))
                return
            }
        }
        try copyRegularFile(sourceParent: sourceParent, sourceName: sourceName,
                            destinationParent: destinationParent, destinationName: destinationName,
                            sourceParentURL: sourceParentURL, destinationParentURL: destinationParentURL,
                            sourceInfo: info, streamingBuffer: streamingBuffer,
                            bytesCopied: &bytesCopied, progress: progress)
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

    private func renameCaseOnly(_ source: URL, to destination: URL) throws {
        let temporary = source.deletingLastPathComponent().appendingPathComponent(".wscommander-rename-\(UUID().uuidString)")
        guard renameExclusive(source, to: temporary) == 0 else { throw CorePOSIXError(code: errno, path: source.path) }
        guard renameExclusive(temporary, to: destination) != 0 else { return }
        let destinationError = errno
        guard renameExclusive(temporary, to: source) == 0 else {
            throw PartialCaseRenameFailure(
                stagingURL: temporary,
                reason: String(localized: "Case-only rename failed (\(String(cString: strerror(destinationError)))) and restoring the original name also failed (\(String(cString: strerror(errno)))).", bundle: .main, comment: "File operation item failure.")
            )
        }
        throw CorePOSIXError(code: destinationError, path: destination.path)
    }

    private func renameExclusive(_ source: URL, to destination: URL) -> Int32 {
        source.withUnsafeFileSystemRepresentation { sourcePath -> Int32 in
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
        sourceParent: Int32, sourceName: String, destinationParent: Int32, destinationName: String,
        sourceParentURL: URL, destinationParentURL: URL, sourceInfo: stat,
        streamingBuffer: CopyContext, bytesCopied: inout Int64, progress: @escaping @Sendable (Int64) -> Void
    ) throws {
        try streamingBuffer.cancellation.check()
        let sourceDescriptor = sourceName.withCString { Darwin.openat(sourceParent, $0, O_RDONLY | O_NOFOLLOW) }
        guard sourceDescriptor >= 0 else { throw CorePOSIXError(code: errno, path: filePath(sourceParentURL, sourceName)) }
        defer { _ = Darwin.close(sourceDescriptor) }
        let destinationDescriptor = destinationName.withCString {
            Darwin.openat(destinationParent, $0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, sourceInfo.st_mode & 0o7777)
        }
        guard destinationDescriptor >= 0 else { throw CorePOSIXError(code: errno, path: filePath(destinationParentURL, destinationName)) }
        var keepOutput = false
        defer {
            _ = Darwin.close(destinationDescriptor)
            if !keepOutput {
                _ = destinationName.withCString { Darwin.unlinkat(destinationParent, $0, 0) }
            }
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
            bytesCopied += Int64(sourceInfo.st_size)
            progress(Int64(sourceInfo.st_size))
            return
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
            isCancelled: { streamingBuffer.cancellation.isCancelled }, progress: progress
        )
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
        callbackContext.report(totalBytes: Int64(sourceInfo.st_size))
        try streamingBuffer.cancellation.check()
        guard Darwin.fcopyfile(sourceDescriptor, destinationDescriptor, nil, UInt32(COPYFILE_METADATA)) == 0 else {
            throw CorePOSIXError(code: errno, path: filePath(destinationParentURL, destinationName))
        }
        bytesCopied += Int64(sourceInfo.st_size)
        keepOutput = true
    }

    private func hasCopyableExtendedAttributes(_ descriptor: Int32) -> Bool {
        withUnsafeTemporaryAllocation(of: CChar.self, capacity: 512) { names in
            let nameSize = Darwin.flistxattr(descriptor, names.baseAddress, names.count, 0)
            guard nameSize >= 0 else { return true }
            if nameSize == 0 { return false }

            // macOS 26 automatically attaches this system-managed provenance
            // attribute; the destination gets fresh provenance from the OS.
            let provenance = "com.apple.provenance".utf8
            guard nameSize == provenance.count + 1 else { return true }
            for (index, expected) in provenance.enumerated() {
                if UInt8(bitPattern: names[index]) != expected { return true }
            }
            return names[provenance.count] != 0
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



    private func removeNode(_ url: URL) throws {
        try Task.checkCancellation()
        let info = try fileStat(url)
        if (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) {
            for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: []) {
                try removeNode(child)
            }
            let result = url.withUnsafeFileSystemRepresentation { path in path.map { Darwin.rmdir($0) } ?? -1 }
            guard result == 0 else { throw CorePOSIXError(code: errno, path: url.path) }
        } else {
            let result = url.withUnsafeFileSystemRepresentation { path in path.map { Darwin.unlink($0) } ?? -1 }
            guard result == 0 else { throw CorePOSIXError(code: errno, path: url.path) }
        }
    }

    private func pathExists(_ url: URL) -> Bool {
        (try? fileStat(url)) != nil
    }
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

    var errorDescription: String? {
        switch self {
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


private func fileStat(_ url: URL) throws -> stat {
    var info = stat()
    let result = url.withUnsafeFileSystemRepresentation { path in path.map { Darwin.lstat($0, &info) } ?? -1 }
    guard result == 0 else { throw CorePOSIXError(code: errno, path: url.path) }
    return info
}
