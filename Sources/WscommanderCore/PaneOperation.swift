import Foundation
import Darwin
import os

public enum OperationResultLineFormatter {
    public static func format(name: String, status: String, reason: String? = nil) -> String {
        let result = reason.map { "\(status): \(reasonWithoutRepeatedName(name, from: $0))" } ?? status
        return "\(name) — \(result)"
    }

    public static func reasonWithoutRepeatedName(_ name: String, from reason: String) -> String {
        let replacement = String(localized: "this item")
        return reason
            .replacingOccurrences(of: "“\(name)”", with: replacement)
            .replacingOccurrences(of: "“\(name)\"", with: replacement)
            .replacingOccurrences(of: "\"\(name)\"", with: replacement)
    }
}

public enum PaneOperationKind: Sendable { case copy, move, rename, createDirectory, delete, extractFromArchive, pack }

/// How an operation answers "the destination already exists". `ask` shows the conflict sheet;
/// the other policies give the answer that sheet would give for every conflict of the operation.
public enum PaneConflictPolicy: String, Sendable, CaseIterable {
    case ask, skip, keepBoth, overwrite, overwriteOlder

    /// The preset answer for one conflict, or nil when the user must be asked: always for `ask`,
    /// and where the sheet would not offer the answer (Keep Both on a destination without it,
    /// Overwrite where the conflict cannot be overwritten, passed as `isTypeMismatch`: a
    /// file/folder clash, a rename onto a folder, a provider that cannot replace a file safely).
    public func presetResolution(isTypeMismatch: Bool, allowsKeepBoth: Bool) -> ConflictResolution? {
        switch self {
        case .ask: nil
        case .skip: .skipAll
        case .keepBoth: allowsKeepBoth ? .keepBothAll : nil
        case .overwrite: isTypeMismatch ? nil : .replaceAll
        case .overwriteOlder: isTypeMismatch ? nil : .replaceAllOlder
        }
    }
}

public struct PaneOperation: Sendable {
    public let id: UUID
    public let kind: PaneOperationKind
    public let sources: [PaneEntryReference]
    public let destination: PaneLocation?
    public let name: String?
    public let compressionMethod: ArchiveCompressionMethod
    public let settings: OperationSettings
    public let packOptions: ArchivePackOptions
    public let unpackOptions: ArchiveUnpackOptions
    public let conflictPolicy: PaneConflictPolicy
    /// Set only by the app for an interactive copy using a configured SMB route.
    public let directCopy: DirectCopyPlan?
    /// Set for automation API operations: a local source that is renamed, moved, or deleted is
    /// checked against these locations again immediately before it is touched.
    public let protectedLocations: ProtectedLocations?
    public init(id: UUID = UUID(), kind: PaneOperationKind, sources: [PaneEntryReference] = [], destination: PaneLocation? = nil, name: String? = nil,
                compressionMethod: ArchiveCompressionMethod = .deflate, settings: OperationSettings = .init(),
                packOptions: ArchivePackOptions = ArchivePackOptions(),
                unpackOptions: ArchiveUnpackOptions = ArchiveUnpackOptions(),
                conflictPolicy: PaneConflictPolicy = .ask,
                protectedLocations: ProtectedLocations? = nil, directCopy: DirectCopyPlan? = nil) {
        self.id = id
        self.kind = kind
        self.sources = sources
        self.destination = destination
        self.name = name
        self.compressionMethod = compressionMethod
        self.settings = settings
        self.packOptions = packOptions
        self.unpackOptions = unpackOptions
        self.conflictPolicy = conflictPolicy
        self.protectedLocations = protectedLocations
        self.directCopy = kind == .copy ? directCopy : nil
    }
    public func withSettings(_ settings: OperationSettings) -> Self {
        Self(id: id, kind: kind, sources: sources, destination: destination, name: name,
             compressionMethod: compressionMethod, settings: settings,
             packOptions: packOptions, unpackOptions: unpackOptions, conflictPolicy: conflictPolicy,
             protectedLocations: protectedLocations, directCopy: directCopy)
    }
    public func withConflictPolicy(_ conflictPolicy: PaneConflictPolicy) -> Self {
        Self(id: id, kind: kind, sources: sources, destination: destination, name: name,
             compressionMethod: compressionMethod, settings: settings,
             packOptions: packOptions, unpackOptions: unpackOptions, conflictPolicy: conflictPolicy,
             protectedLocations: protectedLocations, directCopy: directCopy)
    }
    public func protecting(_ protectedLocations: ProtectedLocations) -> Self {
        Self(id: id, kind: kind, sources: sources, destination: destination, name: name,
             compressionMethod: compressionMethod, settings: settings,
             packOptions: packOptions, unpackOptions: unpackOptions, conflictPolicy: conflictPolicy,
             protectedLocations: protectedLocations, directCopy: directCopy)
    }
    /// Copies sources into `destination`; a `name` gives the single source a new name there.
    public static func copy(_ sources: [PaneEntryReference], to destination: PaneLocation, named name: String? = nil) -> Self {
        .init(kind: .copy, sources: sources, destination: destination, name: name)
    }
    /// Moves sources into `destination`; a `name` gives the single source a new name there.
    public static func move(_ sources: [PaneEntryReference], to destination: PaneLocation, named name: String? = nil) -> Self {
        .init(kind: .move, sources: sources, destination: destination, name: name)
    }
    public static func extract(_ sources: [PaneEntryReference], to destination: PaneLocation,
                               options: ArchiveUnpackOptions = ArchiveUnpackOptions()) -> Self {
        .init(kind: .extractFromArchive, sources: sources, destination: destination, unpackOptions: options)
    }
    /// Creates archive output from local entries at a destination location.
    public static func pack(_ sources: [PaneEntryReference], named name: String, into destination: PaneLocation,
                            options: ArchivePackOptions = ArchivePackOptions()) -> Self {
        .init(kind: .pack, sources: sources, destination: destination, name: name, packOptions: options)
    }
    public static func createDirectory(named name: String, in destination: PaneLocation) -> Self { .init(kind: .createDirectory, destination: destination, name: name) }
    public static func rename(_ source: PaneEntryReference, to name: String) -> Self { .init(kind: .rename, sources: [source], name: name) }
    public static func delete(_ sources: [PaneEntryReference]) -> Self { .init(kind: .delete, sources: sources) }
    public var itemCount: Int {
        switch kind {
        case .pack: return packOptions.separateArchives ? sources.count : 1
        default: return max(1, sources.count)
        }
    }
}

public struct PaneFileConflict: Sendable, Equatable {
    public let source: PaneEntryReference?
    public let destination: PaneEntryReference
    public let sourceInfo: ConflictItemInfo?
    public let destinationInfo: ConflictItemInfo?
    /// Whether the destination provider can transfer the source under a unique sibling name.
    public let allowsKeepBoth: Bool
    /// False when the operation never replaces this destination: a rename involving a folder, or
    /// a rename where the provider cannot replace a file in one atomic step.
    public let allowsOverwrite: Bool
    /// See `FileConflict.isAskedAgain`: the destination changed after this conflict was answered
    /// with Replace, so it is asked again, and no remembered answer applies to it.
    public let isAskedAgain: Bool
    /// An upload onto a file on a server that cannot replace a file safely
    /// (`RemoteFileSystem.canReplaceUploadedFile`): Overwrite is not an answer, Keep Both is.
    public let serverCannotReplace: Bool
    public init(source: PaneEntryReference?, destination: PaneEntryReference,
                sourceInfo: ConflictItemInfo? = nil, destinationInfo: ConflictItemInfo? = nil,
                allowsKeepBoth: Bool = false, allowsOverwrite: Bool = true, isAskedAgain: Bool = false,
                serverCannotReplace: Bool = false) {
        self.source = source; self.destination = destination
        self.sourceInfo = sourceInfo; self.destinationInfo = destinationInfo
        self.allowsKeepBoth = allowsKeepBoth || serverCannotReplace
        self.allowsOverwrite = allowsOverwrite && !serverCannotReplace
        self.isAskedAgain = isAskedAgain
        self.serverCannotReplace = serverCannotReplace
    }
    init(_ conflict: FileConflict) {
        self.init(source: conflict.source.map(PaneEntryReference.local), destination: .local(conflict.destination),
                  sourceInfo: conflict.sourceInfo, destinationInfo: conflict.destinationInfo, allowsKeepBoth: true,
                  allowsOverwrite: conflict.allowsOverwrite, isAskedAgain: conflict.isAskedAgain)
    }
    public var isTypeMismatch: Bool {
        guard let sourceInfo, let destinationInfo else { return false }
        return sourceInfo.isDirectory != destinationInfo.isDirectory
    }
    /// Whether Overwrite is an answer to this conflict.
    public var canOverwrite: Bool { allowsOverwrite && !isTypeMismatch }
}

/// A rename whose new name the provider could not show to be unused (an FTP server without
/// usable `MLST` and `MLSD` answers). Carrying it out may replace an existing item, so it is
/// never answered by a conflict policy or a remembered decision: only by the user.
public struct PaneUnconfirmedName: Sendable, Equatable {
    public let source: PaneEntryReference
    public let destination: PaneEntryReference
    public init(source: PaneEntryReference, destination: PaneEntryReference) {
        self.source = source
        self.destination = destination
    }
    /// The name that may already be in use.
    public var name: String {
        switch destination {
        case .local(let url): url.lastPathComponent
        case .archive(_, let path), .remote(_, let path): (path as NSString).lastPathComponent
        }
    }
}

public enum PaneOperationOutcome: Sendable, Equatable {
    case completed, skipped, failed(String), cancelled, unsupported(String)
    /// A move that copied the item and kept its source, with the sentence that says why: the
    /// destination is a server that computes no digest of a file, so nothing shows that the
    /// upload is what is there. The copy is in place, and the operation goes on with its next item.
    case copied(String)
}
public struct PaneOperationItemResult: Sendable, Equatable {
    public let source: PaneEntryReference?
    public let destination: PaneEntryReference?
    public let outcome: PaneOperationOutcome
    public init(source: PaneEntryReference?, destination: PaneEntryReference?, outcome: PaneOperationOutcome) { self.source = source; self.destination = destination; self.outcome = outcome }
}
public struct PaneOperationReport: Sendable, Equatable {
    public let items: [PaneOperationItemResult]
    public let wasCancelled: Bool
    public init(items: [PaneOperationItemResult], wasCancelled: Bool) { self.items = items; self.wasCancelled = wasCancelled }
    public var succeeded: Bool { !wasCancelled && !items.isEmpty && items.allSatisfy { $0.outcome == .completed || $0.outcome == .skipped } }
}

public struct PaneFileOperations: Sendable {
    public typealias ConflictResolver = @Sendable (PaneFileConflict) async -> ConflictResolution
    /// Asks the user whether to carry out a rename whose new name may be in use. True continues.
    public typealias UnconfirmedNameConfirmation = @Sendable (PaneUnconfirmedName) async -> Bool
    /// Returns true if admission or pause made this task wait between selected items.
    typealias TransferCheckpoint = @Sendable () async throws -> Bool
    @TaskLocal private static var pinnedRemoteGenerations: [String: Int]?
    private let local: any FileOperations
    private let remote: RemotePaneLocationProvider
    public init(local: any FileOperations = LocalFileOperations(), remote: RemotePaneLocationProvider) { self.local = local; self.remote = remote }

    /// A UI rename bypasses FIFO only after reserving its paths against started operations.
    /// Dedicated API requests use `perform` through the queue, with their existing authority.
    public func renameInteractively(_ source: InteractiveRenameSource, to name: String, settings: OperationSettings,
                                    admission: OperationAdmissionOrder,
                                    resolveConflict: @escaping ConflictResolver,
                                    confirmUnconfirmedName: @escaping UnconfirmedNameConfirmation) async -> PaneOperationReport {
        let operation = PaneOperation.rename(source.reference, to: name).withSettings(settings)
        do {
            try source.validateName(name)
            try Task.checkCancellation()
            try admission.beginInteractiveRename(operation.id, source: source.reference, name: name)
        } catch {
            let cancelled = error is CancellationError
            return PaneOperationReport(items: [
                .init(source: source.reference, destination: nil, outcome: cancelled ? .cancelled : .failed(error.localizedDescription))
            ], wasCancelled: cancelled)
        }
        defer { admission.release(operation.id) }
        return await InteractiveRenameSource.$current.withValue(source) {
            await perform(operation, resolveConflict: resolveConflict, confirmUnconfirmedName: confirmUnconfirmedName)
        }
    }

    /// `confirmUnconfirmedName` is asked before a rename whose new name the provider cannot show
    /// to be unused; the operation's conflict policy never answers it. Without it the rename is cancelled.
    public func perform(_ operation: PaneOperation, resolveConflict: @escaping ConflictResolver = { _ in .cancelRemaining },
                        confirmUnconfirmedName: @escaping UnconfirmedNameConfirmation = { _ in false },
                        progress: @escaping @Sendable (FileOperationProgress) -> Void = { _ in }) async -> PaneOperationReport {
        await perform(operation, resolveConflict: resolveConflict, confirmUnconfirmedName: confirmUnconfirmedName,
                      remoteGenerations: transferGenerations(for: operation), beforeTransferItem: nil, progress: progress)
    }

    /// Only a user transfer within one WebDAV account can run on the server.
    /// The automation API retains its existing remote-to-remote restriction.
    func isWebDAVTransfer(_ operation: PaneOperation) -> Bool {
        guard operation.kind == .copy || operation.kind == .move, operation.protectedLocations == nil,
              operation.name == nil, !operation.sources.isEmpty, case .remote(let id, _) = operation.destination,
              remote.profile(profileID: id)?.protocolKind == .webdav else { return false }
        return operation.sources.allSatisfy {
            guard case .remote(let other, _) = $0 else { return false }
            return other == id
        }
    }

    /// Capture in the launch turn. A lookup delayed by a conflict, pause, or background
    /// handoff can then use only the generation this task started with.
    func transferGenerations(for operation: PaneOperation) -> [String: Int]? {
        switch operation.kind {
        case .copy, .move, .extractFromArchive:
            var profiles = Set(operation.sources.compactMap { source -> String? in
                if case .remote(let id, _) = source { return id }
                return nil
            })
            if case .remote(let id, _) = operation.destination { profiles.insert(id) }
            return profiles.reduce(into: [:]) { $0[$1] = remote.sessions.generation(for: $1) }
        default:
            return nil
        }
    }

    func perform(_ operation: PaneOperation, resolveConflict: @escaping ConflictResolver,
                 confirmUnconfirmedName: @escaping UnconfirmedNameConfirmation,
                 remoteGenerations: [String: Int]?, beforeTransferItem: TransferCheckpoint?,
                 progress: @escaping @Sendable (FileOperationProgress) -> Void) async -> PaneOperationReport {
        if let directCopy = operation.directCopy {
            return await directCopy.perform(operation, beforeItem: beforeTransferItem, progress: progress)
        }
        return await Self.$pinnedRemoteGenerations.withValue(remoteGenerations) {
            await performItems(operation, resolveConflict: resolveConflict, confirmUnconfirmedName: confirmUnconfirmedName,
                               beforeTransferItem: beforeTransferItem, progress: progress)
        }
    }

    private func performItems(_ operation: PaneOperation, resolveConflict: @escaping ConflictResolver,
                              confirmUnconfirmedName: @escaping UnconfirmedNameConfirmation,
                              beforeTransferItem: TransferCheckpoint?,
                              progress: @escaping @Sendable (FileOperationProgress) -> Void) async -> PaneOperationReport {
        // Set for an automation API operation: what it may still do is asked again as it runs.
        let authority = OperationAuthority.current
        let answers = ConflictAnswers(policy: operation.conflictPolicy, authority: authority, ask: resolveConflict)
        let resolveConflict: ConflictResolver = { await answers.resolve($0) }
        var results: [PaneOperationItemResult] = []
        let total = operation.itemCount
        let reporter = PaneOperationProgressReporter(totalItems: total, deliver: progress)
        do {
            try Task.checkCancellation()
            try authority?.requireFileChanges()
            switch operation.kind {
            case .createDirectory:
                guard let destination = operation.destination, let name = operation.name else {
                    return unsupported(operation, String(localized: "Missing directory name or destination", bundle: .main, comment: "Pane operation error."))
                }
                let createdDestination: PaneEntryReference?
                switch destination {
                case .local(let url):
                    let target = url.appendingPathComponent(name, isDirectory: true)
                    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
                    createdDestination = .local(target)
                case .remote(let id, let path):
                    let target = Self.join(path, name)
                    try await remoteFileSystem(id).makeDirectory(path: target)
                    createdDestination = .remote(profileID: id, path: target)
                case .archive(let archiveURL, let innerPath):
                    let format = try await writableArchiveFormat(at: archiveURL)
                    let path = try archiveChildPath(innerPath, name)
                    let version = try ArchiveVersion(of: archiveURL)
                    // A taken name means "already exists", as in a local folder. A new folder never
                    // replaces an entry: removing a folder's path would remove everything in it.
                    guard try archiveMutationEntryMap(at: archiveURL, format: format)[path] == nil else {
                        throw CorePOSIXError(code: EEXIST, path: path)
                    }
                    var plan = ArchiveMutationPlan()
                    plan.directories.insert(path)
                    _ = try await modifyArchive(archiveURL, format: format, plan: plan, expecting: version)
                    createdDestination = .archive(archiveURL: archiveURL, path: path)
                }
                results.append(.init(source: nil, destination: createdDestination, outcome: .completed))
            case .rename:
                guard let source = operation.sources.first, let name = operation.name else { return unsupported(operation, String(localized: "Missing source or destination name", bundle: .main, comment: "Pane operation error.")) }
                switch source {
                case .local(let url):
                    try operation.protectedLocations?.validate(url)
                    let target = url.deletingLastPathComponent().appendingPathComponent(name)
                    // An occupied name is always a conflict and is never merged into. Only a file
                    // renamed onto a file may overwrite; the engine checks the source against the
                    // protected locations again right before it renames.
                    let report = await configuredLocalOperations(operation.settings, protecting: operation.protectedLocations).perform(
                        .rename(source: url, destination: target),
                        resolveConflict: { await resolveConflict(PaneFileConflict($0)) }, progress: { _ in }
                    )
                    try check(report)
                    let item = report.items.first
                    results.append(.init(source: source, destination: item?.destination.map(PaneEntryReference.local) ?? .local(target),
                                         outcome: item?.outcome == .skipped ? .skipped : .completed))
                case .remote(let id, let path):
                    let parent = (path as NSString).deletingLastPathComponent
                    let target = Self.join(parent, name)
                    let destination = PaneEntryReference.remote(profileID: id, path: target)
                    guard !target.utf8.elementsEqual(path.utf8) else {
                        results.append(.init(source: source, destination: source, outcome: .completed))
                        break
                    }
                    let fileSystem = try await remoteFileSystem(id)
                    let interactiveSource = InteractiveRenameSource.current
                    /// Renames; a new name the provider cannot show to be unused is the user's
                    /// decision, whatever the conflict policy. A name shown as taken is a conflict.
                    func rename(to newPath: String) async throws {
                        if let interactiveSource {
                            try interactiveSource.requireUnchangedRemoteEntry(in: try await fileSystem.list(path: parent))
                        }
                        do {
                            try await fileSystem.rename(from: path, to: newPath)
                        } catch RemoteFileSystemError.absenceUnconfirmed {
                            let warning = PaneUnconfirmedName(source: source, destination: .remote(profileID: id, path: newPath))
                            guard await confirmUnconfirmedName(warning) else { throw CancellationError() }
                            if let interactiveSource {
                                try interactiveSource.requireUnchangedRemoteEntry(in: try await fileSystem.list(path: parent))
                            }
                            // The warning can stay open for long: `fileSystem` asks the
                            // operation's permission again before it renames.
                            try await fileSystem.renameAcceptingUnconfirmedName(from: path, to: newPath)
                        }
                    }
                    do {
                        try await rename(to: target)
                        results.append(.init(source: source, destination: destination, outcome: .completed))
                    } catch RemoteFileSystemError.conflict {
                        // Nothing is deleted to make room. Overwrite is offered only for a file onto
                        // a file, and only where the provider replaces it in one atomic step.
                        let listing = try await fileSystem.list(path: parent)
                        let sourceEntry = listing.first { $0.name.utf8.elementsEqual((path as NSString).lastPathComponent.utf8) }
                        let occupant = listing.first { $0.name.utf8.elementsEqual(name.utf8) }
                        var canReplace = false
                        if let sourceEntry, let occupant, !sourceEntry.isDirectory, !occupant.isDirectory {
                            canReplace = await fileSystem.canRenameReplacingFile()
                        }
                        let conflict = PaneFileConflict(
                            source: source, destination: destination,
                            sourceInfo: sourceEntry.map(Self.conflictInfo), destinationInfo: occupant.map(Self.conflictInfo),
                            allowsKeepBoth: true, allowsOverwrite: canReplace
                        )
                        let decision = await resolveConflict(conflict)
                        // The sheet can stay open for long: the permission is asked again after it.
                        try authority?.requireFileChanges()
                        switch decision {
                        case .skip, .skipAll:
                            results.append(.init(source: source, destination: nil, outcome: .skipped))
                        case .keepBoth, .keepBothAll:
                            var taken = Set(listing.map(\.name))
                            var renamed: String?
                            for _ in 0..<64 where renamed == nil {
                                let candidate = ConflictNaming.keepBothName(for: name, isDirectory: sourceEntry?.isDirectory ?? false) {
                                    taken.contains($0)
                                }
                                do {
                                    try await rename(to: Self.join(parent, candidate))
                                    renamed = candidate
                                } catch RemoteFileSystemError.conflict {
                                    taken.insert(candidate)
                                }
                            }
                            guard let renamed else { throw RemoteFileSystemError.conflict(target) }
                            results.append(.init(source: source, destination: .remote(profileID: id, path: Self.join(parent, renamed)),
                                                 outcome: .completed))
                        case .replace, .replaceAll, .replaceAllOlder:
                            guard conflict.canOverwrite else { throw PaneOperationFailure.failed(Self.renameCannotReplace(name)) }
                            if let interactiveSource {
                                let current = try await fileSystem.list(path: parent)
                                try interactiveSource.requireUnchangedRemoteEntry(in: current)
                                guard current.first(where: { $0.name.utf8.elementsEqual(name.utf8) }) == occupant else {
                                    throw InteractiveRenameError.destinationChanged
                                }
                            }
                            // An Overwrite the operation's policy gave is asked for again
                            // directly before the request; one it may no longer give ends the item.
                            do { try await fileSystem.renameReplacingFile(from: path, to: target) }
                            catch is OperationAuthority.AnswerWithdrawn { throw OperationAuthority.Revoked() }
                            results.append(.init(source: source, destination: destination, outcome: .completed))
                        case .cancelRemaining: throw CancellationError()
                        }
                    }
                case .archive(let archiveURL, let sourcePath):
                    let format = try await writableArchiveFormat(at: archiveURL)
                    // The conflict decision below is about these entries, so the rewrite is
                    // committed only while the archive file is still this version.
                    let version = try ArchiveVersion(of: archiveURL)
                    if let expected = InteractiveRenameSource.current?.localVersion {
                        guard let current = try localEngine.entryVersion(at: archiveURL.resolvingSymlinksInPath()),
                              expected.matches(current) else { throw InteractiveRenameError.sourceChanged }
                    }
                    let entries = try archiveMutationEntryMap(at: archiveURL, format: format)
                    guard let sourceEntry = entries[sourcePath] else {
                        throw ArchiveError.invalidArchive("archive entry not found: \(sourcePath)")
                    }
                    let parent = (sourcePath as NSString).deletingLastPathComponent
                    let parentPath = parent == "." ? "" : parent
                    var targetPath = try archiveChildPath(parentPath, name)
                    if targetPath == sourcePath {
                        results.append(.init(source: source, destination: source, outcome: .completed))
                        break
                    }
                    var plan = ArchiveMutationPlan()
                    var replaced: [PaneEntryReference] = []
                    if let occupant = entries[targetPath] {
                        // The archive is rewritten to a staged copy, so replacing a file is safe. A
                        // folder is never replaced or merged into: its entries would be removed.
                        let conflict = PaneFileConflict(
                            source: source, destination: .archive(archiveURL: archiveURL, path: targetPath),
                            sourceInfo: ConflictItemInfo(isDirectory: sourceEntry.isDirectory, size: nil, modificationDate: nil),
                            destinationInfo: ConflictItemInfo(isDirectory: occupant.isDirectory, size: nil, modificationDate: nil),
                            allowsKeepBoth: true, allowsOverwrite: !sourceEntry.isDirectory && !occupant.isDirectory
                        )
                        /// The answer was given for the entries shown: both must still be there
                        /// as the same kind of item, in the same version of the archive file.
                        func entriesAfterDecision() throws -> [String: ArchiveMutationEntry] {
                            let current = try archiveMutationEntryMap(at: archiveURL, format: format)
                            guard try ArchiveVersion(of: archiveURL) == version,
                                  current[sourcePath]?.isDirectory == sourceEntry.isDirectory,
                                  current[targetPath]?.isDirectory == occupant.isDirectory else {
                                throw Self.archiveChanged(archiveURL)
                            }
                            return current
                        }
                        switch await resolveConflict(conflict) {
                        case .skip, .skipAll:
                            results.append(.init(source: source, destination: nil, outcome: .skipped))
                        case .keepBoth, .keepBothAll:
                            let current = try entriesAfterDecision()
                            let free = ConflictNaming.keepBothName(for: name, isDirectory: sourceEntry.isDirectory) {
                                current[parentPath.isEmpty ? $0 : parentPath + "/" + $0] != nil
                            }
                            targetPath = try archiveChildPath(parentPath, free)
                        case .replace, .replaceAll, .replaceAllOlder:
                            guard conflict.canOverwrite else { throw PaneOperationFailure.failed(Self.renameCannotReplace(name)) }
                            _ = try entriesAfterDecision()
                            plan.removals.insert(targetPath)
                            replaced.append(conflict.destination)
                        case .cancelRemaining: throw CancellationError()
                        }
                    }
                    if !results.contains(where: { $0.source == source }) {
                        plan.renames[sourcePath] = targetPath
                        _ = try await modifyArchive(archiveURL, format: format, plan: plan, expecting: version, replacing: replaced)
                        results.append(.init(source: source,
                                             destination: .archive(archiveURL: archiveURL, path: targetPath),
                                             outcome: .completed))
                    }
                }
            case .delete:
                for (index, source) in operation.sources.enumerated() {
                    try Task.checkCancellation()
                    try authority?.requireRemoval()
                    switch source {
                    case .local(let url):
                        // An automation API delete works on folders it holds open and asks where
                        // each of them is before it takes an entry out of it.
                        if let protected = operation.protectedLocations {
                            try localEngine.removeItem(url, protecting: protected)
                        } else {
                            try FileManager.default.removeItem(at: url)
                        }
                    case .remote(let id, let path):
                        // RemoteEntry metadata determines directory-ness without converting the reference to a URL.
                        let parent = (path as NSString).deletingLastPathComponent
                        let name = (path as NSString).lastPathComponent
                        let fileSystem = try await remoteFileSystem(id)
                        let entry = try await fileSystem.list(path: parent).first { $0.name.utf8.elementsEqual(name.utf8) }
                        // The listing can take long: `fileSystem` asks the permission again before it deletes.
                        try await fileSystem.delete(path: path, isDirectory: entry?.isDirectory ?? false)
                    case .archive(let archiveURL, let path):
                        let format = try await writableArchiveFormat(at: archiveURL)
                        let version = try ArchiveVersion(of: archiveURL)
                        guard try archiveMutationEntryMap(at: archiveURL, format: format)[path] != nil else {
                            throw ArchiveError.invalidArchive("archive entry not found: \(path)")
                        }
                        var plan = ArchiveMutationPlan()
                        plan.removals.insert(path)
                        _ = try await modifyArchive(archiveURL, format: format, plan: plan, expecting: version, isRequestedRemoval: true)
                    }
                    progress(reporter.completed(index: index + 1, path: label(source)))
                    results.append(.init(source: source, destination: nil, outcome: .completed))
                }
            case .pack:
                guard let destination = operation.destination, let name = operation.name else {
                    return unsupported(operation, String(localized: "Missing archive name or destination", bundle: .main, comment: "Pane operation error."))
                }
                let destinationFolder: URL
                switch destination {
                case .local(let url): destinationFolder = url
                case .archive: return unsupported(operation, String(localized: "Packing into an archive is unsupported", bundle: .main, comment: "Pane operation error."))
                case .remote: return unsupported(operation, String(localized: "Packing directly to a remote pane is unsupported", bundle: .main, comment: "Pane operation error."))
                }
                let sources = operation.sources.compactMap { reference -> URL? in
                    guard case .local(let url) = reference else { return nil }
                    return url
                }
                guard !sources.isEmpty, sources.count == operation.sources.count else {
                    return unsupported(operation, String(localized: "Pack requires one or more local entries", bundle: .main, comment: "Pane operation error."))
                }
                let options = operation.packOptions
                if options.separateArchives {
                    for (index, pair) in zip(operation.sources, sources).enumerated() {
                        try Task.checkCancellation()
                        try authority?.requireFileChanges()
                        let (sourceReference, sourceURL) = pair
                        let archiveURL = destinationFolder.appendingPathComponent(
                            options.format.archiveFilename(for: sourceURL.lastPathComponent)
                        )
                        let commit = try await createArchive(
                            from: [sourceURL], sourceReference: sourceReference, at: archiveURL,
                            options: options, resolveConflict: resolveConflict
                        ) { path, bytes, _ in
                            progress(reporter.transferred(bytes, index: index, path: path))
                        }
                        let skipped = Self.shouldPreservePackSource(
                            sourceURL, options: options, skippedSymlinks: commit.skippedSymlinks
                        )
                        var outcome: PaneOperationOutcome = commit.created && !skipped ? .completed : .skipped
                        if commit.created && options.moveSources && !skipped,
                           let failure = removePackedSource(sourceURL, commit: commit, protecting: operation.protectedLocations,
                                                            ownUnlinks: .init()) {
                            outcome = .failed(failure)
                        }
                        results.append(.init(source: sourceReference,
                                             destination: commit.created ? .local(archiveURL) : nil,
                                             outcome: outcome))
                        progress(reporter.completed(index: index + 1, path: archiveURL.path))
                    }
                } else {
                    let archiveURL = destinationFolder.appendingPathComponent(
                        options.format.archiveFilename(for: name)
                    )
                    let commit = try await createArchive(
                        from: sources, sourceReference: operation.sources.first, at: archiveURL,
                        options: options, resolveConflict: resolveConflict
                    ) { path, bytes, _ in
                        progress(reporter.transferred(bytes, index: 0, path: path))
                    }
                    results.append(.init(source: nil, destination: commit.created ? .local(archiveURL) : nil,
                                         outcome: commit.created ? .completed : .skipped))
                    if commit.created && options.moveSources {
                        // The sources were all recorded before the archive was written, so two of
                        // them can be names of one file: what removing one does to it is kept
                        // for the removal of the other.
                        let ownUnlinks = LocalFileOperations.OwnUnlinks()
                        for (sourceReference, sourceURL) in zip(operation.sources, sources)
                        where !Self.shouldPreservePackSource(
                            sourceURL, options: options, skippedSymlinks: commit.skippedSymlinks
                        ) {
                            if let failure = removePackedSource(sourceURL, commit: commit, protecting: operation.protectedLocations,
                                                                ownUnlinks: ownUnlinks) {
                                results.append(.init(source: sourceReference, destination: nil, outcome: .failed(failure)))
                            }
                        }
                    }
                    for (sourceReference, sourceURL) in zip(operation.sources, sources)
                    where Self.shouldPreservePackSource(
                        sourceURL, options: options, skippedSymlinks: commit.skippedSymlinks
                    ) {
                        results.append(.init(source: sourceReference, destination: nil, outcome: .skipped))
                    }
                    progress(reporter.completed(index: 1, path: archiveURL.path))
                }
            case .copy, .move, .extractFromArchive:
                guard let destination = operation.destination else {
                    return unsupported(operation, String(localized: "Missing destination", bundle: .main, comment: "Pane operation error."))
                }
                if case .archive = destination, operation.kind == .extractFromArchive {
                    return unsupported(operation, String(localized: "Unpacking into an archive is unsupported", bundle: .main, comment: "Pane operation error."))
                }
                // Keep Both names avoid every name this batch writes, even though each item is a separate engine call.
                let targetName = operation.kind == .extractFromArchive ? nil : operation.name
                let batchNames = targetName.map { Set([$0]) } ?? Set(operation.sources.compactMap { source -> String? in
                    switch source {
                    case .local(let url): url.lastPathComponent
                    case .archive(_, let path), .remote(_, let path):
                        path.isEmpty ? nil : (path as NSString).lastPathComponent
                    }
                })
                let checks = beforeTransferItem != nil
                    ? TransferPathChecks(sources: operation.sources, destination: destination, local: localEngine) : nil
                var archiveVersions = checks?.archives ?? [:]
                let remoteSources = checks != nil
                    ? try await remoteSourceListings(in: Self.remoteParents(of: operation.sources[...]), whenAvailable: true) : [:]
                let byteProgress = try await transferByteProgress(for: operation, to: destination, checks: checks,
                                                                  remoteSources: remoteSources, deliver: progress)
                defer { byteProgress?.finish() }
                var resumedRemoteSources: [PaneLocation: [Data: RemoteEntry]]?
                for (index, source) in operation.sources.enumerated() {
                    try Task.checkCancellation()
                    if try await beforeTransferItem?() == true {
                        let parents = Self.remoteParents(of: operation.sources.dropFirst(index)).intersection(remoteSources.keys)
                        resumedRemoteSources = try await remoteSourceListings(in: parents, whenAvailable: false)
                    }
                    let itemProgress = byteProgress?.beginItem(index, path: label(source))
                    try Task.checkCancellation()
                    try authority?.requireFileChanges()
                    if let checks {
                        if case .local(let folder) = destination {
                            guard let expected = checks.localDestination,
                                  let current = try? localEngine.directoryVersion(at: folder),
                                  expected.matchesIdentity(current) else {
                                throw PaneOperationFailure.failed(String(localized: "The destination folder changed during the transfer: \(folder.path)", bundle: .main, comment: "Transfer error when the selected destination path leads to a different folder."))
                            }
                        }
                        switch source {
                        case .local(let url):
                            guard let expected = checks.local[url], let current = try? localEngine.entryAndParent(at: url),
                                  expected.parent == current.parent, expected.version.matchesIdentity(current.version) else {
                                throw PaneOperationFailure.failed(Self.sourceChanged(url.path))
                            }
                        case .archive(let url, _):
                            guard let expected = archiveVersions[url], try ArchiveVersion(of: url) == expected else {
                                throw Self.archiveChanged(url)
                            }
                        case .remote(let id, let path):
                            let parent = Self.remoteParent(id, path)
                            let name = (path as NSString).lastPathComponent
                            if let before = remoteSources[parent] {
                                guard let expected = before[Data(name.utf8)],
                                      resumedRemoteSources == nil || resumedRemoteSources?[parent]?[Data(name.utf8)] == expected else {
                                    throw PaneOperationFailure.failed(Self.sourceChanged(path))
                                }
                            }
                        }
                    }
                    if operation.kind == .move, case .local(let url) = source {
                        try operation.protectedLocations?.validate(url)
                    }
                    var targetDestination = destination
                    if operation.kind == .extractFromArchive,
                       operation.unpackOptions.separateSubdirectories,
                       case .archive(let archiveURL, let path) = source,
                       path.isEmpty {
                        targetDestination = try await unpackDestination(for: archiveURL, in: destination)
                    }
                    let unpackOptions = operation.kind == .extractFromArchive
                        ? operation.unpackOptions : ArchiveUnpackOptions()
                    let selectedPaths = checks.map { checks in
                        let localSource: LocalFileOperations.EntryAndParent? = if case .local(let url) = source { checks.local[url] } else { nil }
                        return LocalFileOperations.TransferPaths(source: localSource, destination: checks.localDestination)
                    }
                    let destinationVersion: ArchiveVersion?
                    if checks != nil, case .archive(let url, _) = destination {
                        guard let version = archiveVersions[url] else { throw Self.archiveChanged(url) }
                        destinationVersion = version
                    } else {
                        destinationVersion = nil
                    }
                    let target = try await LocalFileOperations.$transferPaths.withValue(selectedPaths) {
                        try await copy(
                            source, destination: targetDestination, settings: operation.settings,
                            conflict: resolveConflict, unpackOptions: unpackOptions, move: operation.kind == .move,
                            batchNames: batchNames, targetName: targetName, protecting: operation.protectedLocations,
                            destinationVersion: destinationVersion, byteProgress: itemProgress
                        ) { transferred in
                            progress(reporter.transferred(transferred, index: index, path: label(source)))
                        }
                    }
                    if checks != nil, case .archive(let url, _) = destination, let rewrite = target.archiveRewrite {
                        archiveVersions[url] = rewrite.committedVersion
                    }
                    if target.skipped {
                        itemProgress?.discard()
                        results.append(.init(source: source, destination: nil, outcome: .skipped))
                    } else if case .move = operation.kind, let kept = target.sourceKept {
                        // The move only copied: the source stays, and the item says so.
                        results.append(.init(source: source, destination: target.reference, outcome: .copied(kept)))
                    } else {
                        if case .move = operation.kind, !target.sourceHandled, target.fullyTransferred {
                            // Cross-provider moves are copy-then-delete; the source is removed only after a
                            // completed copy, and only as the copy read it.
                            do {
                                let version = try await LocalFileOperations.$transferPaths.withValue(selectedPaths) {
                                    try await target.removeSource?()
                                }
                                if checks != nil, case .archive(let url, _) = source { archiveVersions[url] = version }
                            } catch let stopped as OperationAuthority.Revoked {
                                // The copy is there; say so, and that the source is too.
                                throw PaneOperationFailure.failed(Self.sourceKept(label(source), reason: stopped.localizedDescription))
                            }
                        }
                        results.append(.init(source: source, destination: target.reference, outcome: .completed))
                    }
                    if let byteProgress { byteProgress.completeItem() }
                    else { progress(reporter.completed(index: index + 1, path: label(source))) }
                }
            }
        } catch is CancellationError {
            return PaneOperationReport(items: results + operation.sources.dropFirst(results.count).map { .init(source: $0, destination: nil, outcome: .cancelled) }, wasCancelled: true)
        } catch PaneOperationFailure.unsupported(let message) {
            results.append(.init(source: operation.sources.dropFirst(results.count).first, destination: nil, outcome: .unsupported(message)))
        } catch {
            let source = operation.sources.dropFirst(results.count).first
            results.append(.init(source: source, destination: nil, outcome: .failed(error.localizedDescription)))
            // An operation that stopped because its permission was turned off says so for every
            // item it did not get to.
            if authority?.isStopped == true {
                let stopped = OperationAuthority.Revoked().localizedDescription
                results += operation.sources.dropFirst(results.count).map { .init(source: $0, destination: nil, outcome: .failed(stopped)) }
            }
        }
        return PaneOperationReport(items: results, wasCancelled: false)
    }

    private func createArchive(
        from sources: [URL],
        sourceReference: PaneEntryReference?,
        at archiveURL: URL,
        options: ArchivePackOptions,
        resolveConflict: @escaping ConflictResolver,
        progress: @escaping @Sendable (String, UInt64, UInt64) -> Void
    ) async throws -> ArchiveCommitResult {
        var askedAgain = 0
        while true {
            try Task.checkCancellation()
            // A decision to replace is about the file that has the name now, as it is now.
            let existing = try localEngine.entryVersion(at: archiveURL)
            if existing != nil {
                switch await resolveConflict(PaneFileConflict(source: sourceReference, destination: .local(archiveURL),
                                                              isAskedAgain: askedAgain > 0)) {
                case .skip, .skipAll, .keepBoth, .keepBothAll: return ArchiveCommitResult(created: false, skippedSymlinks: [])
                case .replace, .replaceAll, .replaceAllOlder: try Task.checkCancellation()
                case .cancelRemaining: throw CancellationError()
                }
                // The conflict sheet can stay open for long: the permission is asked again after it.
                try OperationAuthority.current?.requireFileChanges()
            }
            let stagingURL = archiveURL.deletingLastPathComponent()
                .appendingPathComponent(".wscommander-pack-\(UUID().uuidString).\(options.format.filenameExtension)")
            var ownsStaged = true
            /// The staged archive as it was created; only that file is published or removed.
            var staged: StagedEntry.Identity?
            // Sources that are removed afterwards are recorded now, before the writer reads them.
            var snapshots: [URL: LocalFileOperations.SourceSnapshot] = [:]
            if options.moveSources {
                for source in sources { snapshots[source] = try localEngine.sourceSnapshot(of: source) }
            }
            let writerTask = Task.detached(priority: .userInitiated) {
                switch options.format {
                case .zip:
                    try ZipArchiveWriter.create(from: sources, at: stagingURL, options: options, progress: progress)
                case .tar:
                    try TarArchiveWriter.create(from: sources, at: stagingURL, options: options, progress: progress)
                case .tarGzip, .tarXZ, .tarBzip2, .sevenZip:
                    try BsdtarArchiveWriter.create(from: sources, at: stagingURL, options: options, progress: progress)
                default:
                    throw ArchiveProviderError.unsupportedFormat(options.format.rawValue)
                }
            }
            do {
                // A writer that fails removes what it created itself; one that succeeds says what it created.
                let creationResult = try await withTaskCancellationHandler {
                    try await writerTask.value
                } onCancel: {
                    writerTask.cancel()
                }
                staged = creationResult.created
                try Task.checkCancellation()
                try verifyArchive(at: stagingURL, format: options.format)
                // The archive replaces only the file the decision was about, in the state it had
                // then; a name that was free must still be free. Otherwise the question is asked
                // (again) on the next loop, about what has the name now.
                guard try mayReplace(existing, at: archiveURL) else { throw ArchiveError.conflict(archiveURL.path) }
                ownsStaged = false
                switch try localEngine.install(stagingURL, created: staged, at: archiveURL, replacing: existing) {
                case .installed:
                    return ArchiveCommitResult(created: true, skippedSymlinks: creationResult.skippedSymlinks,
                                               sourceSnapshots: snapshots)
                case .nameTaken:
                    break
                case .destinationChanged:
                    guard askedAgain < LocalFileOperations.repeatedQuestions else {
                        throw LocalFileOperations.discarding(stagingURL, created: staged, after: LocalFileOperations.destinationChanged(archiveURL, askedAgain: askedAgain))
                    }
                    askedAgain += 1
                }
                ownsStaged = true
            } catch ArchiveError.conflict {
                // A path created after the existence check is resolved on the next loop before retry.
            } catch {
                // An archive that is not published is removed, or the failure says where it remains.
                throw ownsStaged ? LocalFileOperations.discarding(stagingURL, created: staged, after: error) : error
            }
            if let leftover = LocalFileOperations.leftover(afterRemoving: stagingURL, created: staged) { throw PaneOperationFailure.failed(leftover) }
        }
    }

    private func verifyArchive(at url: URL, format: ArchiveFormat?) throws {
        if let format, try ArchiveFormat.detect(at: url) != format {
            throw ArchiveError.invalidArchive("created output does not match \(format.rawValue)")
        }
        guard try ArchiveBackendRegistry.shared.backend(at: url) != nil else {
            throw ArchiveError.invalidArchive("created output could not be read by its selected archive backend")
        }
    }
    private func unpackDestination(for archiveURL: URL, in destination: PaneLocation) async throws -> PaneLocation {
        let stem = ArchiveFormat.archiveStem(for: archiveURL)
        switch destination {
        case .local(let folder):
            let target = folder.appendingPathComponent(stem, isDirectory: true)
            var metadata = stat()
            if lstat(target.path, &metadata) == 0 {
                guard (metadata.st_mode & S_IFMT) == S_IFDIR else {
                    throw CorePOSIXError(code: EEXIST, path: target.path)
                }
            } else if errno == ENOENT {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            } else {
                throw CorePOSIXError(code: errno, path: target.path)
            }
            return .local(target)
        case .remote(let profileID, let path):
            let target = Self.join(path, stem)
            let fileSystem = try await remoteFileSystem(profileID)
            if let existing = try await fileSystem.list(path: path).first(where: { $0.name.utf8.elementsEqual(stem.utf8) }) {
                guard existing.isDirectory, !existing.isSymlink else {
                    throw RemoteFileSystemError.conflict(target)
                }
            } else {
                try await fileSystem.makeDirectory(path: target)
            }
            return .remote(profileID: profileID, path: target)
        case .archive:
            throw PaneOperationFailure.unsupported(String(localized: "Unpack destination cannot be an archive.", bundle: .main, comment: "Pane operation error."))
        }
    }
    private struct ArchiveCommitResult {
        let created: Bool
        let skippedSymlinks: [String]
        /// The sources of a pack that removes them, as they were before the writer read them.
        var sourceSnapshots: [URL: LocalFileOperations.SourceSnapshot] = [:]
    }

    private var localEngine: LocalFileOperations { (local as? LocalFileOperations) ?? LocalFileOperations() }

    /// Removes a local move source, limited to the entries that are unchanged since `snapshot`
    /// was taken, which was before the archive writer or the upload read them. The source is
    /// checked against the protected locations once more, because its path may name something
    /// else by now, and so is every folder of it that the removal holds open while it empties it.
    private func removeLocalSource(_ url: URL, unchangedSince snapshot: LocalFileOperations.SourceSnapshot,
                                   protecting protectedLocations: ProtectedLocations?,
                                   ownUnlinks: LocalFileOperations.OwnUnlinks = .init()) throws {
        // The engine asks again for the source and for every folder it empties below it.
        try localEngine.removeSource(url, unchangedSince: snapshot, protecting: protectedLocations, ownUnlinks: ownUnlinks)
    }

    /// Removes an extraction's staging folder with what the extraction recorded in it, while
    /// its name still holds the folder this operation created; anything else stays, in the
    /// folder or under its name. The removal works through folders it holds open and asks
    /// where each is before every entry it takes out; in an automation API operation it also
    /// asks that the folder is not at a protected location. The folder is the operation's
    /// own, so this is done without the operation's authority, also after it was stopped.
    /// Returns the sentences that name what stayed.
    private func removeStaging(_ staging: StagedEntry.Folder, protecting protectedLocations: ProtectedLocations?) -> String? {
        staging.remove(before: protectedLocations.map { localEngine.heldFolderCheck(protecting: $0) })
    }

    /// Creates the extraction folder `staging`, runs `body`, which works in it, and removes the
    /// folder afterwards. A folder that cannot be removed, or that holds something the
    /// operation did not put there, fails the item, after what `body` threw.
    ///
    /// In an automation API operation, what the readers write into the folder for `archive`
    /// is asked for before it is written and counts against the budget for extracted data
    /// until the folder has been removed (`ExpansionBudget.extraction`).
    private func usingStaging<T>(_ staging: URL, extracting archive: URL, protecting protectedLocations: ProtectedLocations?,
                                 _ body: (StagedEntry.Folder) async throws -> T) async throws -> T {
        let folder = try StagedEntry.createFolder(at: staging)
        let lease = ExpansionBudget.current?.lease(for: archive)
        // Given back when this returns, after the folder went.
        defer { withExtendedLifetime(lease) {} }
        let result: T
        do {
            result = try await ExpansionBudget.$extraction.withValue(lease) { try await body(folder) }
        } catch {
            guard let leftover = removeStaging(folder, protecting: protectedLocations) else { throw error }
            throw PaneOperationFailure.failed(error is CancellationError ? leftover : "\(error.localizedDescription) \(leftover)")
        }
        if let leftover = removeStaging(folder, protecting: protectedLocations) { throw PaneOperationFailure.failed(leftover) }
        return result
    }

    /// Removes a packed source; returns why something of it was kept, or nil.
    private func removePackedSource(_ url: URL, commit: ArchiveCommitResult,
                                    protecting protectedLocations: ProtectedLocations?,
                                    ownUnlinks: LocalFileOperations.OwnUnlinks) -> String? {
        guard let snapshot = commit.sourceSnapshots[url] else { return nil }
        do {
            try removeLocalSource(url, unchangedSince: snapshot, protecting: protectedLocations, ownUnlinks: ownUnlinks)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private static func shouldPreservePackSource(
        _ source: URL,
        options: ArchivePackOptions,
        skippedSymlinks: [String]
    ) -> Bool {
        let path = source.standardizedFileURL.path
        let prefix = path.hasSuffix("/") ? path : path + "/"
        if skippedSymlinks.contains(where: { $0 == path || $0.hasPrefix(prefix) }) {
            return true
        }
        guard !options.includeSubdirectories else { return false }
        var metadata = stat()
        guard lstat(path, &metadata) == 0 else { return true }
        return (metadata.st_mode & S_IFMT) == S_IFDIR
    }
    private struct ArchiveMutationEntry {
        let path: String
        let isDirectory: Bool
        let isSymlink: Bool
    }

    private func archiveMutationEntries(at url: URL, format: ArchiveFormat?) throws -> [ArchiveMutationEntry] {
        if let format, [.gzip, .xz, .bzip2].contains(format) {
            return try CompressedStreamArchiveReader(url: url, format: format).entries.map {
                ArchiveMutationEntry(path: $0.path, isDirectory: false, isSymlink: false)
            }
        }
        guard let backend = try ArchiveBackendRegistry.shared.backend(at: url) else {
            throw ArchiveProviderError.unsupportedFormat(format?.rawValue ?? "unknown")
        }
        return backend.entries.map {
            ArchiveMutationEntry(path: $0.path, isDirectory: $0.isDirectory, isSymlink: $0.isSymlink)
        }
    }
    private func archiveMutationEntryMap(
        at url: URL,
        format: ArchiveFormat?
    ) throws -> [String: ArchiveMutationEntry] {
        var result: [String: ArchiveMutationEntry] = [:]
        for entry in try archiveMutationEntries(at: url, format: format) {
            let path = entry.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            result[path] = entry
            let components = path.split(separator: "/")
            var parent = ""
            for component in components.dropLast() {
                parent = parent.isEmpty ? String(component) : parent + "/" + component
                if result[parent] == nil {
                    result[parent] = ArchiveMutationEntry(path: parent + "/", isDirectory: true, isSymlink: false)
                }
            }
        }
        return result
    }

    private func archiveAdditionPaths(from source: URL, destinationPath: String) throws -> [(path: String, isDirectory: Bool)] {
        var paths: [(path: String, isDirectory: Bool)] = []
        func append(_ url: URL, archivePath: String) throws {
            var metadata = stat()
            guard lstat(url.path, &metadata) == 0 else {
                throw CorePOSIXError(code: errno, path: url.path)
            }
            let type = metadata.st_mode & S_IFMT
            if type == S_IFLNK { return }
            if type == S_IFDIR {
                paths.append((archivePath + "/", true))
                let children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
                    .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                for child in children {
                    try append(child, archivePath: archivePath + "/" + child.lastPathComponent)
                }
            } else if type == S_IFREG {
                paths.append((archivePath, false))
            }
        }
        try append(source, archivePath: destinationPath)
        return paths
    }

    private func archiveChildPath(_ parent: String, _ name: String) throws -> String {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"),
              !name.contains("\\"), !name.contains("\0") else {
            throw TarArchiveError.unsafePath(name)
        }
        let base = parent.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return base.isEmpty ? name : base + "/" + name
    }

    /// A move out of an archive removes the entry afterwards. An automation API operation
    /// that will be refused that removal (`writableArchiveFormat`) is refused before it
    /// extracts anything, instead of copying and then keeping the entry.
    private func requireRemovableEntry(in archiveURL: URL, for move: Bool) async throws {
        if move, PathWritingTool.isAutomated { _ = try await writableArchiveFormat(at: archiveURL) }
    }

    private func writableArchiveFormat(at archiveURL: URL) async throws -> ArchiveFormat? {
        let cache = ArchiveDirectoryCache()
        let format = try await cache.format(at: archiveURL)
        func readOnly() throws -> Error {
            guard let definition = try ArchiveBackendRegistry.shared.definition(for: archiveURL) else {
                return PaneOperationFailure.unsupported(String(localized: "This archive format is read-only.", bundle: .main, comment: "Pane operation error."))
            }
            return ExternalArchiveError.readOnly(definition.displayName)
        }
        // An automation API operation changes only the archives this process rewrites itself,
        // ZIP and TAR. A compressed TAR and an external archiver's format are rewritten by a
        // program that writes by path; that is refused here, before anything is asked or
        // created, and before an archiver is started to list the archive.
        if PathWritingTool.isAutomated, format != .zip, format != .tar {
            guard try format?.isModifiable == true || ArchiveBackendRegistry.shared.definition(for: archiveURL)?.isWritable == true else {
                throw try readOnly()
            }
            throw PathWritingTool.Refused(use: .change, archive: archiveURL)
        }
        guard let backend = try await cache.writableBackend(at: archiveURL), backend.isWritable else { throw try readOnly() }
        return format
    }

    private func addToArchive(
        _ sourceURL: URL,
        archiveURL: URL,
        innerPath: String,
        conflict: @escaping ConflictResolver,
        move: Bool,
        protecting protectedLocations: ProtectedLocations?,
        expecting expectedVersion: ArchiveVersion?,
        progress: @escaping @Sendable (UInt64) -> Void
    ) async throws -> CopyResult {
        if let expectedVersion, (try? ArchiveVersion(of: archiveURL)) != expectedVersion {
            throw Self.archiveChanged(archiveURL)
        }
        let format = try await writableArchiveFormat(at: archiveURL)
        let version = try ArchiveVersion(of: archiveURL)
        if let expectedVersion, version != expectedVersion { throw Self.archiveChanged(archiveURL) }
        try localEngine.requireTransferSource(sourceURL)
        let destinationPath = try archiveChildPath(innerPath, sourceURL.lastPathComponent)
        let candidates = try archiveAdditionPaths(from: sourceURL, destinationPath: destinationPath)
        guard !candidates.isEmpty else { return CopyResult(reference: .archive(archiveURL: archiveURL, path: destinationPath), skipped: true) }

        var existing: [String: ArchiveMutationEntry] = [:]
        for entry in try archiveMutationEntries(at: archiveURL, format: format) {
            let path = entry.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            existing[path] = entry
            let components = path.split(separator: "/")
            var parent = ""
            for component in components.dropLast() {
                parent = parent.isEmpty ? String(component) : parent + "/" + component
                if existing[parent] == nil {
                    existing[parent] = ArchiveMutationEntry(path: parent + "/", isDirectory: true, isSymlink: false)
                }
            }
        }

        var removals = Set<String>()
        var exclusions = Set<String>()
        for candidate in candidates {
            let key = candidate.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard let conflictEntry = existing[key],
                  !(candidate.isDirectory && conflictEntry.isDirectory) else { continue }
            let conflictPath = PaneEntryReference.archive(archiveURL: archiveURL, path: key)
            switch await conflict(PaneFileConflict(source: .local(sourceURL), destination: conflictPath)) {
            case .skip, .skipAll, .keepBoth, .keepBothAll:
                exclusions.insert(candidate.path)
            case .replace, .replaceAll, .replaceAllOlder:
                removals.insert(candidate.path)
            case .cancelRemaining:
                throw CancellationError()
            }
        }
        if candidates.allSatisfy({ ArchiveMutationPaths.isRemoved($0.path, paths: exclusions) }) {
            return CopyResult(reference: .archive(archiveURL: archiveURL, path: destinationPath), skipped: true)
        }
        let plan = ArchiveMutationPlan(additions: [
            ArchiveAddition(source: sourceURL, path: destinationPath,
                            includeSubdirectories: true, excludedPaths: exclusions)
        ], removals: removals)
        // A move removes its source afterwards: record it now, before the archive reads it.
        try localEngine.requireTransferSource(sourceURL)
        let snapshot = move ? try localEngine.sourceSnapshot(of: sourceURL) : nil
        let replaced = removals.map { PaneEntryReference.archive(archiveURL: archiveURL, path: $0.trimmingCharacters(in: CharacterSet(charactersIn: "/"))) }
        let rewrite = try await modifyArchive(archiveURL, format: format, plan: plan, expecting: version, replacing: replaced) { _, bytes, _ in
            progress(bytes)
        }
        // Entries left out after a skipped conflict are not in the archive, so the source stays.
        return CopyResult(reference: .archive(archiveURL: archiveURL, path: destinationPath),
                          skipped: !rewrite.skippedSymlinks.isEmpty, fullyTransferred: exclusions.isEmpty,
                          removeSource: snapshot.map { snapshot in
                              { @Sendable in
                                  try removeLocalSource(sourceURL, unchangedSince: snapshot, protecting: protectedLocations)
                                  return nil
                              }
                          }, archiveRewrite: rewrite)
    }

    /// The archive whose entries an operation read, and the parent holding its directory entry.
    /// A parent alias can lead to a different link to the same file. The change time also
    /// catches an in-place rewrite that keeps the same size and restores the modification time.
    private struct ArchiveVersion: Sendable, Equatable {
        let parent: StagedEntry.Identity
        let identity: StagedEntry.Identity
        let size: off_t
        let modified: [Int]
        let changed: [Int]

        init(of url: URL) throws {
            self = try Self.withParent(of: url) { try Self(of: url, in: $0) }
        }

        init(of url: URL, in directory: Int32, followingLinks: Bool = true) throws {
            var info = stat()
            guard let parent = StagedEntry.identity(of: directory),
                  url.lastPathComponent.withCString({
                      fstatat(directory, $0, &info, followingLinks ? 0 : AT_SYMLINK_NOFOLLOW)
                  }) == 0 else {
                throw CorePOSIXError(code: errno, path: url.path)
            }
            self.parent = parent
            identity = StagedEntry.Identity(info)
            size = info.st_size
            modified = [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec]
            changed = [info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec]
        }

        static func withParent<T>(of archive: URL, _ body: (Int32) throws -> T) throws -> T {
            let parent = archive.deletingLastPathComponent()
            let directory = parent.withUnsafeFileSystemRepresentation { path in
                path.map { open($0, O_EXEC | O_DIRECTORY | O_CLOEXEC) } ?? -1
            }
            guard directory >= 0 else { throw CorePOSIXError(code: errno, path: parent.path) }
            defer { _ = close(directory) }
            return try body(directory)
        }

        /// Rename can change ctime. The published data must still be the staged file's data.
        func matchesPublication(of staged: Self) -> Bool {
            parent == staged.parent && identity == staged.identity && size == staged.size && modified == staged.modified
        }
    }

    private struct ArchiveRewrite: Sendable {
        let skippedSymlinks: [String]
        let committedVersion: ArchiveVersion?
    }

    /// Rewrites the archive to a staged copy and puts it in place. `version` is the archive file
    /// the plan was made from; the archive must be that version before it is read and still be
    /// it when the rewrite is put in place, so an archive replaced or changed meanwhile (for
    /// example while a conflict sheet was open) is left as it is. `isRequestedRemoval`: the
    /// plan carries out a delete the request itself asked for, which needs the permission a
    /// removal needs. A staged copy that is not put in place is removed; when it cannot be
    /// removed, the error says where it remains.
    private func modifyArchive(
        _ archiveURL: URL,
        format: ArchiveFormat?,
        plan: ArchiveMutationPlan,
        expecting version: ArchiveVersion,
        replacing replaced: [PaneEntryReference] = [],
        isRequestedRemoval: Bool = false,
        progress: @escaping @Sendable (String, UInt64, UInt64) -> Void = { _, _, _ in }
    ) async throws -> ArchiveRewrite {
        func requireUnchanged(in directory: Int32? = nil) throws {
            if isRequestedRemoval { try OperationAuthority.current?.requireRemoval() } else { try OperationAuthority.current?.requireFileChanges() }
            let current = if let directory { try? ArchiveVersion(of: archiveURL, in: directory) }
                          else { try? ArchiveVersion(of: archiveURL) }
            guard current == version else { throw Self.archiveChanged(archiveURL) }
        }
        try requireUnchanged()
        guard let backend = try await ArchiveDirectoryCache().writableBackend(at: archiveURL), backend.isWritable else {
            throw ExternalArchiveError.readOnly(archiveURL.lastPathComponent)
        }
        let suffix = format?.filenameExtension ?? archiveURL.pathExtension
        // An extension too long to leave room for the staged name is not a format's extension.
        let extensionPart = suffix.isEmpty || suffix.utf8.count > 32 ? "" : ".\(suffix)"
        let stagedURL = archiveURL.deletingLastPathComponent()
            .appendingPathComponent(".wscommander-modify-\(UUID().uuidString)\(extensionPart)")
        // The rewrite runs in a task of its own, which does not have this operation's authority:
        // it is told that it works for an automation API operation, which starts no program
        // that writes by path (`PathWritingTool`).
        let automated = PathWritingTool.isAutomated
        let rewriteTask = Task.detached(priority: .userInitiated) {
            try PathWritingTool.$startedByAutomation.withValue(automated) {
                guard (try? ArchiveVersion(of: archiveURL)) == version else { throw Self.archiveChanged(archiveURL) }
                return try backend.rewrite(archiveURL: archiveURL, format: format, at: stagedURL,
                                           plan: plan, progress: progress)
            }
        }
        /// The rewritten archive as it was created; only that file is published or removed.
        var staged: StagedEntry.Identity?
        do {
            // A backend that fails removes what it created itself; one that succeeds says what it created.
            let result = try await withTaskCancellationHandler {
                try await rewriteTask.value
            } onCancel: {
                rewriteTask.cancel()
            }
            staged = result.created
            try Task.checkCancellation()
            try verifyArchive(at: stagedURL, format: format)
            // `replaced` are entries an Overwrite answer takes out. The rewrite can take long: in
            // an automation API operation an answer nobody gave for the entry must still be one
            // that may be given.
            for entry in replaced {
                do { try OperationAuthority.confirmReplacement(of: OperationAuthority.key(for: entry)) }
                catch is OperationAuthority.AnswerWithdrawn { throw OperationAuthority.Revoked() }
            }
            return try ArchiveVersion.withParent(of: archiveURL) { directory in
                try requireUnchanged(in: directory)
                // Check, replace and read back through the same parent.
                guard let staged, let prepared = try? ArchiveVersion(of: stagedURL, in: directory, followingLinks: false),
                      prepared.identity == staged else { throw LocalFileOperations.stagedEntryChanged }
                let status = stagedURL.lastPathComponent.withCString { sourceName in
                    archiveURL.lastPathComponent.withCString { destinationName in
                        renameatx_np(directory, sourceName, directory, destinationName, 0)
                    }
                }
                guard status == 0 else { throw CorePOSIXError(code: errno, path: archiveURL.path) }
                let published = try? ArchiveVersion(of: archiveURL, in: directory, followingLinks: false)
                let committed = published.flatMap { $0.matchesPublication(of: prepared) ? $0 : nil }
                return ArchiveRewrite(skippedSymlinks: result.skippedSymlinks, committedVersion: committed)
            }
        } catch {
            throw LocalFileOperations.discarding(stagedURL, created: staged, after: error)
        }
    }

    private struct CopyResult {
        let reference: PaneEntryReference
        let skipped: Bool
        /// The copy already removed the move source (local-to-local moves).
        var sourceHandled = false
        /// False when part of the source was not transferred (for example a skipped
        /// conflict inside a merged folder), so a move must keep the source.
        var fullyTransferred = true
        /// Ends a copy-then-delete move by removing the source as the copy read it: an archive
        /// entry only from the archive file in the version it was extracted from, local entries
        /// only while they are unchanged since they were recorded before the copy.
        var removeSource: (@Sendable () async throws -> ArchiveVersion?)?
        /// Set for a move that only copied, with the sentence that says why the source is
        /// kept (`uploadedCopyKeepsSource`). Nothing is removed then.
        var sourceKept: String?
        /// Present only after a rewrite, even if its committed version could not be read back.
        var archiveRewrite: ArchiveRewrite?
    }
    private func configuredLocalOperations(_ settings: OperationSettings, reserving names: Set<String> = [],
                                           protecting protectedLocations: ProtectedLocations? = nil) -> any FileOperations {
        (local as? LocalFileOperations)?.withSettings(settings).reservingNames(names).protecting(protectedLocations) ?? local
    }
    private static func conflictInfo(_ entry: RemoteEntry) -> ConflictItemInfo {
        ConflictItemInfo(isDirectory: entry.isDirectory, size: entry.isDirectory ? nil : entry.size.map { Int64(clamping: $0) },
                         modificationDate: entry.modified)
    }
    private static func archiveChanged(_ archiveURL: URL) -> PaneOperationFailure {
        .failed(String(localized: "“\(archiveURL.lastPathComponent)” changed while the operation was waiting, so it was not modified.", bundle: .main, comment: "Pane operation error when an archive file was replaced or changed between reading its entries and rewriting it. The placeholder is the archive's file name."))
    }
    private static func sourceChanged(_ path: String) -> String {
        String(localized: "The source changed during the transfer, so it was kept: \(path)", bundle: .main, comment: "File operation error when a move source no longer matches the item that was copied.")
    }
    private static func renameCannotReplace(_ name: String) -> String {
        String(localized: "“\(name)” already exists and a rename cannot replace it here. Choose another name.", bundle: .main, comment: "Pane operation error when a rename was told to overwrite a folder, or a file on a provider that cannot replace it safely.")
    }
    private func copy(
        _ source: PaneEntryReference,
        destination: PaneLocation,
        settings: OperationSettings,
        conflict: @escaping ConflictResolver,
        unpackOptions: ArchiveUnpackOptions = ArchiveUnpackOptions(),
        move: Bool = false,
        batchNames: Set<String> = [],
        targetName: String? = nil,
        protecting protectedLocations: ProtectedLocations? = nil,
        destinationVersion: ArchiveVersion? = nil,
        byteProgress: PaneTransferProgress.Item? = nil,
        progress: @escaping @Sendable (UInt64) -> Void
    ) async throws -> CopyResult {
        let localOperations = configuredLocalOperations(settings)
        if targetName != nil {
            guard case .local = source, case .local = destination else {
                throw PaneOperationFailure.unsupported(String(localized: "Copying or moving under a new name is supported only between local folders.", bundle: .main, comment: "Pane operation error when a renamed copy or move involves an archive or remote location."))
            }
        }
        switch (source, destination) {
        case (.local(let sourceURL), .local(let folder)):
            let target = folder.appendingPathComponent(targetName ?? sourceURL.lastPathComponent)
            // Local transfers, named or not, run through the engine: merges, conflict decisions,
            // identity-checked overwrite, and a move's rename or manifest-based source removal.
            let op: FileOperation
            switch (move, targetName) {
            case (false, nil): op = .copy(sources: [sourceURL], destinationDirectory: folder)
            case (true, nil): op = .move(sources: [sourceURL], destinationDirectory: folder)
            case (false, _): op = .copyItem(source: sourceURL, destination: target)
            case (true, _): op = .moveItem(source: sourceURL, destination: target)
            }
            let report = await configuredLocalOperations(settings, reserving: batchNames, protecting: protectedLocations).perform(op, resolveConflict: { fileConflict in
                await conflict(PaneFileConflict(fileConflict))
            }, progress: { update in
                if let byteProgress { byteProgress.local(update) }
                else { progress(UInt64(max(0, update.bytesCopied))) }
            })
            try check(report)
            let reference = report.items.first?.destination.map(PaneEntryReference.local) ?? .local(target)
            return CopyResult(reference: reference, skipped: report.items.first?.outcome == .skipped,
                              sourceHandled: move)
        case (.local(let sourceURL), .remote(let id, let path)):
            let target = Self.join(path, sourceURL.lastPathComponent)
            let fs = try await remoteFileSystem(id)
            var existing: UploadDecision?
            if let entry = try await remoteEntry(target, fileSystem: fs) {
                existing = try await uploadDecision(source, profileID: id, path: target, fileSystem: fs,
                                                    listed: entry, callback: conflict)
            }
            // The conflict sheet can stay open for long: the permission is asked again after it.
            try OperationAuthority.current?.requireFileChanges()
            // A move removes its source afterwards: record it now, before the upload reads it.
            let snapshot = move ? try localEngine.sourceSnapshot(of: sourceURL) : nil
            let out = try await performRemoteTransfer(source: source, profileID: id, target: target, decision: existing,
                                                      fileSystem: fs, reserving: batchNames, callback: conflict) { path, policy in
                try localEngine.requireTransferSource(sourceURL)
                if let byteProgress {
                    return try await byteProgress.remote { try await fs.upload(from: sourceURL, to: path, conflict: policy, progress: $0) }
                }
                return try await fs.upload(from: sourceURL, to: path, conflict: policy) { progress($0.bytesTransferred) }
            }
            do {
                if out.outcome == .completed && settings.verifyCopiesWithChecksum,
                   !(try await localFileMatchesRemote(sourceURL, path: out.path, fileSystem: fs)) {
                    throw PaneOperationFailure.failed(String(localized: "SHA-256 verification failed for the remote copy.", bundle: .main, comment: "Pane operation error."))
                }
            } catch {
                byteProgress?.discard()
                throw error
            }
            // A move removes its source only on the server's digest of what is under the name
            // now. That comparison reads the source, whose path may name something else by now.
            var kept: String?
            if move, out.outcome == .completed {
                try protectedLocations?.validate(sourceURL)
                kept = try await uploadedCopyKeepsSource(sourceURL, at: out.path, named: sourceURL.lastPathComponent,
                                                         unchangedSince: snapshot, fileSystem: fs)
            }
            return CopyResult(reference: .remote(profileID: id, path: out.path), skipped: out.outcome == .skipped, removeSource: snapshot.map { snapshot in
                { @Sendable in
                    try removeLocalSource(sourceURL, unchangedSince: snapshot, protecting: protectedLocations)
                    return nil
                }
            }, sourceKept: kept)
        case (.remote(let id, let path), .local(let folder)):
            let target = folder.appendingPathComponent((path as NSString).lastPathComponent)
            let destination = PaneEntryReference.local(target)
            // An occupied local name is asked about before anything happens on the server.
            guard let approval = try await localDestination(target, source: source, conflict: conflict) else {
                return CopyResult(reference: destination, skipped: true)
            }
            // The conflict sheet can stay open for long: the permission is asked again after it.
            try OperationAuthority.current?.requireFileChanges()
            let fs = try await remoteFileSystem(id)
            try localEngine.requireTransferDestination(folder)
            // FTP and SFTP set the source aside. HTTP can condition the final DELETE
            // on a strong ETag obtained while comparing the delivered file.
            let session = fs.base as? RemotePaneSession
            let conditionalRemoval = session?.supportsConditionalRemoval == true
            let receipt = move && conditionalRemoval ? OSAllocatedUnfairLock<String?>(initialState: nil) : nil
            let claim = move && !conditionalRemoval ? try await claimRemoteSource(path, fileSystem: fs) : nil
            let remotePath = claim?.stagedPath ?? path
            let out: RemoteTransferOutcome
            do {
                out = try await download(remotePath, to: target, as: approval, source: source, fileSystem: fs,
                                         verifying: settings.verifyCopiesWithChecksum, conflict: conflict,
                                         receipt: receipt, byteProgress: byteProgress, progress: progress)
            } catch {
                byteProgress?.discard()
                if let claim { try await restoreRemoteSource(claim, after: error) }
                throw error
            }
            if out == .skipped {
                byteProgress?.discard()
                if let claim { try await restoreRemoteSource(claim) }
            }
            return CopyResult(reference: destination, skipped: out == .skipped, removeSource: {
                if conditionalRemoval, let session {
                    do {
                        try await OperationAuthority.$current.withValue(fs.authority) {
                            guard let tag = receipt?.withLock({ $0 }) else { throw RemoteFileSystemError.unsupported("HTTP ETag") }
                            try await session.removeDownloadedFile(path, matching: target, originalTag: tag)
                        }
                    } catch is CancellationError { throw CancellationError() }
                    catch { throw PaneOperationFailure.failed(Self.sourceKept(path, reason: error.localizedDescription)) }
                    return nil
                }
                // Without the rename nothing shows that the file under the name is still the one
                // that was downloaded, so it is not deleted.
                guard let claim else { throw PaneOperationFailure.failed(Self.sourceKept(path, reason: Self.couldNotSetAside)) }
                try await removeClaimedSource(claim, downloadedTo: target)
                return nil
            })
        case (.archive(let archiveURL, let path), .local(let folder)):
            // The entries are extracted from this version of the archive file; a move removes
            // them from the archive only while it is still this version.
            let version = try ArchiveVersion(of: archiveURL)
            try await requireRemovableEntry(in: archiveURL, for: move)
            try localEngine.requireTransferDestination(folder)
            let staging = folder.appendingPathComponent(".wscommander-extract-\(UUID().uuidString)",
                                                        isDirectory: true)
            return try await usingStaging(staging, extracting: archiveURL, protecting: protectedLocations) { extraction in
                try await extraction.recording {
                    try await extractArchive(archiveURL, path: path, to: staging, options: unpackOptions) { _, amount, _ in
                        progress(amount)
                    }
                }
                let stagedSources: [URL]
                let target: URL
                if path.isEmpty {
                    stagedSources = try FileManager.default.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)
                    target = folder
                } else {
                    let selected = staging.appendingPathComponent(path)
                    guard FileManager.default.fileExists(atPath: selected.path) else {
                        throw ArchiveError.invalidArchive("archive entry not found: \(path)")
                    }
                    stagedSources = [selected]
                    target = folder.appendingPathComponent(selected.lastPathComponent)
                }
                // A move installs the staged entries by moving them, so anything a merge
                // skipped stays in staging and the archive source is then kept.
                let op: FileOperation = move ? .move(sources: stagedSources, destinationDirectory: folder)
                    : .copy(sources: stagedSources, destinationDirectory: folder)
                // Only what the extraction put in the folder goes to the destination.
                let delivery: any FileOperations = (localOperations as? LocalFileOperations)?
                    .reservingNames(batchNames).delivering(from: extraction) ?? localOperations
                let report = await delivery.perform(op, resolveConflict: { fileConflict in
                    await conflict(PaneFileConflict(fileConflict))
                }, progress: { progress(UInt64(max(0, $0.bytesCopied))) })
                try check(report)
                let skipped = report.items.allSatisfy { $0.outcome == .skipped }
                let fullyTransferred = !move || !stagedSources.contains {
                    (try? FileManager.default.attributesOfItem(atPath: $0.path)) != nil
                }
                let published = path.isEmpty ? folder : report.items.first?.destination ?? target
                return CopyResult(reference: .local(published), skipped: skipped, fullyTransferred: fullyTransferred,
                                  removeSource: { try await removeArchiveEntry(path, from: archiveURL, expecting: version) })
            }
        case (.archive(let archiveURL, let path), .remote(let id, let remotePath)):
            let version = try ArchiveVersion(of: archiveURL)
            try await requireRemovableEntry(in: archiveURL, for: move)
            let staging = FileManager.default.temporaryDirectory
                .appendingPathComponent("wscommander-extract-\(UUID().uuidString)", isDirectory: true)
            return try await usingStaging(staging, extracting: archiveURL, protecting: protectedLocations) { extraction in
                try await extraction.recording {
                    try await extractArchive(archiveURL, path: path, to: staging, options: unpackOptions) { _, amount, _ in
                        progress(amount)
                    }
                }
                let targetPath = path.isEmpty ? remotePath : Self.join(remotePath, (path as NSString).lastPathComponent)
                let root = path.isEmpty ? staging : staging.appendingPathComponent(path)
                // Only what the extraction put in the folder is uploaded.
                let uploaded = try await StagedEntry.$delivering.withValue(extraction) {
                    try await uploadTree(root, to: targetPath, profileID: id, source: source, settings: settings,
                                         createRoot: !path.isEmpty, forMove: move, reserving: batchNames,
                                         conflict: conflict, progress: progress)
                }
                // A file left out after a skipped conflict was not uploaded, so a move keeps the entry.
                // So does a move whose uploads the server gives no digest of: it only copied.
                let name = path.isEmpty ? archiveURL.lastPathComponent : (path as NSString).lastPathComponent
                return CopyResult(reference: .remote(profileID: id, path: uploaded.path),
                                  skipped: uploaded.completed == 0 && uploaded.skipped > 0, fullyTransferred: uploaded.skipped == 0,
                                  removeSource: { try await removeArchiveEntry(path, from: archiveURL, expecting: version) },
                                  sourceKept: uploaded.unverified ? Self.copiedOnly(name) : nil)
            }
        case (.local(let sourceURL), .archive(let archiveURL, let innerPath)):
            return try await addToArchive(
                sourceURL, archiveURL: archiveURL, innerPath: innerPath,
                conflict: conflict, move: move, protecting: protectedLocations, expecting: destinationVersion, progress: progress
            )
        case (.remote(let id, let path), .remote(let other, let folder))
            where id == other && protectedLocations == nil && OperationAuthority.current == nil &&
                  remote.profile(profileID: id)?.protocolKind == .webdav:
            let fs = try await remoteFileSystem(id)
            guard let session = fs.base as? RemotePaneSession else { throw RemoteFileSystemError.unsupported("WebDAV") }
            let name = (path as NSString).lastPathComponent
            var target = Self.join(folder, name)
            guard !target.utf8.starts(with: (path + "/").utf8) else { throw RemoteFileSystemError.conflict(target) }
            var reserved = batchNames
            for _ in 0..<64 {
                let destination = PaneEntryReference.remote(profileID: id, path: target)
                do {
                    if path.utf8.elementsEqual(target.utf8) { throw RemoteFileSystemError.conflict(target) }
                    try await session.transferOnServer(from: path, to: target, move: move)
                    return CopyResult(reference: destination, skipped: false, sourceHandled: move)
                } catch RemoteFileSystemError.conflict {
                    let question = PaneFileConflict(source: source, destination: destination,
                                                    allowsKeepBoth: true, allowsOverwrite: false)
                    switch await conflict(question) {
                    case .keepBoth, .keepBothAll:
                        reserved.formUnion(try await fs.list(path: folder).map(\.name))
                        reserved.insert((target as NSString).lastPathComponent)
                        let directory = try await remoteEntry(path, fileSystem: fs)?.isDirectory == true
                        target = Self.join(folder, ConflictNaming.keepBothName(for: name, isDirectory: directory) { reserved.contains($0) })
                    case .skip, .skipAll: return CopyResult(reference: destination, skipped: true)
                    case .cancelRemaining: throw CancellationError()
                    default: throw RemoteFileSystemError.conflict(target)
                    }
                }
            }
            throw RemoteFileSystemError.conflict(target)
        case (.remote, .remote): throw PaneOperationFailure.unsupported(String(localized: "Remote-to-remote copy is unsupported", bundle: .main, comment: "Pane operation error."))
        case (_, .archive): throw PaneOperationFailure.unsupported(String(localized: "Copying this source into an archive location is unsupported", bundle: .main, comment: "Pane operation error."))
        }
    }
    /// What an upload does with a file that has its name.
    private enum UploadDecision: Equatable {
        case skip, replace(String?)
        /// The upload goes to a free name next to the file (`name (2).ext`), which stays.
        case keepBoth
    }

    /// Asks about the file at `path`, which an upload would replace. Where the server cannot
    /// replace a file safely (`canReplaceUploadedFile`), Overwrite is not offered and Keep Both
    /// is; a conflict policy that asks for Overwrite fails the item there, and nobody is asked.
    private func uploadDecision(_ source: PaneEntryReference, profileID: String, path: String,
                                fileSystem: AuthorizedRemoteFileSystem, listed: RemoteEntry? = nil,
                                callback: ConflictResolver) async throws -> UploadDecision {
        // The decision is about the version observed before the sheet opens.
        // Late conflicts (including archive extraction) have no prior listing.
        var tag = listed?.etag
        let session = fileSystem.base as? RemotePaneSession
        let http = session?.supportsConditionalRemoval == true
        if http, tag == nil, listed?.isDirectory != true {
            tag = try await session?.replacementTag(path)
        }
        let replaceable = await fileSystem.canReplaceUploadedFile() && (!http || tag != nil)
        let conflict = PaneFileConflict(source: source, destination: .remote(profileID: profileID, path: path),
                                        serverCannotReplace: !replaceable)
        switch await callback(conflict) {
        case .skip, .skipAll: return .skip
        case .keepBoth, .keepBothAll: return conflict.allowsKeepBoth ? .keepBoth : .skip
        case .replace, .replaceAll, .replaceAllOlder:
            if http && !replaceable { throw RemoteFileSystemError.unsupported("HTTP ETag") }
            guard conflict.canOverwrite else { throw RemoteFileSystemError.replacementUnsupported(path) }
            return .replace(tag)
        case .cancelRemaining: throw CancellationError()
        }
    }

    /// Uploads to `target` with `transfer`, which is given the path and what to do with a file
    /// that has it. `decision` is the answer about a file that was found there beforehand.
    /// Returns the outcome with the path the file was given: Keep Both uploads to a free name.
    private func performRemoteTransfer(
        source: PaneEntryReference,
        profileID: String,
        target: String,
        decision: UploadDecision? = nil,
        fileSystem: AuthorizedRemoteFileSystem,
        reserving names: Set<String>,
        callback: ConflictResolver,
        transfer: @escaping @Sendable (String, RemoteConflictPolicy) async throws -> RemoteTransferOutcome
    ) async throws -> (outcome: RemoteTransferOutcome, path: String) {
        var decision = decision
        var taken = names
        // Asked again when the client refuses to replace on an answer the operation's policy
        // gave and may no longer give (the upload ran in between): the user then decides.
        for _ in 0...LocalFileOperations.repeatedQuestions {
            do {
                switch decision {
                case .skip?:
                    if (fileSystem.base as? RemotePaneSession)?.supportsConditionalRemoval == true { return (.skipped, target) }
                    return (try await transfer(target, .skip), target)
                case .keepBoth?: return try await uploadKeepingBoth(target, taken: &taken, fileSystem: fileSystem, transfer: transfer)
                case .replace(let tag)?:
                    return try await HTTPRemote.$approvedETag.withValue(tag) { (try await transfer(target, .replace), target) }
                case nil: return (try await transfer(target, .fail), target)
                }
            } catch RemoteFileSystemError.conflict {
                guard decision == nil else { throw RemoteFileSystemError.conflict(target) }
            } catch is OperationAuthority.AnswerWithdrawn {}
            decision = try await uploadDecision(source, profileID: profileID, path: target, fileSystem: fileSystem, callback: callback)
            // Asked because the transfer was refused: Skip leaves it at that.
            if decision == .skip { return (.skipped, target) }
        }
        throw OperationAuthority.Revoked()
    }

    /// Uploads under the first name of the form `name (2).ext` that the folder does not have.
    /// The upload itself refuses a name that is taken, so a name that was taken meanwhile is
    /// the next one's turn.
    private func uploadKeepingBoth(
        _ target: String, taken: inout Set<String>, fileSystem: any RemoteFileSystem,
        transfer: @Sendable (String, RemoteConflictPolicy) async throws -> RemoteTransferOutcome
    ) async throws -> (outcome: RemoteTransferOutcome, path: String) {
        let parent = (target as NSString).deletingLastPathComponent, name = (target as NSString).lastPathComponent
        taken.formUnion(try await fileSystem.list(path: parent).map(\.name))
        for _ in 0..<64 {
            let path = Self.join(parent, ConflictNaming.keepBothName(for: name, isDirectory: false) { taken.contains($0) })
            do {
                return (try await transfer(path, .fail), path)
            } catch RemoteFileSystemError.conflict {
                taken.insert((path as NSString).lastPathComponent)
            }
        }
        throw RemoteFileSystemError.conflict(target)
    }

    /// The provider's session, with the running operation's authority attached: every request
    /// that changes something is refused in the step that makes it once the permission is gone.
    private func remoteFileSystem(_ id: String) async throws -> AuthorizedRemoteFileSystem {
        guard let profile = remote.profile(profileID: id) else { throw RemoteFileSystemError.connectionLost(String(localized: "Remote profile is unavailable", bundle: .main, comment: "Pane operation error.")) }
        let authority = OperationAuthority.current
        if let interactiveRename = InteractiveRenameSource.current {
            guard let generation = interactiveRename.remoteSessionGeneration else { throw InteractiveRenameError.sourceChanged }
            let session = try await remote.sessions.connectedSession(profileID: id, expectedGeneration: generation)
            return AuthorizedRemoteFileSystem(base: session, authority: authority)
        }
        if let generations = Self.pinnedRemoteGenerations {
            guard let generation = generations[id] else { throw RemotePaneSessionRegistry.disconnectedError }
            let session = try await remote.sessions.establishedSession(profileID: id, profile: profile,
                                                                       factory: remote.factory, requiring: generation)
            return AuthorizedRemoteFileSystem(base: session, authority: authority)
        }
        // list() creates/obtains the session lazily; a zero-side-effect profile handshake is not exposed.
        return AuthorizedRemoteFileSystem(base: try await remote.sessionForOperation(profileID: id, profile: profile), authority: authority)
    }
    private func remoteEntry(_ path: String, fileSystem: any RemoteFileSystem) async throws -> RemoteEntry? {
        let name = (path as NSString).lastPathComponent
        return try await fileSystem.list(path: (path as NSString).deletingLastPathComponent).first { $0.name.utf8.elementsEqual(name.utf8) }
    }

    private struct TransferPathChecks {
        var local: [URL: LocalFileOperations.EntryAndParent] = [:]
        var archives: [URL: ArchiveVersion] = [:]
        let localDestination: LocalFileOperations.EntryVersion?

        init(sources: [PaneEntryReference], destination: PaneLocation, local: LocalFileOperations) {
            if case .local(let folder) = destination {
                localDestination = try? local.directoryVersion(at: folder)
            } else {
                localDestination = nil
            }
            if case .archive(let url, _) = destination { archives[url] = try? ArchiveVersion(of: url) }
            for source in sources {
                switch source {
                case .local(let url): self.local[url] = try? local.entryAndParent(at: url)
                case .archive(let url, _):
                    if archives[url] == nil { archives[url] = try? ArchiveVersion(of: url) }
                case .remote: break
                }
            }
        }
    }

    private static func remoteParent(_ profileID: String, _ path: String) -> PaneLocation {
        .remote(profileID: profileID, path: RemotePaneLocationProvider.normalize((path as NSString).deletingLastPathComponent))
    }

    private static func remoteParents(of sources: ArraySlice<PaneEntryReference>) -> Set<PaneLocation> {
        Set(sources.compactMap { source -> PaneLocation? in
            guard case .remote(let id, let path) = source else { return nil }
            return remoteParent(id, path)
        })
    }

    private func transferByteProgress(for operation: PaneOperation, to destination: PaneLocation,
                                      checks: TransferPathChecks?, remoteSources: [PaneLocation: [Data: RemoteEntry]],
                                      deliver: @escaping @Sendable (FileOperationProgress) -> Void) async throws -> PaneTransferProgress? {
        guard operation.kind != .extractFromArchive, !operation.sources.isEmpty else { return nil }
        if case .archive = destination { return nil }
        guard !operation.sources.contains(where: { if case .archive = $0 { return true }; return false }) else { return nil }

        // A foreground transfer already has the source listings for its handoff checks. A
        // background transfer can reuse a browse listing from the same session generation.
        var cachedSizes: [PaneLocation: [Data: Int64]] = [:]
        if let generations = Self.pinnedRemoteGenerations {
            for parent in Self.remoteParents(of: operation.sources[...]).prefix(128) where remoteSources[parent] == nil {
                try Task.checkCancellation()
                guard case .remote(let id, let path) = parent, let generation = generations[id] else { continue }
                cachedSizes[parent] = await remote.sessions.listedTransferSizes(profileID: id, path: path, requiring: generation)
            }
        }
        let toLocal: Bool = if case .local = destination { true } else { false }
        let sizes = try PaneTransferProgress.estimateSources(operation.sources, local: localEngine, toLocal: toLocal,
            checkedLocal: checks.map { checked in { checked.local[$0]?.version } }) { id, path in
                let parent = Self.remoteParent(id, path)
                let name = (path as NSString).lastPathComponent
                if let listing = remoteSources[parent] { return listing[Data(name.utf8)]?.transferPayloadSize }
                return cachedSizes[parent]?[Data(name.utf8)]
            }
        return PaneTransferProgress(sizes: sizes, deliver: deliver)
    }

    /// Remote listings offer only metadata, so compare what the server reports where it
    /// was available. Refresh each remaining source directory once after a wait.
    private func remoteSourceListings(in parents: Set<PaneLocation>, whenAvailable: Bool) async throws -> [PaneLocation: [Data: RemoteEntry]] {
        var listings: [PaneLocation: [Data: RemoteEntry]] = [:]
        for parent in parents {
            try Task.checkCancellation()
            guard case .remote(let id, let path) = parent else { continue }
            do {
                let entries = try await remoteFileSystem(id).list(path: path)
                listings[parent] = entries.reduce(into: [:]) { $0[Data($1.name.utf8)] = $1 }
            } catch where whenAvailable {
                try Task.checkCancellation()
            }
        }
        return listings
    }

    // MARK: Downloads and moves from a remote

    /// What a transfer may do with the local name it writes to.
    private enum LocalDestination {
        /// Nothing has the name; the transfer is published only while that is still so.
        case free
        /// The entry that had the name when the question was answered with Replace, as it was then.
        case replacing(LocalFileOperations.EntryVersion)
    }

    /// Looks at the local name a transfer writes to and, when it is taken, asks. Nil means the
    /// entry that has it is kept. A decision to replace is recorded with the entry as it is
    /// before the question, which is what the user decides about.
    /// `askingAgain`: an earlier answer was Replace, and the entry changed after it was given.
    private func localDestination(_ target: URL, source: PaneEntryReference, askingAgain: Bool = false,
                                  conflict: ConflictResolver) async throws -> LocalDestination? {
        guard let existing = try localEngine.entryVersion(at: target) else { return .free }
        switch await conflict(PaneFileConflict(source: source, destination: .local(target), isAskedAgain: askingAgain)) {
        case .skip, .skipAll, .keepBoth, .keepBothAll: return nil
        case .replace, .replaceAll, .replaceAllOlder: return .replacing(existing)
        case .cancelRemaining: throw CancellationError()
        }
    }

    /// Downloads `remotePath` and publishes it as `target`. The file arrives under a staged name
    /// in the target's folder and is published by the local engine: a free name must still be
    /// free, and a file that is replaced must still be the file the decision was made about, in
    /// the state it had then. Whatever took or changed the name during the transfer is not
    /// overwritten: the conflict is asked (again) about what has the name now, and the staged
    /// file is published against that answer. A file that is not published is removed; when it
    /// cannot be removed, the item fails with a message that says where it remains.
    /// With `verifying`, the staged file is compared with the remote one before it is published.
    private func download(_ remotePath: String, to target: URL, as destination: LocalDestination, source: PaneEntryReference,
                          fileSystem: any RemoteFileSystem, verifying: Bool, conflict: ConflictResolver,
                          receipt: OSAllocatedUnfairLock<String?>?, byteProgress: PaneTransferProgress.Item?,
                          progress: @escaping @Sendable (UInt64) -> Void) async throws -> RemoteTransferOutcome {
        var destination = destination
        if case .replacing(let approved) = destination, !approved.isRegularFile {
            throw RemoteFileSystemError.conflict(target.path)
        }
        let folder = target.deletingLastPathComponent()
        try localEngine.requireTransferDestination(folder)
        let staged = folder.appendingPathComponent(".wscommander-download-\(UUID().uuidString)")
        var ownsStaged = true
        /// The downloaded file as it was put under the staged name: only that file is published
        /// or removed. The provider creates its file by a path, so it works in a folder this
        /// operation creates for it. The clients record the file they create there, and only
        /// that file is taken out of the folder.
        var created: StagedEntry.Identity?
        do {
            let work = try StagedEntry.Workshop(for: staged)
            do {
                _ = try await HTTPRemote.$downloadReceipt.withValue(receipt) {
                    try await work.producing {
                        if let byteProgress {
                            return try await byteProgress.remote { try await fileSystem.download(from: remotePath, to: work.output,
                                                                                                  conflict: .fail, progress: $0) }
                        }
                        return try await fileSystem.download(from: remotePath, to: work.output, conflict: .fail) { progress($0.bytesTransferred) }
                    }
                }
            } catch {
                throw work.abandon(after: error)
            }
            created = try work.deliver()
            if verifying, !(try await remoteFileMatchesLocal(path: remotePath, localURL: staged, fileSystem: fileSystem)) {
                throw PaneOperationFailure.failed(String(localized: "SHA-256 verification failed for the downloaded copy.", bundle: .main, comment: "Pane operation error."))
            }
            var askedAgain = 0
            while true {
                try localEngine.requireTransferDestination(folder)
                let approved: LocalFileOperations.EntryVersion? = if case .replacing(let version) = destination { version } else { nil }
                var installation = LocalFileOperations.Installation.nameTaken
                if try mayReplace(approved, at: target) {
                    // From here the staged name belongs to the engine, unless it hands it back.
                    ownsStaged = false
                    installation = try localEngine.install(staged, created: created, at: target, replacing: approved)
                    if installation == .installed { return .completed }
                    ownsStaged = true
                }
                if installation == .destinationChanged {
                    guard askedAgain < LocalFileOperations.repeatedQuestions else {
                        throw LocalFileOperations.destinationChanged(target, askedAgain: askedAgain)
                    }
                    askedAgain += 1
                }
                guard let next = try await localDestination(target, source: source, askingAgain: installation == .destinationChanged,
                                                            conflict: conflict) else {
                    ownsStaged = false
                    if let leftover = LocalFileOperations.leftover(afterRemoving: staged, created: created) { throw PaneOperationFailure.failed(leftover) }
                    return .skipped
                }
                destination = next
            }
        } catch {
            throw ownsStaged ? LocalFileOperations.discarding(staged, created: created, after: error) : error
        }
    }

    /// Asked immediately before a staged file is published under `target` (`existing` is the
    /// file an Overwrite answer replaces; nil when the name is free). The data took its time to
    /// arrive, and in an automation API operation the permission can have gone meanwhile: the
    /// operation must still be allowed to change files, or it stops here and the staged file is
    /// not published; and an Overwrite answer nobody gave for this file must still be one that
    /// may be given, or false is returned and the conflict is asked again.
    private func mayReplace(_ existing: LocalFileOperations.EntryVersion?, at target: URL) throws -> Bool {
        try OperationAuthority.current?.requireFileChanges()
        guard existing != nil else { return true }
        do { try OperationAuthority.confirmReplacement(of: target.path) }
        catch is OperationAuthority.AnswerWithdrawn { return false }
        return true
    }

    /// The remote source of a move, set aside under a name this operation chose.
    private struct RemoteClaim {
        let fileSystem: AuthorizedRemoteFileSystem
        let path: String
        let stagedPath: String
        /// What the listing showed under the source's own name before it was set aside.
        let listed: RemoteEntry?
    }

    /// Sets the remote source of a move aside: renames it to a hidden name of this operation's
    /// own in its folder (`StagingName`), with the provider's rename that replaces nothing. The
    /// move then downloads from that name and deletes that name, so what it deletes is the file
    /// it downloaded, whatever is written to the source's own name meanwhile. A file's listed
    /// size and time are no such evidence: another file with the same ones can have taken the name.
    ///
    /// A staged name that is in use is noticed by the rename, and the next one is tried. Nil
    /// means the provider did not rename the source under any of them (it has no rename,
    /// refused it, or is an FTP server that cannot show the staged name to be unused): the move
    /// then copies and keeps the source. When the connection failed before the answer arrived,
    /// the source may or may not have been renamed, and the move stops and says where to look.
    /// The rename runs outside the operation's task: it is one request, and a cancellation that
    /// interrupted it would leave the same doubt. The operation's permission goes with it.
    private func claimRemoteSource(_ path: String, fileSystem: AuthorizedRemoteFileSystem) async throws -> RemoteClaim? {
        let listed = try await remoteEntry(path, fileSystem: fileSystem)
        guard listed?.isDirectory != true else { return nil }
        let parent = (path as NSString).deletingLastPathComponent
        var candidates = StagingName.exclusiveCandidates(replacing: (path as NSString).lastPathComponent)[...]
        while let name = candidates.popFirst() {
            let claim = RemoteClaim(fileSystem: fileSystem, path: path, stagedPath: Self.join(parent, name), listed: listed)
            try Task.checkCancellation()
            do {
                try await Task.detached { try await fileSystem.rename(from: path, to: claim.stagedPath) }.value
            } catch RemoteFileSystemError.conflict {
                continue
            } catch RemoteFileSystemError.permissionDenied, RemoteFileSystemError.notFound, RemoteFileSystemError.io {
                // Refused. A shorter name may still fit where this one made the path too long.
                candidates = candidates.drop(while: { $0.utf8.count >= name.utf8.count })
                continue
            } catch RemoteFileSystemError.unsupported, RemoteFileSystemError.absenceUnconfirmed {
                return nil
            } catch let stopped as OperationAuthority.Revoked {
                throw stopped
            } catch {
                throw PaneOperationFailure.failed(Self.sourceLeftStaged(claim, reason: error.localizedDescription))
            }
            if Task.isCancelled {
                try await restoreRemoteSource(claim)
                throw CancellationError()
            }
            return claim
        }
        return nil
    }

    /// Gives a source that was set aside its name back, when the move ends without removing it.
    /// The rename replaces nothing: if the name was taken meanwhile, or the rename fails, the
    /// source stays under its staged name and the error says so, after what ended the move
    /// (`failure`). It runs outside the operation's task, so a cancelled move gives the name back
    /// too, and without the operation's authority, so a move that was stopped does as well.
    private func restoreRemoteSource(_ claim: RemoteClaim, after failure: Error? = nil) async throws {
        do {
            try await Task.detached { try await claim.fileSystem.base.rename(from: claim.stagedPath, to: claim.path) }.value
        } catch {
            let reasons = [failure, error].compactMap { $0 is CancellationError ? nil : $0?.localizedDescription }
            throw PaneOperationFailure.failed(Self.sourceLeftStaged(claim, reason: reasons.joined(separator: " ")))
        }
    }

    /// Ends a move from a remote, once its local copy is in place, by deleting the source under
    /// the name it was set aside as.
    ///
    /// A staged name is a name like any other: another client can rename the file away and put
    /// a different one there, with the same size and time, while the download runs. So before
    /// the delete, the file that has the staged name must be shown to have the content that
    /// was downloaded (`stagedFile(_:matches:)`), and, where the listing shows it, the kind,
    /// size, and time the source was listed with. A file that fails either, or cannot be
    /// compared, is not deleted: it gets the source's name back, and the item fails as
    /// "copied, but its source was kept". What remains open is the time between that
    /// comparison and the delete request. The delete runs outside the operation's task, like
    /// the rename. The comparison can take as long as the transfer did, so an automation API
    /// operation's permission is asked again after it: by `claim.fileSystem` in the step that
    /// makes the delete request, and by the provider directly before it sends it. A move that
    /// was stopped gives the source its name back like one that failed.
    private func removeClaimedSource(_ claim: RemoteClaim, downloadedTo local: URL) async throws {
        do {
            try claim.fileSystem.authority?.requireFileChanges()
            let sameContent: Bool
            do {
                sameContent = try await stagedFile(claim, matches: local)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw PaneOperationFailure.failed(Self.sourceKept(claim.path, reason: Self.couldNotCompare(error)))
            }
            guard sameContent else { throw PaneOperationFailure.failed(Self.sourceKept(claim.path, reason: Self.contentDiffers)) }
            if let listed = claim.listed, let current = try await remoteEntry(claim.stagedPath, fileSystem: claim.fileSystem),
               current.isDirectory != listed.isDirectory || current.isSymlink != listed.isSymlink
                || current.size != listed.size || current.modified != listed.modified {
                throw PaneOperationFailure.failed(Self.sourceChanged(claim.path))
            }
            try Task.checkCancellation()
        } catch {
            try await restoreRemoteSource(claim, after: error)
            throw error
        }
        do {
            try await Task.detached { try await claim.fileSystem.delete(path: claim.stagedPath, isDirectory: false) }.value
        } catch {
            try await restoreRemoteSource(claim, after: error)
            throw PaneOperationFailure.failed(Self.sourceKept(claim.path, reason: error.localizedDescription))
        }
    }

    /// Whether the file that has the staged name now has the content of `local`, the published
    /// copy of what was downloaded. The server is asked for a cryptographic digest of the file
    /// where it can compute one (SFTP `check-file` or `md5-hash`; FTP `HASH`, `XSHA256`,
    /// `XSHA512`, `XSHA1`, `XMD5`); the local file is hashed with the same algorithm. A CRC is
    /// never taken as that evidence, from any provider: two different files of one length can
    /// have the same one, and the file would be deleted. Otherwise, which includes a server
    /// that offers a CRC only, the staged file is read back in full and compared byte for byte
    /// as it arrives, so a move from such a server (OpenSSH's is one) transfers the file twice.
    /// Nothing is stored for the comparison.
    private func stagedFile(_ claim: RemoteClaim, matches local: URL) async throws -> Bool {
        if let digest = try await claim.fileSystem.contentDigest(of: claim.stagedPath), digest.isEvidenceOfContent {
            return try digest.matches(local)
        }
        return try await claim.fileSystem.content(of: claim.stagedPath, equals: local)
    }

    /// Whether a move that uploaded `localURL` to `path` keeps its source: nil when the source
    /// may be removed, and otherwise the sentence that says why it stays.
    ///
    /// A move to a server removes its source, a local file or an archive entry, only when
    /// the server shows that the name has what was uploaded: by a cryptographic digest it
    /// computes of the file under the final name (SFTP `check-file` or `md5-hash`; FTP
    /// `HASH`, `XSHA256`, `XSHA512`, `XSHA1`, `XMD5`), which is compared with the same digest
    /// of the local file. The client compares the staged upload before it publishes it; this
    /// asks about the published name, after the rename. A file that differs keeps the source
    /// and fails the item.
    ///
    /// **A server that computes no digest, which includes OpenSSH's, gets a copy only.** The
    /// upload is in place and the source stays: nothing is read back, because a read-back
    /// compares a handle while the name can be given to another file, and a source must not
    /// be removed on that. The item ends as `PaneOperationOutcome.copied` and the operation
    /// goes on. This holds for F6 and for the automation API's `operation.move` alike.
    private func uploadedCopyKeepsSource(_ localURL: URL, at path: String, named name: String,
                                         unchangedSince snapshot: LocalFileOperations.SourceSnapshot? = nil,
                                         fileSystem: any RemoteFileSystem) async throws -> String? {
        let digest: RemoteContentDigest?
        do {
            digest = try await fileSystem.contentDigest(of: path)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw PaneOperationFailure.failed(Self.sourceKept(name, reason: Self.uploadNotCompared(error)))
        }
        guard let digest, digest.isEvidenceOfContent else { return Self.copiedOnly(name) }
        guard try digest.matches(localURL) else {
            // A source that was changed after it was read differs for that reason.
            if let snapshot, !localEngine.isUnchanged(localURL, since: snapshot) {
                throw PaneOperationFailure.failed(Self.sourceChanged(localURL.path))
            }
            throw PaneOperationFailure.failed(Self.sourceKept(name, reason: Self.uploadDiffers))
        }
        return nil
    }

    private static func copiedOnly(_ name: String) -> String {
        String(localized: "“\(name)” was copied; its source was kept because the server cannot verify the upload.", bundle: .main, comment: "Result of a move to an FTP or SFTP server that offers no checksum of a file: the item was uploaded, and the local source or archive entry was deliberately not removed. The placeholder is the item's name.")
    }
    private static var uploadDiffers: String {
        String(localized: "the file on the server and the source no longer have the same content.", bundle: .main, comment: "Reason, used after a colon, why a move to a remote server kept its source: the server's checksum of the uploaded file differs from the local file's.")
    }
    private static func uploadNotCompared(_ error: Error) -> String {
        String(localized: "its content on the server could not be compared with the source (\(error.localizedDescription)).", bundle: .main, comment: "Reason, used after a colon, why a move to a remote server kept its source: asking the server for the uploaded file's checksum failed. The placeholder is the underlying error.")
    }
    private static var contentDiffers: String {
        String(localized: "the file on the server no longer has the content that was downloaded.", bundle: .main, comment: "Reason, used after a colon, why a move from a remote server kept its source: the file under the temporary name was replaced or changed during the move.")
    }
    private static func couldNotCompare(_ error: Error) -> String {
        String(localized: "its content on the server could not be compared with the downloaded copy (\(error.localizedDescription)).", bundle: .main, comment: "Reason, used after a colon, why a move from a remote server kept its source: reading the file back, or asking the server for its checksum, failed. The placeholder is the underlying error.")
    }
    private static var couldNotSetAside: String {
        String(localized: "this server could not set it aside for the move.", bundle: .main, comment: "Reason, used after a colon, why a move from a remote server kept its source: the server did not rename the file to a temporary name first.")
    }
    private static func sourceKept(_ path: String, reason: String) -> String {
        let name = (path as NSString).lastPathComponent
        return String(localized: "“\(name)” was copied, but its source was kept: \(reason)", bundle: .main, comment: "Pane operation error when a move from a remote server copied the file but did not delete the source. The placeholders are a file name and the reason.")
    }
    private static func sourceLeftStaged(_ claim: RemoteClaim, reason: String) -> String {
        let name = (claim.path as NSString).lastPathComponent, stagedName = (claim.stagedPath as NSString).lastPathComponent
        return String(localized: "The move of “\(name)” stopped while the file was set aside on the server. If it is missing there, it is named “\(stagedName)”. \(reason)", bundle: .main, comment: "Pane operation error when a move from a remote server renamed the source to a temporary hidden name and could not rename it back. The placeholders are the file's name, its temporary name, and the reason.")
    }

    /// Removes the archive entry a move extracted. `version` is the archive file the entry was
    /// extracted from, recorded before the extraction: an archive replaced or changed since then
    /// (during a conflict decision, an upload, a queue pause) is left as it is.
    private func removeArchiveEntry(_ path: String, from archiveURL: URL, expecting version: ArchiveVersion) async throws -> ArchiveVersion? {
        guard (try? ArchiveVersion(of: archiveURL)) == version else { throw Self.archiveChanged(archiveURL) }
        let format = try await writableArchiveFormat(at: archiveURL)
        guard try archiveMutationEntryMap(at: archiveURL, format: format)[path] != nil else {
            throw ArchiveError.invalidArchive("archive entry not found: \(path)")
        }
        var plan = ArchiveMutationPlan()
        plan.removals.insert(path)
        return try await modifyArchive(archiveURL, format: format, plan: plan, expecting: version).committedVersion
    }
    /// Accepts only fully completed or skipped items; partial output, failure, or
    /// cancellation of any item ends the pane item before a move could remove its source.
    private func check(_ report: FileOperationReport) throws {
        if report.wasCancelled { throw CancellationError() }
        for item in report.items {
            switch item.outcome {
            case .completed, .skipped: continue
            case .cancelled: throw CancellationError()
            case .failed(let message), .partialOutput(_, let message): throw PaneOperationFailure.failed(message)
            }
        }
    }
    private func unsupported(_ operation: PaneOperation, _ message: String) -> PaneOperationReport {
        PaneOperationReport(items: [.init(source: operation.sources.first, destination: nil, outcome: .unsupported(message))], wasCancelled: false)
    }
    private func label(_ ref: PaneEntryReference) -> String { switch ref { case .local(let u): u.path; case .archive(_, let p): p; case .remote(_, let p): p } }
    private static func join(_ base: String, _ name: String) -> String { RemotePaneLocationProvider.normalize((base.hasSuffix("/") ? base : base + "/") + name) }
}

private extension PaneFileOperations {
    func extractArchive(
        _ archiveURL: URL,
        path: String,
        to staging: URL,
        options: ArchiveUnpackOptions,
        progress: @escaping @Sendable (String, UInt64, UInt64) -> Void
    ) async throws {
        try ArchiveStagingDirectory.prepare(staging)
        let cache = ArchiveDirectoryCache()
        let format = try await cache.format(at: archiveURL)
        switch format {
        case let format? where format == .gzip || format == .xz || format == .bzip2:
            let archive = try await cache.streamArchive(at: archiveURL, format: format)
            let selected = selectArchiveEntries(
                archive.entries, path: path, mask: options.fileMask,
                entryPath: { $0.path }, isDirectory: { _ in false }
            )
            guard !selected.isEmpty else {
                throw ProcessGroupRunnerError.failed(String(localized: "Compressed stream entry not found: \(path)", bundle: .main, comment: "Pane operation error."))
            }
            _ = try archive.extract(selected, to: staging, conflict: .fail, progress: progress)
        case let format? where PathWritingTool.isAutomated && [.tarGzip, .tarXZ, .tarBzip2].contains(format):
            // An automation API operation does not start bsdtar to extract by path: the
            // archive is decompressed into a file this process holds, and read from there.
            let reader = try CompressedTarReader(url: archiveURL, format: format)
            let selected = selectArchiveEntries(
                reader.archive.entries, path: path, mask: options.fileMask,
                entryPath: { $0.path }, isDirectory: { $0.isDirectory }
            )
            let mask = options.fileMask.trimmingCharacters(in: .whitespacesAndNewlines)
            let whole = path.isEmpty && (mask.isEmpty || mask == "*")
            guard whole || !selected.isEmpty else {
                throw ProcessGroupRunnerError.failed(String(localized: "Archive entry not found: \(path)", bundle: .main, comment: "Pane operation error."))
            }
            _ = try reader.extract(whole ? nil : selected, to: staging, progress: progress)
        default:
            // Every other format but ZIP and TAR is unpacked by bsdtar or an external archiver,
            // by path. An automation API operation is refused before one is started, also to
            // list the archive.
            if PathWritingTool.isAutomated, format != .zip, format != .tar,
               try format != nil || ArchiveBackendRegistry.shared.definition(for: archiveURL) != nil {
                throw PathWritingTool.Refused(use: .extract, archive: archiveURL)
            }
            guard let archive = try await cache.backend(at: archiveURL) else {
                throw ArchiveProviderError.unsupportedFormat(format?.rawValue ?? "unknown")
            }
            let selected = selectArchiveEntries(
                archive.entries, path: path, mask: options.fileMask,
                entryPath: { $0.path }, isDirectory: { $0.isDirectory }
            )
            let mask = options.fileMask.trimmingCharacters(in: .whitespacesAndNewlines)
            let paths = path.isEmpty && (mask.isEmpty || mask == "*") ? nil : selected.map(\.path)
            guard paths == nil || !selected.isEmpty else {
                throw ProcessGroupRunnerError.failed(String(localized: "Archive entry not found: \(path)", bundle: .main, comment: "Pane operation error."))
            }
            _ = try archive.extract(paths: paths, to: staging, conflict: .fail, progress: progress)
        }
    }
    private func remoteFileDigest(_ path: String, fileSystem: any RemoteFileSystem) async throws -> String {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("wscommander-verify-\(UUID().uuidString)")
        let digest: String
        var created: StagedEntry.Identity?
        do {
            let work = try StagedEntry.Workshop(for: temporary)
            let outcome: RemoteTransferOutcome
            do { outcome = try await work.producing { try await fileSystem.download(from: path, to: work.output, conflict: .fail, progress: { _ in }) } }
            catch { throw work.abandon(after: error) }
            created = try work.deliver()
            guard outcome == .completed else {
                throw PaneOperationFailure.failed(String(localized: "Remote checksum verification could not read the copied file.", bundle: .main, comment: "Pane operation error."))
            }
            digest = try Checksums.sha256(of: temporary).sha256
            // The digest is of the file that was downloaded, not of what took its name meanwhile.
            guard StagedEntry.identity(at: temporary) == created else { throw LocalFileOperations.stagedEntryChanged }
        } catch {
            throw LocalFileOperations.discarding(temporary, created: created, after: error)
        }
        if let leftover = LocalFileOperations.leftover(afterRemoving: temporary, created: created) { throw PaneOperationFailure.failed(leftover) }
        return digest
    }

    private func localFileMatchesRemote(_ localURL: URL, path: String,
                                       fileSystem: any RemoteFileSystem) async throws -> Bool {
        let localDigest = try Checksums.sha256(of: localURL).sha256
        return localDigest == (try await remoteFileDigest(path, fileSystem: fileSystem))
    }

    private func remoteFileMatchesLocal(path: String, localURL: URL,
                                        fileSystem: any RemoteFileSystem) async throws -> Bool {
        let localDigest = try Checksums.sha256(of: localURL).sha256
        return localDigest == (try await remoteFileDigest(path, fileSystem: fileSystem))
    }

    private func selectArchiveEntries<Entry>(
        _ entries: [Entry],
        path: String,
        mask: String,
        entryPath: (Entry) -> String,
        isDirectory: (Entry) -> Bool
    ) -> [Entry] {
        let basePath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let basePrefix = basePath.isEmpty ? "" : basePath + "/"
        let candidates = entries.filter { entry in
            let candidatePath = entryPath(entry).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return basePath.isEmpty || candidatePath == basePath || candidatePath.hasPrefix(basePrefix)
        }
        let trimmedMask = mask.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedMask.isEmpty, trimmedMask != "*" else { return candidates }
        let matcher = FileNamePattern.Matcher(patterns: trimmedMask)
        let includedFiles = candidates.compactMap { entry -> String? in
            guard !isDirectory(entry), matcher.matches(URL(fileURLWithPath: entryPath(entry)).lastPathComponent) else {
                return nil
            }
            return entryPath(entry).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        return candidates.filter { entry in
            let candidatePath = entryPath(entry).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !isDirectory(entry) {
                return matcher.matches(URL(fileURLWithPath: candidatePath).lastPathComponent)
            }
            let prefix = candidatePath.isEmpty ? "" : candidatePath + "/"
            return includedFiles.contains { $0.hasPrefix(prefix) }
        }
    }

    /// Uploads an extracted entry. Every file of a folder is an item of its own: a conflict the provider reports is asked
    /// about through `conflict`, exactly like a local file's upload. Returns how many files
    /// were uploaded and how many were left out. With `forMove`, every uploaded file is
    /// compared with the server's digest of it (`uploadedCopyKeepsSource`); `unverified`
    /// tells that the server gave none for at least one, so that the move only copied.
    func uploadTree(_ root: URL, to destination: String, profileID: String, source: PaneEntryReference,
                    settings: OperationSettings, createRoot: Bool = true, forMove: Bool = false,
                    reserving batchNames: Set<String>,
                    conflict: @escaping ConflictResolver,
                    progress: @escaping @Sendable (UInt64) -> Void) async throws -> (completed: Int, skipped: Int, unverified: Bool, path: String) {
        let fs = try await remoteFileSystem(profileID)
        var completed = 0, skipped = 0, unverified = false
        var publishedRoot = destination
        func upload(_ item: URL, to remotePath: String, isRoot: Bool, reserving names: Set<String>) async throws {
            try Task.checkCancellation()
            try OperationAuthority.current?.requireFileChanges()
            var info = stat()
            guard lstat(item.path, &info) == 0 else {
                throw PaneOperationFailure.failed(String(localized: "Extracted staging path is missing", bundle: .main, comment: "Pane operation error."))
            }
            // Out of an extraction's folder, only what the extraction put there: a file is
            // asked about again when the client has opened it.
            if let extraction = StagedEntry.delivering, item.standardizedFileURL != extraction.url.standardizedFileURL {
                try extraction.require(item)
            }
            if info.st_mode & S_IFMT == S_IFDIR {
                if createRoot || !isRoot { try await fs.makeDirectory(path: remotePath) }
                let children = try FileManager.default.contentsOfDirectory(atPath: item.path).sorted()
                let siblings = isRoot && !createRoot ? names.union(children) : Set(children)
                for name in children {
                    try await upload(item.appendingPathComponent(name), to: Self.join(remotePath, name),
                                     isRoot: false, reserving: siblings)
                }
                return
            }
            let uploaded = try await performRemoteTransfer(source: source, profileID: profileID, target: remotePath,
                                                           fileSystem: fs, reserving: names, callback: conflict) { path, policy in
                try await fs.upload(from: item, to: path, conflict: policy) { progress($0.bytesTransferred) }
            }
            guard uploaded.outcome == .completed else { skipped += 1; return }
            if isRoot { publishedRoot = uploaded.path }
            if settings.verifyCopiesWithChecksum, !(try await localFileMatchesRemote(item, path: uploaded.path, fileSystem: fs)) {
                throw PaneOperationFailure.failed(String(localized: "SHA-256 verification failed for the remote extraction.", bundle: .main, comment: "Pane operation error."))
            }
            // Once the server has given no digest, the entry stays whatever the next file's is.
            if forMove, !unverified,
               try await uploadedCopyKeepsSource(item, at: uploaded.path, named: item.lastPathComponent, fileSystem: fs) != nil {
                unverified = true
            }
            completed += 1
        }
        try await upload(root, to: destination, isRoot: true, reserving: batchNames)
        return (completed, skipped, unverified, publishedRoot)
    }
}
/// Answers the conflicts of one operation: with its policy, with what the user answered for
/// "all remaining conflicts", or by asking.
///
/// The policy answers each conflict when it is found and its answer is never remembered, so an
/// automation API operation's `overwrite` is used only while "Allow destructive operations
/// without confirmation" is still on at that conflict; after that the user is asked. An "apply
/// to all" Overwrite the user gave while that switch was on does not outlast it either: it is
/// forgotten for the conflicts that follow, and for a file it was already applied to it is a
/// grant the authority asks for again immediately before that file is replaced, like an answer
/// of the policy. An "apply to all" the user gave while the switch was off never rested on it
/// and stays the user's answer.
private final class ConflictAnswers: @unchecked Sendable {
    private let policy: PaneConflictPolicy
    private let authority: OperationAuthority?
    private let ask: PaneFileOperations.ConflictResolver
    private let memory = ConflictDecisionMemory()
    private let lock = NSLock()
    private var hadUnattended: Bool
    /// The remembered "apply to all" Overwrite was given while unattended overwriting was allowed.
    private var rememberedWhileUnattended = false

    init(policy: PaneConflictPolicy, authority: OperationAuthority?, ask: @escaping PaneFileOperations.ConflictResolver) {
        self.policy = policy
        self.authority = authority
        self.ask = ask
        hadUnattended = authority?.mayActUnattended() ?? false
    }

    func resolve(_ conflict: PaneFileConflict) async -> ConflictResolution {
        if lostUnattended() { memory.forgetOverwrite() }
        let key = OperationAuthority.key(for: conflict.destination)
        let answeredNow = Flag()
        let answer = await memory.resolve(isTypeMismatch: !conflict.canOverwrite, allowsKeepBoth: conflict.allowsKeepBoth,
                                          sourceInfo: conflict.sourceInfo, destinationInfo: conflict.destinationInfo,
                                          askingAgain: conflict.isAskedAgain) {
            answeredNow.set()
            // The policy answers a conflict as it is found. One whose destination changed after
            // that answer is the user's to decide: nobody chose to replace what is there now.
            if !conflict.isAskedAgain, let answer = self.policyAnswer(for: conflict) { return answer }
            let answer = await self.ask(conflict)
            self.authority?.noteUserAnswer(for: key)
            if answer == .replaceAll || answer == .replaceAllOlder { self.remember(whileUnattended: self.authority?.mayActUnattended() ?? false) }
            return answer
        }
        // Nobody was asked about this file: the answer is the remembered "apply to all".
        if let authority, !answeredNow.isSet, answer == .replace {
            if rememberedUnattended() { authority.noteUnattendedAnswer(for: key) } else { authority.noteUserAnswer(for: key) }
        }
        return answer
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
        func set() { lock.lock(); value = true; lock.unlock() }
    }

    private func remember(whileUnattended: Bool) {
        lock.lock()
        rememberedWhileUnattended = whileUnattended
        lock.unlock()
    }

    private func rememberedUnattended() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return rememberedWhileUnattended
    }

    /// Whether unattended overwriting was allowed when this was last asked and is not any more.
    private func lostUnattended() -> Bool {
        guard let authority else { return false }
        let allowed = authority.mayActUnattended()
        lock.lock()
        defer { lock.unlock() }
        defer { hadUnattended = allowed }
        return hadUnattended && !allowed
    }

    /// The policy's answer for this one conflict, or nil when the user must be asked.
    private func policyAnswer(for conflict: PaneFileConflict) -> ConflictResolution? {
        // A client that asked for Overwrite where the server cannot replace a file gets no
        // sheet in its place: the answer is passed on, and the upload fails the item with it.
        if conflict.serverCannotReplace, policy == .overwrite || policy == .overwriteOlder { return .replace }
        switch policy.presetResolution(isTypeMismatch: !conflict.canOverwrite, allowsKeepBoth: conflict.allowsKeepBoth) {
        case nil: return nil
        case .skipAll?: return .skip
        case .keepBothAll?: return .keepBoth
        case .replaceAll?, .replaceAllOlder?:
            // Without the user, and so only while that is still allowed.
            guard authority?.mayActUnattended() ?? true else { return nil }
            if policy == .overwriteOlder,
               ConflictDecisionMemory.sourceIsNewer(conflict.sourceInfo, conflict.destinationInfo) != true { return .skip }
            authority?.noteUnattendedAnswer(for: OperationAuthority.key(for: conflict.destination))
            return .replace
        case let other?: return other
        }
    }
}

private enum PaneOperationFailure: Error, LocalizedError {
    case unsupported(String), failed(String)
    var errorDescription: String? { switch self { case .unsupported(let value), .failed(let value): value } }
}
private final class PaneOperationProgressReporter: @unchecked Sendable {
    private let lock = NSLock()
    private let totalItems: Int
    private let deliver: @Sendable (FileOperationProgress) -> Void
    private var bytesCopied: Int64 = 0
    private var lastItem = -1
    private var lastTransferBytes: UInt64 = 0
    init(totalItems: Int, deliver: @escaping @Sendable (FileOperationProgress) -> Void) {
        self.totalItems = totalItems; self.deliver = deliver
    }
    func transferred(_ value: UInt64, index: Int, path: String) -> FileOperationProgress {
        lock.lock(); defer { lock.unlock() }
        if lastItem != index { lastItem = index; lastTransferBytes = 0 }
        let delta = value >= lastTransferBytes ? value - lastTransferBytes : value
        bytesCopied += Int64(clamping: delta); lastTransferBytes = value
        return FileOperationProgress(completedItems: index, totalItems: totalItems, currentPath: path, bytesCopied: bytesCopied)
    }
    func completed(index: Int, path: String) -> FileOperationProgress {
        lock.lock(); defer { lock.unlock() }
        lastItem = index; lastTransferBytes = 0
        return FileOperationProgress(completedItems: index, totalItems: totalItems, currentPath: path, bytesCopied: bytesCopied)
    }
}

