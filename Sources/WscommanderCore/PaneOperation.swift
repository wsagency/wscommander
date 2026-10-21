import Foundation
import Darwin

public enum PaneOperationKind: Sendable { case copy, move, rename, createDirectory, delete, extractFromArchive, pack }

public struct PaneOperation: Sendable {
    public let id: UUID
    public let kind: PaneOperationKind
    public let sources: [PaneEntryReference]
    public let destination: PaneLocation?
    public let name: String?
    public let compressionMethod: ArchiveCompressionMethod
    public let settings: OperationSettings
    public init(id: UUID = UUID(), kind: PaneOperationKind, sources: [PaneEntryReference] = [], destination: PaneLocation? = nil, name: String? = nil,
                compressionMethod: ArchiveCompressionMethod = .deflate, settings: OperationSettings = .init()) {
        self.id = id; self.kind = kind; self.sources = sources; self.destination = destination
        self.name = name; self.compressionMethod = compressionMethod; self.settings = settings
    }
    public func withSettings(_ settings: OperationSettings) -> Self {
        Self(id: id, kind: kind, sources: sources, destination: destination, name: name,
             compressionMethod: compressionMethod, settings: settings)
    }
    public static func copy(_ sources: [PaneEntryReference], to destination: PaneLocation) -> Self { .init(kind: .copy, sources: sources, destination: destination) }
    public static func move(_ sources: [PaneEntryReference], to destination: PaneLocation) -> Self { .init(kind: .move, sources: sources, destination: destination) }
    public static func extract(_ sources: [PaneEntryReference], to destination: PaneLocation) -> Self { .init(kind: .extractFromArchive, sources: sources, destination: destination) }
    /// Creates a ZIP archive from local entries at a destination location; nonlocal destinations are unsupported.
    public static func pack(_ sources: [PaneEntryReference], named name: String, into destination: PaneLocation,
                            method: ArchiveCompressionMethod) -> Self {
        .init(kind: .pack, sources: sources, destination: destination, name: name, compressionMethod: method)
    }
    public static func createDirectory(named name: String, in destination: PaneLocation) -> Self { .init(kind: .createDirectory, destination: destination, name: name) }
    public static func rename(_ source: PaneEntryReference, to name: String) -> Self { .init(kind: .rename, sources: [source], name: name) }
    public static func delete(_ sources: [PaneEntryReference]) -> Self { .init(kind: .delete, sources: sources) }
    public var itemCount: Int {
        switch kind {
        case .pack: return 1
        default: return max(1, sources.count)
        }
    }
}

public struct PaneFileConflict: Sendable, Equatable {
    public let source: PaneEntryReference?
    public let destination: PaneEntryReference
    public init(source: PaneEntryReference?, destination: PaneEntryReference) { self.source = source; self.destination = destination }
}

public enum PaneOperationOutcome: Sendable, Equatable { case completed, skipped, failed(String), cancelled, unsupported(String) }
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
    private let local: any FileOperations
    private let remote: RemotePaneLocationProvider
    public init(local: any FileOperations = LocalFileOperations(), remote: RemotePaneLocationProvider) { self.local = local; self.remote = remote }

    public func perform(_ operation: PaneOperation, resolveConflict: @escaping ConflictResolver = { _ in .cancelRemaining },
                        progress: @escaping @Sendable (FileOperationProgress) -> Void = { _ in }) async -> PaneOperationReport {
        var results: [PaneOperationItemResult] = []
        let total = operation.itemCount
        let reporter = PaneOperationProgressReporter(totalItems: total, deliver: progress)
        do {
            try Task.checkCancellation()
            switch operation.kind {
            case .createDirectory:
                guard let destination = operation.destination, let name = operation.name else { return unsupported(operation, "Missing directory name or destination") }
                switch destination {
                case .local(let url): try FileManager.default.createDirectory(at: url.appendingPathComponent(name, isDirectory: true), withIntermediateDirectories: false)
                case .remote(let id, let path): try await remoteFileSystem(id).makeDirectory(path: Self.join(path, name))
                case .archive: return unsupported(operation, "Archives are read-only")
                }
                results.append(.init(source: nil, destination: nil, outcome: .completed))
            case .rename:
                guard let source = operation.sources.first, let name = operation.name else { return unsupported(operation, "Missing source or destination name") }
                switch source {
                case .local(let url):
                    let target = url.deletingLastPathComponent().appendingPathComponent(name)
                    try FileManager.default.moveItem(at: url, to: target)
                    results.append(.init(source: source, destination: .local(target), outcome: .completed))
                case .remote(let id, let path):
                    let target = (path as NSString).deletingLastPathComponent + "/" + name
                    try await remoteFileSystem(id).rename(from: path, to: target)
                    results.append(.init(source: source, destination: .remote(profileID: id, path: target), outcome: .completed))
                case .archive: return unsupported(operation, "Archives are read-only")
                }
            case .delete:
                for (index, source) in operation.sources.enumerated() {
                    try Task.checkCancellation()
                    switch source {
                    case .local(let url): try FileManager.default.removeItem(at: url)
                    case .remote(let id, let path):
                        // RemoteEntry metadata determines directory-ness without converting the reference to a URL.
                        let parent = (path as NSString).deletingLastPathComponent
                        let name = (path as NSString).lastPathComponent
                        let entry = try await remoteFileSystem(id).list(path: parent).first { $0.name == name }
                        try await remoteFileSystem(id).delete(path: path, isDirectory: entry?.isDirectory ?? false)
                    case .archive: return unsupported(operation, "Archives are read-only")
                    }
                    progress(reporter.completed(index: index + 1, path: label(source)))
                }
            case .pack:
                guard let destination = operation.destination, let name = operation.name else {
                    return unsupported(operation, "Missing archive name or destination")
                }
                let destinationFolder: URL
                switch destination {
                case .local(let url): destinationFolder = url
                case .archive: return unsupported(operation, "Packing into an archive is unsupported")
                case .remote: return unsupported(operation, "Packing directly to a remote pane is unsupported")
                }
                let sources = operation.sources.compactMap { reference -> URL? in
                    guard case .local(let url) = reference else { return nil }
                    return url
                }
                guard !sources.isEmpty, sources.count == operation.sources.count else {
                    return unsupported(operation, "Pack requires one or more local entries")
                }
                let archiveURL = destinationFolder.appendingPathComponent(name)
                let created = try await createArchive(
                    from: sources,
                    sourceReference: operation.sources.first,
                    at: archiveURL,
                    method: operation.compressionMethod,
                    resolveConflict: resolveConflict
                ) { path, bytes, _ in
                    progress(reporter.transferred(bytes, index: 0, path: path))
                }
                results.append(.init(source: nil, destination: .local(archiveURL),
                                     outcome: created ? .completed : .skipped))
                progress(reporter.completed(index: 1, path: archiveURL.path))
            case .copy, .move, .extractFromArchive:
                guard let destination = operation.destination else { return unsupported(operation, "Missing destination") }
                if case .archive = destination { return unsupported(operation, "Copying into an archive is unsupported") }
                for (index, source) in operation.sources.enumerated() {
                    try Task.checkCancellation()
                    let target = try await copy(source, destination: destination, settings: operation.settings,
                                                conflict: resolveConflict) { transferred in
                        progress(reporter.transferred(transferred, index: index, path: label(source)))
                    }
                    if target.skipped {
                        results.append(.init(source: source, destination: nil, outcome: .skipped))
                    } else {
                        results.append(.init(source: source, destination: target.reference, outcome: .completed))
                        if case .move = operation.kind {
                            // Cross-provider moves are copy-then-delete; source deletion occurs only after a completed copy.
                            try await delete(source)
                        }
                    }
                    progress(reporter.completed(index: index + 1, path: label(source)))
                }
            }
        } catch is CancellationError {
            return PaneOperationReport(items: results + operation.sources.dropFirst(results.count).map { .init(source: $0, destination: nil, outcome: .cancelled) }, wasCancelled: true)
        } catch PaneOperationFailure.unsupported(let message) {
            results.append(.init(source: operation.sources.dropFirst(results.count).first, destination: nil, outcome: .unsupported(message)))
        } catch {
            let source = operation.sources.dropFirst(results.count).first
            results.append(.init(source: source, destination: nil, outcome: .failed(error.localizedDescription)))
        }
        return PaneOperationReport(items: results, wasCancelled: false)
    }

    private func createArchive(from sources: [URL], sourceReference: PaneEntryReference?, at archiveURL: URL,
                               method: ArchiveCompressionMethod, resolveConflict: @escaping ConflictResolver,
                               progress: @escaping @Sendable (String, UInt64, UInt64) -> Void) async throws -> Bool {
        while true {
            try Task.checkCancellation()
            var metadata = stat()
            let exists = lstat(archiveURL.path, &metadata) == 0
            if !exists && errno != ENOENT {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            if exists {
                switch await resolveConflict(PaneFileConflict(source: sourceReference, destination: .local(archiveURL))) {
                case .skip: return false
                case .replace:
                    try Task.checkCancellation()
                case .cancelRemaining: throw CancellationError()
                }
            }
            let stagingURL = archiveURL.deletingLastPathComponent()
                .appendingPathComponent(".wscommander-pack-\(UUID().uuidString).zip")
            defer { try? FileManager.default.removeItem(at: stagingURL) }
            let writerTask = Task.detached(priority: .userInitiated) {
                try ZipArchiveWriter.create(from: sources, at: stagingURL, options: method, progress: progress)
            }
            do {
                _ = try await withTaskCancellationHandler {
                    try await writerTask.value
                } onCancel: {
                    writerTask.cancel()
                }
                try Task.checkCancellation()
                let flags = exists ? 0 : UInt32(RENAME_EXCL)
                let result = stagingURL.withUnsafeFileSystemRepresentation { sourcePath in
                    archiveURL.withUnsafeFileSystemRepresentation { destinationPath in
                        guard let sourcePath, let destinationPath else { return Int32(-1) }
                        return renamex_np(sourcePath, destinationPath, flags)
                    }
                }
                if result == 0 { return true }
                if errno == EEXIST { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            } catch ArchiveError.conflict {
                // A path created after the existence check is resolved on the next loop before retry.
            }
        }
    }
    private struct CopyResult { let reference: PaneEntryReference; let skipped: Bool }
    private func configuredLocalOperations(_ settings: OperationSettings) -> any FileOperations {
        (local as? LocalFileOperations)?.withSettings(settings) ?? local
    }
    private func copy(_ source: PaneEntryReference, destination: PaneLocation, settings: OperationSettings,
                      conflict: @escaping ConflictResolver,
                      progress: @escaping @Sendable (UInt64) -> Void) async throws -> CopyResult {
        let localOperations = configuredLocalOperations(settings)
        switch (source, destination) {
        case (.local(let sourceURL), .local(let folder)):
            let target = folder.appendingPathComponent(sourceURL.lastPathComponent)
            let op = FileOperation.copy(sources: [sourceURL], destinationDirectory: folder)
            let report = await localOperations.perform(op, resolveConflict: { fileConflict in
                let sourceReference = fileConflict.source.map(PaneEntryReference.local)
                return await conflict(PaneFileConflict(source: sourceReference, destination: .local(fileConflict.destination)))
            }, progress: { progress(UInt64(max(0, $0.bytesCopied))) })
            try check(report)
            return CopyResult(reference: .local(target), skipped: report.items.first?.outcome == .skipped)
        case (.local(let sourceURL), .remote(let id, let path)):
            let target = Self.join(path, sourceURL.lastPathComponent)
            let destination = PaneEntryReference.remote(profileID: id, path: target)
            let policy = try await remotePolicy(source, target: destination, callback: conflict)
            let fs = try await remoteFileSystem(id)
            let out = try await performRemoteTransfer(source: source, destination: destination, policy: policy, callback: conflict) { policy in
                try await fs.upload(from: sourceURL, to: target, conflict: policy) { progress($0.bytesTransferred) }
            }
            if out == .completed && settings.verifyCopiesWithChecksum,
               !(try await localFileMatchesRemote(sourceURL, path: target, fileSystem: fs)) {
                throw PaneOperationFailure.failed("SHA-256 verification failed for the remote copy.")
            }
            return CopyResult(reference: destination, skipped: out == .skipped)
        case (.remote(let id, let path), .local(let folder)):
            let target = folder.appendingPathComponent((path as NSString).lastPathComponent)
            let destination = PaneEntryReference.local(target)
            let policy = try await remotePolicy(source, target: destination, callback: conflict)
            let fs = try await remoteFileSystem(id)
            let out = try await performRemoteTransfer(source: source, destination: destination, policy: policy, callback: conflict) { policy in
                try await fs.download(from: path, to: target, conflict: policy) { progress($0.bytesTransferred) }
            }
            if out == .completed && settings.verifyCopiesWithChecksum,
               !(try await remoteFileMatchesLocal(path: path, localURL: target, fileSystem: fs)) {
                throw PaneOperationFailure.failed("SHA-256 verification failed for the downloaded copy.")
            }
            return CopyResult(reference: destination, skipped: out == .skipped)
        case (.archive(let archiveURL, let path), .local(let folder)):
            let staging = folder.appendingPathComponent(".wscommander-extract-\(UUID().uuidString)",
                                                        isDirectory: true)
            defer { try? FileManager.default.removeItem(at: staging) }
            try await extractArchive(archiveURL, path: path, to: staging) { _, amount, _ in
                progress(amount)
            }
            let stagedSources: [URL]
            if path.isEmpty {
                stagedSources = try FileManager.default.contentsOfDirectory(
                    at: staging, includingPropertiesForKeys: nil
                )
            } else {
                let archiveRoot = path.split(separator: "/").first.map(String.init) ?? path
                stagedSources = [staging.appendingPathComponent(archiveRoot)]
            }
            let archiveRoot = path.split(separator: "/").first.map(String.init)
            let target = archiveRoot.map { folder.appendingPathComponent($0) } ?? folder
            let report = await localOperations.perform(.copy(sources: stagedSources, destinationDirectory: folder),
                                             resolveConflict: { fileConflict in
                let sourceReference = fileConflict.source.map(PaneEntryReference.local)
                return await conflict(PaneFileConflict(source: sourceReference,
                                                       destination: .local(fileConflict.destination)))
            }, progress: { progress(UInt64(max(0, $0.bytesCopied))) })
            try check(report)
            let skipped = report.items.allSatisfy { $0.outcome == .skipped }
            return CopyResult(reference: .local(target), skipped: skipped)
        case (.archive(let archiveURL, let path), .remote(let id, let remotePath)):
            let staging = FileManager.default.temporaryDirectory
                .appendingPathComponent("wscommander-extract-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: staging) }
            try await extractArchive(archiveURL, path: path, to: staging) { _, amount, _ in
                progress(amount)
            }
            let targetPath = path.isEmpty ? remotePath : Self.join(remotePath, (path as NSString).lastPathComponent)
            let root = path.isEmpty ? staging : staging.appendingPathComponent(path)
            let policy: RemoteConflictPolicy = path.isEmpty ? .fail
                : try await remotePolicy(source, target: .remote(profileID: id, path: targetPath), callback: conflict)
            let uploaded = try await uploadTree(root, to: targetPath, profileID: id, policy: policy,
                                                settings: settings, createRoot: !path.isEmpty, progress: progress)
            return CopyResult(reference: .remote(profileID: id, path: targetPath), skipped: !uploaded)
        case (.remote, .remote): throw PaneOperationFailure.unsupported("Remote-to-remote copy is unsupported")
        case (_, .archive): throw PaneOperationFailure.unsupported("Copying into an archive is unsupported")
        }
    }
    private func performRemoteTransfer(
        source: PaneEntryReference,
        destination: PaneEntryReference,
        policy: RemoteConflictPolicy,
        callback: ConflictResolver,
        transfer: @escaping @Sendable (RemoteConflictPolicy) async throws -> RemoteTransferOutcome
    ) async throws -> RemoteTransferOutcome {
        do {
            return try await transfer(policy)
        } catch RemoteFileSystemError.conflict {
            guard policy == .fail else { throw RemoteFileSystemError.conflict(label(destination)) }
            switch await callback(PaneFileConflict(source: source, destination: destination)) {
            case .skip: return .skipped
            case .replace: return try await transfer(.replace)
            case .cancelRemaining: throw CancellationError()
            }
        }
    }

    private func remotePolicy(_ source: PaneEntryReference, target: PaneEntryReference, callback: ConflictResolver) async throws -> RemoteConflictPolicy {
        guard try await destinationExists(target) else { return .fail }
        switch await callback(PaneFileConflict(source: source, destination: target)) {
        case .skip: return .skip
        case .replace: return .replace
        case .cancelRemaining: throw CancellationError()
        }
    }

    private func destinationExists(_ destination: PaneEntryReference) async throws -> Bool {
        switch destination {
        case .local(let url): return FileManager.default.fileExists(atPath: url.path)
        case .remote(let id, let path):
            let parent = (path as NSString).deletingLastPathComponent
            let name = (path as NSString).lastPathComponent
            return try await remoteFileSystem(id).list(path: parent).contains { $0.name == name }
        case .archive: return false
        }
    }
    private func remoteFileSystem(_ id: String) async throws -> any RemoteFileSystem {
        guard let profile = remote.profile(profileID: id) else { throw RemoteFileSystemError.connectionLost("Remote profile is unavailable") }
        // list() creates/obtains the session lazily; a zero-side-effect profile handshake is not exposed.
        return try await remote.sessionForOperation(profileID: id, profile: profile)
    }
    private func delete(_ source: PaneEntryReference) async throws {
        switch source {
        case .local(let url): try FileManager.default.removeItem(at: url)
        case .remote(let id, let path):
            let parent = (path as NSString).deletingLastPathComponent; let name = (path as NSString).lastPathComponent
            let item = try await remoteFileSystem(id).list(path: parent).first { $0.name == name }
            try await remoteFileSystem(id).delete(path: path, isDirectory: item?.isDirectory ?? false)
        case .archive: throw PaneOperationFailure.unsupported("Archives are read-only")
        }
    }
    private func check(_ report: FileOperationReport) throws {
        if report.wasCancelled { throw CancellationError() }
        if let result = report.items.first(where: { if case .failed = $0.outcome { true } else { false } }) {
            if case .failed(let message) = result.outcome { throw PaneOperationFailure.failed(message) }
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
        progress: @escaping @Sendable (String, UInt64, UInt64) -> Void
    ) async throws {
        try ArchiveStagingDirectory.prepare(staging)
        let cache = ArchiveDirectoryCache()
        let format = try await cache.format(at: archiveURL)
        let prefix = path.isEmpty ? "" : path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/"
        switch format {
        case .zip:
            let archive = try await cache.archive(at: archiveURL)
            let selected = path.isEmpty ? archive.entries : archive.entries.filter {
                $0.path == path || $0.path.hasPrefix(prefix)
            }
            guard !selected.isEmpty else {
                throw ArchiveError.invalidArchive("archive entry not found: \(path)")
            }
            _ = try archive.extract(selected, to: staging, conflict: .fail, progress: progress)
        case .tar:
            let archive = try await cache.tarArchive(at: archiveURL)
            let selected = path.isEmpty ? archive.entries : archive.entries.filter {
                $0.path == path || $0.path.hasPrefix(prefix)
            }
            guard !selected.isEmpty else {
                throw TarArchiveError.invalidArchive("archive entry not found: \(path)")
            }
            _ = try archive.extract(selected, to: staging, conflict: .fail, progress: progress)
        case let format? where format == .gzip || format == .xz || format == .bzip2:
            let archive = try await cache.streamArchive(at: archiveURL, format: format)
            let selected = path.isEmpty ? archive.entries : archive.entries.filter { $0.path == path }
            guard !selected.isEmpty else {
                throw ProcessGroupRunnerError.failed("Compressed stream entry not found: \(path)")
            }
            _ = try archive.extract(selected, to: staging, conflict: .fail, progress: progress)
        case let format? where BsdtarArchiveReader.isProcessBacked(format):
            let archive = try await cache.bsdtarArchive(at: archiveURL, format: format)
            let selected = path.isEmpty ? archive.entries : archive.entries.filter {
                $0.path == path || $0.path.hasPrefix(prefix)
            }
            guard !selected.isEmpty else {
                throw ProcessGroupRunnerError.failed("Archive entry not found: \(path)")
            }
            _ = try archive.extract(selected, to: staging, conflict: .fail, progress: progress)
        default:
            throw ArchiveProviderError.unsupportedFormat(format?.rawValue ?? "unknown")
        }
    }
    private func remoteFileDigest(_ path: String, fileSystem: any RemoteFileSystem) async throws -> String {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("wscommander-verify-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let outcome = try await fileSystem.download(from: path, to: temporary, conflict: .fail, progress: { _ in })
        guard outcome == .completed else {
            throw PaneOperationFailure.failed("Remote checksum verification could not read the copied file.")
        }
        return try Checksums.sha256(of: temporary).sha256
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


    func uploadTree(_ root: URL, to destination: String, profileID: String, policy: RemoteConflictPolicy,
                    settings: OperationSettings, createRoot: Bool = true,
                    progress: @escaping @Sendable (UInt64) -> Void) async throws -> Bool {
        let fs = try await remoteFileSystem(profileID)
        var isDirectory = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory) else {
            throw PaneOperationFailure.failed("Extracted staging path is missing")
        }
        if isDirectory.boolValue {
            if createRoot { try await fs.makeDirectory(path: destination) }
            guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
                throw PaneOperationFailure.failed("Could not enumerate extracted archive content")
            }
            for item in enumerator.allObjects.compactMap({ $0 as? URL }) {
                try Task.checkCancellation()
                let relative = String(item.path.dropFirst(root.path.count + 1))
                let remotePath = Self.join(destination, relative)
                let values = try item.resourceValues(forKeys: [.isDirectoryKey])
                if values.isDirectory == true {
                    try await fs.makeDirectory(path: remotePath)
                } else {
                    let outcome = try await fs.upload(from: item, to: remotePath, conflict: policy) { progress($0.bytesTransferred) }
                    if settings.verifyCopiesWithChecksum, outcome == .completed,
                       !(try await localFileMatchesRemote(item, path: remotePath, fileSystem: fs)) {
                        throw PaneOperationFailure.failed("SHA-256 verification failed for the remote extraction.")
                    }
                }
            }
        } else {
            let outcome = try await fs.upload(from: root, to: destination, conflict: policy) { progress($0.bytesTransferred) }
            if settings.verifyCopiesWithChecksum, outcome == .completed,
               !(try await localFileMatchesRemote(root, path: destination, fileSystem: fs)) {
                throw PaneOperationFailure.failed("SHA-256 verification failed for the remote extraction.")
            }
            return outcome != .skipped
        }
        return true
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

