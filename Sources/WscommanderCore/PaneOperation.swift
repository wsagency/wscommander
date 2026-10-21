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
    public let packOptions: ArchivePackOptions
    public let unpackOptions: ArchiveUnpackOptions
    public init(id: UUID = UUID(), kind: PaneOperationKind, sources: [PaneEntryReference] = [], destination: PaneLocation? = nil, name: String? = nil,
                compressionMethod: ArchiveCompressionMethod = .deflate, settings: OperationSettings = .init(),
                packOptions: ArchivePackOptions = ArchivePackOptions(),
                unpackOptions: ArchiveUnpackOptions = ArchiveUnpackOptions()) {
        self.id = id
        self.kind = kind
        self.sources = sources
        self.destination = destination
        self.name = name
        self.compressionMethod = compressionMethod
        self.settings = settings
        self.packOptions = packOptions
        self.unpackOptions = unpackOptions
    }
    public func withSettings(_ settings: OperationSettings) -> Self {
        Self(id: id, kind: kind, sources: sources, destination: destination, name: name,
             compressionMethod: compressionMethod, settings: settings,
             packOptions: packOptions, unpackOptions: unpackOptions)
    }
    public static func copy(_ sources: [PaneEntryReference], to destination: PaneLocation) -> Self { .init(kind: .copy, sources: sources, destination: destination) }
    public static func move(_ sources: [PaneEntryReference], to destination: PaneLocation) -> Self { .init(kind: .move, sources: sources, destination: destination) }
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
                guard let destination = operation.destination, let name = operation.name else {
                    return unsupported(operation, "Missing directory name or destination")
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
                    guard let format = try await ArchiveDirectoryCache().format(at: archiveURL),
                          format.isModifiable else {
                        return unsupported(operation, "This archive format is read-only.")
                    }
                    let path = try archiveChildPath(innerPath, name)
                    let existing = try archiveMutationEntryMap(at: archiveURL, format: format)[path] != nil
                    var plan = ArchiveMutationPlan()
                    if existing {
                        switch await resolveConflict(PaneFileConflict(
                            source: nil, destination: .archive(archiveURL: archiveURL, path: path)
                        )) {
                        case .skip:
                            return PaneOperationReport(
                                items: [.init(source: nil, destination: .archive(archiveURL: archiveURL, path: path),
                                              outcome: .skipped)],
                                wasCancelled: false
                            )
                        case .replace: plan.removals.insert(path)
                        case .cancelRemaining: throw CancellationError()
                        }
                    }
                    plan.directories.insert(path)
                    _ = try await modifyArchive(archiveURL, format: format, plan: plan)
                    createdDestination = .archive(archiveURL: archiveURL, path: path)
                }
                results.append(.init(source: nil, destination: createdDestination, outcome: .completed))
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
                case .archive(let archiveURL, let sourcePath):
                    guard let format = try await ArchiveDirectoryCache().format(at: archiveURL),
                          format.isModifiable else {
                        return unsupported(operation, "This archive format is read-only.")
                    }
                    let entries = try archiveMutationEntryMap(at: archiveURL, format: format)
                    guard entries[sourcePath] != nil else {
                        throw ArchiveError.invalidArchive("archive entry not found: \(sourcePath)")
                    }
                    let parent = (sourcePath as NSString).deletingLastPathComponent
                    let targetPath = try archiveChildPath(parent == "." ? "" : parent, name)
                    if targetPath == sourcePath {
                        results.append(.init(source: source, destination: source, outcome: .completed))
                        break
                    }
                    let targetExists = entries[targetPath] != nil
                    var plan = ArchiveMutationPlan()
                    if targetExists {
                        switch await resolveConflict(PaneFileConflict(
                            source: source, destination: .archive(archiveURL: archiveURL, path: targetPath)
                        )) {
                        case .skip:
                            results.append(.init(source: source, destination: nil, outcome: .skipped))
                            break
                        case .replace: plan.removals.insert(targetPath)
                        case .cancelRemaining: throw CancellationError()
                        }
                    }
                    if !results.contains(where: { $0.source == source }) {
                        plan.renames[sourcePath] = targetPath
                        _ = try await modifyArchive(archiveURL, format: format, plan: plan)
                        results.append(.init(source: source,
                                             destination: .archive(archiveURL: archiveURL, path: targetPath),
                                             outcome: .completed))
                    }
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
                    case .archive(let archiveURL, let path):
                        guard let format = try await ArchiveDirectoryCache().format(at: archiveURL),
                              format.isModifiable else {
                            return unsupported(operation, "This archive format is read-only.")
                        }
                        guard try archiveMutationEntryMap(at: archiveURL, format: format)[path] != nil else {
                            throw ArchiveError.invalidArchive("archive entry not found: \(path)")
                        }
                        var plan = ArchiveMutationPlan()
                        plan.removals.insert(path)
                        _ = try await modifyArchive(archiveURL, format: format, plan: plan)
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
                let options = operation.packOptions
                if options.separateArchives {
                    for (index, pair) in zip(operation.sources, sources).enumerated() {
                        try Task.checkCancellation()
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
                        if commit.created && options.moveSources && !skipped { try await delete(sourceReference) }
                        results.append(.init(source: sourceReference,
                                             destination: commit.created ? .local(archiveURL) : nil,
                                             outcome: commit.created && !skipped ? .completed : .skipped))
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
                    if commit.created && options.moveSources {
                        for (sourceReference, sourceURL) in zip(operation.sources, sources)
                        where !Self.shouldPreservePackSource(
                            sourceURL, options: options, skippedSymlinks: commit.skippedSymlinks
                        ) {
                            try await delete(sourceReference)
                        }
                    }
                    results.append(.init(source: nil, destination: commit.created ? .local(archiveURL) : nil,
                                         outcome: commit.created ? .completed : .skipped))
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
                    return unsupported(operation, "Missing destination")
                }
                if case .archive = destination, operation.kind == .extractFromArchive {
                    return unsupported(operation, "Unpacking into an archive is unsupported")
                }
                for (index, source) in operation.sources.enumerated() {
                    try Task.checkCancellation()
                    var targetDestination = destination
                    if operation.kind == .extractFromArchive,
                       operation.unpackOptions.separateSubdirectories,
                       case .archive(let archiveURL, let path) = source,
                       path.isEmpty {
                        targetDestination = try await unpackDestination(for: archiveURL, in: destination)
                    }
                    let unpackOptions = operation.kind == .extractFromArchive
                        ? operation.unpackOptions : ArchiveUnpackOptions()
                    let target = try await copy(
                        source, destination: targetDestination, settings: operation.settings,
                        conflict: resolveConflict, unpackOptions: unpackOptions
                    ) { transferred in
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

    private func createArchive(
        from sources: [URL],
        sourceReference: PaneEntryReference?,
        at archiveURL: URL,
        options: ArchivePackOptions,
        resolveConflict: @escaping ConflictResolver,
        progress: @escaping @Sendable (String, UInt64, UInt64) -> Void
    ) async throws -> ArchiveCommitResult {
        while true {
            try Task.checkCancellation()
            var metadata = stat()
            let exists = lstat(archiveURL.path, &metadata) == 0
            if !exists && errno != ENOENT {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            if exists {
                switch await resolveConflict(PaneFileConflict(source: sourceReference, destination: .local(archiveURL))) {
                case .skip: return ArchiveCommitResult(created: false, skippedSymlinks: [])
                case .replace: try Task.checkCancellation()
                case .cancelRemaining: throw CancellationError()
                }
            }
            let stagingURL = archiveURL.deletingLastPathComponent()
                .appendingPathComponent(".wscommander-pack-\(UUID().uuidString).\(options.format.filenameExtension)")
            defer { try? FileManager.default.removeItem(at: stagingURL) }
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
                let creationResult = try await withTaskCancellationHandler {
                    try await writerTask.value
                } onCancel: {
                    writerTask.cancel()
                }
                try Task.checkCancellation()
                try verifyArchive(at: stagingURL, format: options.format)
                let flags = exists ? 0 : UInt32(RENAME_EXCL)
                let result = stagingURL.withUnsafeFileSystemRepresentation { sourcePath in
                    archiveURL.withUnsafeFileSystemRepresentation { destinationPath in
                        guard let sourcePath, let destinationPath else { return Int32(-1) }
                        return renamex_np(sourcePath, destinationPath, flags)
                    }
                }
                if result == 0 {
                    return ArchiveCommitResult(created: true, skippedSymlinks: creationResult.skippedSymlinks)
                }
                if errno == EEXIST { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            } catch ArchiveError.conflict {
                // A path created after the existence check is resolved on the next loop before retry.
            }
        }
    }

    private func verifyArchive(at url: URL, format: ArchiveFormat) throws {
        guard try ArchiveFormat.detect(at: url) == format else {
            throw ArchiveError.invalidArchive("created output does not match \(format.rawValue)")
        }
        switch format {
        case .zip: _ = try ZipArchive(url: url)
        case .tar: _ = try TarArchive(url: url)
        case .gzip, .xz, .bzip2: _ = try CompressedStreamArchiveReader(url: url, format: format)
        default: _ = try BsdtarArchiveReader(url: url, format: format)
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
            if let existing = try await fileSystem.list(path: path).first(where: { $0.name == stem }) {
                guard existing.isDirectory, !existing.isSymlink else {
                    throw RemoteFileSystemError.conflict(target)
                }
            } else {
                try await fileSystem.makeDirectory(path: target)
            }
            return .remote(profileID: profileID, path: target)
        case .archive:
            throw PaneOperationFailure.unsupported("Unpack destination cannot be an archive.")
        }
    }
    private struct ArchiveCommitResult {
        let created: Bool
        let skippedSymlinks: [String]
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

    private func archiveMutationEntries(at url: URL, format: ArchiveFormat) throws -> [ArchiveMutationEntry] {
        switch format {
        case .zip:
            return try ZipArchive(url: url).entries.map {
                ArchiveMutationEntry(path: $0.path, isDirectory: $0.isDirectory, isSymlink: $0.isSymlink)
            }
        case .tar:
            return try TarArchive(url: url).entries.map {
                ArchiveMutationEntry(path: $0.path, isDirectory: $0.isDirectory, isSymlink: $0.isSymlink)
            }
        case let format where format == .gzip || format == .xz || format == .bzip2:
            return try CompressedStreamArchiveReader(url: url, format: format).entries.map {
                ArchiveMutationEntry(path: $0.path, isDirectory: false, isSymlink: false)
            }
        default:
            return try BsdtarArchiveReader(url: url, format: format).entries.map {
                ArchiveMutationEntry(path: $0.path, isDirectory: $0.isDirectory, isSymlink: $0.isSymlink)
            }
        }
    }
    private func archiveMutationEntryMap(
        at url: URL,
        format: ArchiveFormat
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

    private func addToArchive(
        _ sourceURL: URL,
        archiveURL: URL,
        innerPath: String,
        conflict: @escaping ConflictResolver,
        progress: @escaping @Sendable (UInt64) -> Void
    ) async throws -> CopyResult {
        guard let format = try await ArchiveDirectoryCache().format(at: archiveURL), format.isModifiable else {
            throw PaneOperationFailure.unsupported("This archive format is read-only.")
        }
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
            case .skip:
                exclusions.insert(candidate.path)
            case .replace:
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
        let result = try await modifyArchive(archiveURL, format: format, plan: plan) { _, bytes, _ in
            progress(bytes)
        }
        return CopyResult(reference: .archive(archiveURL: archiveURL, path: destinationPath),
                          skipped: !result.skippedSymlinks.isEmpty)
    }

    private func modifyArchive(
        _ archiveURL: URL,
        format: ArchiveFormat,
        plan: ArchiveMutationPlan,
        progress: @escaping @Sendable (String, UInt64, UInt64) -> Void = { _, _, _ in }
    ) async throws -> ArchiveCreationResult {
        guard format.isModifiable else {
            throw PaneOperationFailure.unsupported("This archive format is read-only.")
        }
        let stagedURL = archiveURL.deletingLastPathComponent()
            .appendingPathComponent(".wscommander-modify-\(UUID().uuidString).\(format.filenameExtension)")
        defer { try? FileManager.default.removeItem(at: stagedURL) }
        let rewriteTask = Task.detached(priority: .userInitiated) {
            try ArchiveMutator.rewrite(archiveURL: archiveURL, format: format, at: stagedURL,
                                       plan: plan, progress: progress)
        }
        let result = try await withTaskCancellationHandler {
            try await rewriteTask.value
        } onCancel: {
            rewriteTask.cancel()
        }
        try Task.checkCancellation()
        try verifyArchive(at: stagedURL, format: format)
        let status = stagedURL.withUnsafeFileSystemRepresentation { sourcePath in
            archiveURL.withUnsafeFileSystemRepresentation { destinationPath in
                guard let sourcePath, let destinationPath else { return Int32(-1) }
                return renamex_np(sourcePath, destinationPath, 0)
            }
        }
        guard status == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return result
    }

    private struct CopyResult { let reference: PaneEntryReference; let skipped: Bool }
    private func configuredLocalOperations(_ settings: OperationSettings) -> any FileOperations {
        (local as? LocalFileOperations)?.withSettings(settings) ?? local
    }
    private func copy(
        _ source: PaneEntryReference,
        destination: PaneLocation,
        settings: OperationSettings,
        conflict: @escaping ConflictResolver,
        unpackOptions: ArchiveUnpackOptions = ArchiveUnpackOptions(),
        progress: @escaping @Sendable (UInt64) -> Void
    ) async throws -> CopyResult {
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
            try await extractArchive(archiveURL, path: path, to: staging, options: unpackOptions) { _, amount, _ in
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
            try await extractArchive(archiveURL, path: path, to: staging, options: unpackOptions) { _, amount, _ in
                progress(amount)
            }
            let targetPath = path.isEmpty ? remotePath : Self.join(remotePath, (path as NSString).lastPathComponent)
            let root = path.isEmpty ? staging : staging.appendingPathComponent(path)
            let policy: RemoteConflictPolicy = path.isEmpty ? .fail
                : try await remotePolicy(source, target: .remote(profileID: id, path: targetPath), callback: conflict)
            let uploaded = try await uploadTree(root, to: targetPath, profileID: id, policy: policy,
                                                settings: settings, createRoot: !path.isEmpty, progress: progress)
            return CopyResult(reference: .remote(profileID: id, path: targetPath), skipped: !uploaded)
        case (.local(let sourceURL), .archive(let archiveURL, let innerPath)):
            return try await addToArchive(
                sourceURL, archiveURL: archiveURL, innerPath: innerPath,
                conflict: conflict, progress: progress
            )
        case (.remote, .remote): throw PaneOperationFailure.unsupported("Remote-to-remote copy is unsupported")
        case (_, .archive): throw PaneOperationFailure.unsupported("Copying this source into an archive location is unsupported")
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
        case .archive(let archiveURL, let path):
            guard let format = try await ArchiveDirectoryCache().format(at: archiveURL), format.isModifiable else {
                throw PaneOperationFailure.unsupported("This archive format is read-only.")
            }
            guard try archiveMutationEntryMap(at: archiveURL, format: format)[path] != nil else {
                throw ArchiveError.invalidArchive("archive entry not found: \(path)")
            }
            var plan = ArchiveMutationPlan()
            plan.removals.insert(path)
            _ = try await modifyArchive(archiveURL, format: format, plan: plan)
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
        options: ArchiveUnpackOptions,
        progress: @escaping @Sendable (String, UInt64, UInt64) -> Void
    ) async throws {
        try ArchiveStagingDirectory.prepare(staging)
        let cache = ArchiveDirectoryCache()
        let format = try await cache.format(at: archiveURL)
        switch format {
        case .zip:
            let archive = try await cache.archive(at: archiveURL)
            let selected = selectArchiveEntries(
                archive.entries, path: path, mask: options.fileMask,
                entryPath: { $0.path }, isDirectory: { $0.isDirectory }
            )
            guard !selected.isEmpty else {
                throw ArchiveError.invalidArchive("archive entry not found: \(path)")
            }
            _ = try archive.extract(selected, to: staging, conflict: .fail, progress: progress)
        case .tar:
            let archive = try await cache.tarArchive(at: archiveURL)
            if archive.entries.contains(where: { $0.path.contains("\u{fffd}") }) {
                let reader = try await cache.bsdtarArchive(at: archiveURL, format: .tar)
                let selected = selectArchiveEntries(
                    reader.entries, path: path, mask: options.fileMask,
                    entryPath: { $0.path }, isDirectory: { $0.isDirectory }
                )
                guard !selected.isEmpty else {
                    throw TarArchiveError.invalidArchive("archive entry not found: \(path)")
                }
                let mask = options.fileMask.trimmingCharacters(in: .whitespacesAndNewlines)
                if path.isEmpty && (mask.isEmpty || mask == "*") {
                    _ = try reader.extract(nil, to: staging, conflict: .fail, progress: progress)
                } else {
                    _ = try reader.extract(selected, to: staging, conflict: .fail, progress: progress)
                }
            } else {
                let selected = selectArchiveEntries(
                    archive.entries, path: path, mask: options.fileMask,
                    entryPath: { $0.path }, isDirectory: { $0.isDirectory }
                )
                guard !selected.isEmpty else {
                    throw TarArchiveError.invalidArchive("archive entry not found: \(path)")
                }
                _ = try archive.extract(selected, to: staging, conflict: .fail, progress: progress)
            }
        case let format? where format == .gzip || format == .xz || format == .bzip2:
            let archive = try await cache.streamArchive(at: archiveURL, format: format)
            let selected = selectArchiveEntries(
                archive.entries, path: path, mask: options.fileMask,
                entryPath: { $0.path }, isDirectory: { _ in false }
            )
            guard !selected.isEmpty else {
                throw ProcessGroupRunnerError.failed("Compressed stream entry not found: \(path)")
            }
            _ = try archive.extract(selected, to: staging, conflict: .fail, progress: progress)
        case let format? where BsdtarArchiveReader.isProcessBacked(format):
            let archive = try await cache.bsdtarArchive(at: archiveURL, format: format)
            let selected = selectArchiveEntries(
                archive.entries, path: path, mask: options.fileMask,
                entryPath: { $0.path }, isDirectory: { $0.isDirectory }
            )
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

