import Foundation

/// Common archive-reader and rewrite interface used by listing, extraction, and mutations.
protocol ArchiveBackend: Sendable {
    var entries: [ArchiveBackendEntry] { get }
    var isWritable: Bool { get }
    func children(of path: String) -> [ArchiveBackendEntry]
    func extract(paths: [String]?, to destination: URL, conflict: ArchiveConflictPolicy,
                 progress: (@Sendable (String, UInt64, UInt64) -> Void)?) throws -> ArchiveExtractionResult
    func rewrite(archiveURL: URL, format: ArchiveFormat?, at stagedURL: URL, plan: ArchiveMutationPlan,
                 progress: (@Sendable (String, UInt64, UInt64) -> Void)?) throws -> ArchiveCreationResult
}

struct ArchiveBackendEntry: Sendable, Equatable {
    let path: String
    let size: UInt64
    let modificationDate: Date?
    let isDirectory: Bool
    let isSymlink: Bool
    let isEncrypted: Bool
    let isLatin1FallbackName: Bool
    init(path: String, size: UInt64, modificationDate: Date?, isDirectory: Bool,
         isSymlink: Bool, isEncrypted: Bool = false, isLatin1FallbackName: Bool = false) {
        self.path = path; self.size = size; self.modificationDate = modificationDate
        self.isDirectory = isDirectory; self.isSymlink = isSymlink; self.isEncrypted = isEncrypted
        self.isLatin1FallbackName = isLatin1FallbackName
    }
}

struct ZipArchiveBackend: ArchiveBackend {
    let archive: ZipArchive
    var entries: [ArchiveBackendEntry] { archive.entries.map { .init(path: $0.path, size: $0.uncompressedSize, modificationDate: $0.modificationDate, isDirectory: $0.isDirectory, isSymlink: $0.isSymlink, isEncrypted: $0.isEncrypted) } }
    var isWritable: Bool { true }
    func children(of path: String) -> [ArchiveBackendEntry] { archive.children(of: path).map { .init(path: $0.path, size: $0.uncompressedSize, modificationDate: $0.modificationDate, isDirectory: $0.isDirectory, isSymlink: $0.isSymlink, isEncrypted: $0.isEncrypted) } }
    func extract(paths: [String]?, to destination: URL, conflict: ArchiveConflictPolicy, progress: (@Sendable (String, UInt64, UInt64) -> Void)?) throws -> ArchiveExtractionResult {
        let selected = paths.map { requested in archive.entries.filter { requested.contains($0.path) } }
        return try archive.extract(selected, to: destination, conflict: conflict, progress: progress)
    }
    func rewrite(archiveURL: URL, format: ArchiveFormat?, at stagedURL: URL, plan: ArchiveMutationPlan,
                 progress: (@Sendable (String, UInt64, UInt64) -> Void)?) throws -> ArchiveCreationResult {
        try ArchiveMutator.rewrite(archiveURL: archiveURL, format: format ?? .zip, at: stagedURL, plan: plan, progress: progress)
    }
}

struct TarArchiveBackend: ArchiveBackend {
    let archive: TarArchive
    var entries: [ArchiveBackendEntry] { archive.entries.map { .init(path: $0.path, size: $0.size, modificationDate: $0.modificationDate, isDirectory: $0.isDirectory, isSymlink: $0.isSymlink) } }
    var isWritable: Bool { true }
    func children(of path: String) -> [ArchiveBackendEntry] { archive.children(of: path).map { .init(path: $0.path, size: $0.size, modificationDate: $0.modificationDate, isDirectory: $0.isDirectory, isSymlink: $0.isSymlink) } }
    func extract(paths: [String]?, to destination: URL, conflict: ArchiveConflictPolicy, progress: (@Sendable (String, UInt64, UInt64) -> Void)?) throws -> ArchiveExtractionResult {
        let selected = paths.map { requested in archive.entries.filter { requested.contains($0.path) } }
        return try archive.extract(selected, to: destination, conflict: conflict, progress: progress)
    }
    func rewrite(archiveURL: URL, format: ArchiveFormat?, at stagedURL: URL, plan: ArchiveMutationPlan,
                 progress: (@Sendable (String, UInt64, UInt64) -> Void)?) throws -> ArchiveCreationResult {
        try ArchiveMutator.rewrite(archiveURL: archiveURL, format: format ?? .tar, at: stagedURL, plan: plan, progress: progress)
    }
}

struct BsdtarArchiveBackend: ArchiveBackend {
    let archive: BsdtarArchiveReader
    var entries: [ArchiveBackendEntry] { archive.entries.map { .init(path: $0.path, size: $0.size, modificationDate: $0.modificationDate, isDirectory: $0.isDirectory, isSymlink: $0.isSymlink, isEncrypted: $0.isEncrypted, isLatin1FallbackName: $0.isLatin1FallbackName) } }
    var isWritable: Bool { archive.format.isModifiable }
    func children(of path: String) -> [ArchiveBackendEntry] { archive.children(of: path).map { .init(path: $0.path, size: $0.size, modificationDate: $0.modificationDate, isDirectory: $0.isDirectory, isSymlink: $0.isSymlink, isEncrypted: $0.isEncrypted, isLatin1FallbackName: $0.isLatin1FallbackName) } }
    func extract(paths: [String]?, to destination: URL, conflict: ArchiveConflictPolicy, progress: (@Sendable (String, UInt64, UInt64) -> Void)?) throws -> ArchiveExtractionResult {
        let selected = paths.map { requested in archive.entries.filter { requested.contains($0.path) } }
        return try archive.extract(selected, to: destination, conflict: conflict, progress: progress)
    }
    func rewrite(archiveURL: URL, format: ArchiveFormat?, at stagedURL: URL, plan: ArchiveMutationPlan,
                 progress: (@Sendable (String, UInt64, UInt64) -> Void)?) throws -> ArchiveCreationResult {
        let archiveFormat = format ?? archive.format
        guard archiveFormat.isModifiable else { throw ExternalArchiveError.readOnly(archiveURL.lastPathComponent) }
        return try ArchiveMutator.rewrite(archiveURL: archiveURL, format: archiveFormat, at: stagedURL,
                                          plan: plan, progress: progress)
    }
}
