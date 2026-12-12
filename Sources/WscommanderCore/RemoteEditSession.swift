import CryptoKit
import Darwin
import Foundation
import os

/// Edit identity includes the listing's connection and exact wire name. Swift String equality
/// alone collapses canonically equivalent names that may be distinct on a server.
public struct RemoteEditSession: Sendable {
    public struct Version: Equatable, Sendable {
        let entry: RemoteEntry
        let hash: SHA256.Digest
    }

    public let fileURL: URL
    public let version: Version
    public let requiresLocalSave: Bool
    let folder: StagedEntry.Folder
    private let workingCopy: OSAllocatedUnfairLock<TextFileSnapshot>
    let profileID: String
    let generation: UUID
    let path: String
    var parent: String { (path as NSString).deletingLastPathComponent }

    public func matches(_ entry: PaneEntry) -> Bool {
        guard case .remote(let id, let name) = entry.reference else { return false }
        return profileID == id && generation == entry.remoteSessionGeneration && path.utf8.elementsEqual(name.utf8)
    }

    public static func open(_ item: PaneEntry, in location: PaneLocation, provider: RemotePaneLocationProvider,
                            root: URL = FileManager.default.temporaryDirectory) async throws -> Self {
        guard case .remote(let id, let path) = item.reference, case .remote(let profileID, let parent) = location,
              id == profileID, let generation = item.remoteSessionGeneration, item.kind == .file,
              !item.name.isEmpty, item.name != ".", item.name != "..", !item.name.contains("/"),
              !item.name.utf8.contains(0), !item.name.contains("\r"), !item.name.contains("\n"),
              path.utf8.elementsEqual(RemotePaneLocationProvider.normalize(parent + "/" + item.name).utf8)
        else { throw RemoteFileSystemError.permissionDenied(item.name) }
        guard let connection = await provider.sessions.connectedProfile(profileID: id), connection.generationID == generation
        else { throw InteractiveRenameError.sourceChanged }
        let fs = try await provider.sessions.connectedSession(profileID: id, expectedGeneration: generation)
        let entry = try await metadata(fs, path: path)
        guard entry.size == item.size, entry.modified == item.modifiedAt else { throw RemoteFileSystemError.conflict(path) }
        let folder = try StagedEntry.createFolder(at: root.appendingPathComponent("ws-edit-\(UUID())", isDirectory: true))
        let file = folder.url.appendingPathComponent(item.name)
        do {
            let version = try await download(fs, path: path, entry: entry, to: file, in: folder)
            guard let snapshot = TextFileSnapshot.current(at: file), folder.owns(file) else {
                throw RemoteFileSystemError.conflict(file.path)
            }
            // Only SFTP implements the editor's approved-version and recovery checks.
            return Self(fileURL: file, version: version, requiresLocalSave: connection.profile.protocolKind != .sftp,
                        folder: folder, workingCopy: .init(initialState: snapshot),
                        profileID: id, generation: generation, path: path)
        } catch {
            if let kept = folder.remove() { throw RemoteFileSystemError.io(kept) }
            throw error
        }
    }

    static func metadata(_ fs: any RemoteFileSystem, path: String) async throws -> RemoteEntry {
        let name = (path as NSString).lastPathComponent
        let entries = try await fs.list(path: (path as NSString).deletingLastPathComponent)
            .filter { $0.name.utf8.elementsEqual(name.utf8) }
        guard entries.count == 1, let entry = entries.first, !entry.isSymlink, !entry.isDirectory else {
            throw RemoteFileSystemError.conflict(path)
        }
        if let size = entry.size, size > TextDocumentCodec.maximumEditableFileSize {
            throw TextDocumentError.tooLarge(size: size, limit: TextDocumentCodec.maximumEditableFileSize)
        }
        return entry
    }

    static func download(_ fs: any RemoteFileSystem, path: String, entry: RemoteEntry, to file: URL,
                         in folder: StagedEntry.Folder) async throws -> Version {
        guard StagedEntry.identity(at: folder.url) == folder.created else { throw RemoteFileSystemError.conflict(file.path) }
        let result = try await folder.recording { try await fs.download(from: path, to: file, conflict: .fail, progress: { _ in }) }
        // Injected providers may not record their outputs through StagedEntry.
        if folder.contents.isEmpty { folder.adopt([.init(path: file.lastPathComponent, kind: .file, size: entry.size)]) }
        let identity = StagedEntry.identity(at: file)
        guard folder.contents.contains(identity) else { throw RemoteFileSystemError.conflict(file.path) }
        let handle = try StagedEntry.openCreated(file, identity)
        defer { try? handle.close() }
        var info = stat()
        guard result == .completed, fstat(handle.fileDescriptor, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_uid == geteuid(),
              fchmod(handle.fileDescriptor, 0o600) == 0 else { throw RemoteFileSystemError.conflict(file.path) }
        let data = try handle.read(upToCount: Int(TextDocumentCodec.maximumEditableFileSize) + 1) ?? Data()
        guard data.count <= TextDocumentCodec.maximumEditableFileSize, data.count == info.st_size,
              entry.size == nil || entry.size == UInt64(data.count),
              try await metadata(fs, path: path) == entry else { throw RemoteFileSystemError.conflict(path) }
        try Task.checkCancellation()
        return Version(entry: entry, hash: SHA256.hash(data: data))
    }

    public static func validateEncodedSize(_ data: Data) throws {
        let limit = TextDocumentCodec.maximumEditableFileSize
        guard data.count <= limit else { throw TextDocumentError.tooLarge(size: UInt64(data.count), limit: limit) }
    }

    /// Reject replacement, linking or redirection of a staged editor file. A user can still
    /// save their text to another location without handing that location to the upload.
    public func validateWorkingCopy() throws {
        var info = stat()
        guard StagedEntry.identity(at: folder.url) == folder.created,
              lstat(fileURL.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1, workingCopy.withLock({ $0 }) == TextFileSnapshot(info)
        else { throw RemoteFileSystemError.permissionDenied(fileURL.path) }
    }

    /// The editor writes atomically, so a save owns a new inode. Never adopt a later occupant.
    public func recordSave(_ snapshot: TextFileSnapshot) throws {
        var info = stat()
        guard StagedEntry.identity(at: folder.url) == folder.created,
              lstat(fileURL.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1, TextFileSnapshot(info) == snapshot else {
            throw RemoteFileSystemError.conflict(fileURL.path)
        }
        folder.contents.record(StagedEntry.Identity(info))
        workingCopy.withLock { $0 = snapshot }
    }

    public func cleanup() -> String? {
        if StagedEntry.identity(at: fileURL) != nil, (try? validateWorkingCopy()) == nil {
            return StagedEntry.kept(at: fileURL.path)
        }
        return folder.remove()
    }

    /// Only the editor's saved bytes are eligible for recovery, never a later occupant of its path.
    public func recover(_ data: Data, in root: URL) throws -> URL {
        let recovery = try StagedEntry.createFolder(at: root.appendingPathComponent("Remote Edit \(UUID())", isDirectory: true))
        let url = recovery.url.appendingPathComponent(fileURL.lastPathComponent)
        do {
            let identity = try Self.write(data, to: url, in: recovery)
            try Self.verifyRecovery(data, at: url, identity: identity, in: recovery)
            return url
        } catch {
            _ = recovery.remove()
            throw error
        }
    }

    /// A failed recovery write may leave the working copy as the only usable copy.
    /// Do not advertise a path merely because a file is still there.
    public func recoverOrKeepWorkingCopy(_ data: Data, in root: URL) throws -> URL {
        do { return try recover(data, in: root) }
        catch {
            try validateWorkingCopy()
            guard let identity = StagedEntry.identity(at: fileURL), folder.contents.contains(identity)
            else { throw RemoteFileSystemError.conflict(fileURL.path) }
            try Self.verifyRecovery(data, at: fileURL, identity: identity, in: folder)
            try validateWorkingCopy()
            return fileURL
        }
    }

    private static func verifyRecovery(_ data: Data, at url: URL, identity: StagedEntry.Identity,
                                       in folder: StagedEntry.Folder) throws {
        let handle = try StagedEntry.openCreated(url, identity)
        defer { try? handle.close() }
        func verifyIdentity() throws -> TextFileSnapshot {
            var info = stat(), directory = stat()
            guard lstat(folder.url.path, &directory) == 0, StagedEntry.Identity(directory) == folder.created,
                  directory.st_mode & S_IFMT == S_IFDIR, directory.st_mode & 0o077 == 0, directory.st_uid == geteuid(),
                  fstat(handle.fileDescriptor, &info) == 0, info.st_uid == geteuid(), info.st_nlink == 1,
                  info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 == 0, info.st_size == data.count,
                  StagedEntry.identity(at: url) == identity else { throw RemoteFileSystemError.conflict(url.path) }
            return TextFileSnapshot(info)
        }
        let snapshot = try verifyIdentity()
        guard (try handle.read(upToCount: data.count + 1) ?? Data()) == data,
              try verifyIdentity() == snapshot else { throw RemoteFileSystemError.conflict(url.path) }
    }

    @discardableResult
    static func write(_ data: Data, to url: URL, in folder: StagedEntry.Folder) throws -> StagedEntry.Identity {
        let created = try folder.createFile(at: url)
        let handle = FileHandle(fileDescriptor: created.descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.synchronize()
        try handle.close()
        return created.identity
    }
}

/// A single queued save. A conflict returns the version the user may approve. An approved
/// retry runs the entire check again after queue admission, so it cannot approve a later edit.
public final class RemoteEditUpload: Sendable {
    public enum Result: Sendable {
        case uploaded(RemoteEditSession.Version)
        /// The readback matched, but no server digest bound those bytes to the name.
        case unconfirmed(RemoteEditSession.Version)
        case conflict(RemoteEditSession.Version)
    }
    private let session: RemoteEditSession
    private let expected: RemoteEditSession.Version
    private let bytes: OSAllocatedUnfairLock<Data?>
    private let outcome = OSAllocatedUnfairLock<Result?>(initialState: nil)
    public var result: Result? { outcome.withLock { $0 } }

    public init(session: RemoteEditSession, expected: RemoteEditSession.Version, bytes: Data) {
        self.session = session
        self.expected = expected
        self.bytes = .init(initialState: bytes)
    }

    public var operation: PaneOperation {
        var operation = PaneOperation.copy([.local(session.fileURL)], to: .remote(profileID: session.profileID, path: session.parent))
        operation.remoteEdit = self
        return operation
    }

    /// During an edit the protocol clients compare the old bytes again inside their serialized
    /// upload, after sending the new file and before replacing or setting aside the old one.
    @TaskLocal static var replacing: URL?
    @TaskLocal static var active: RemoteEditUpload?
    var approvedEntry: RemoteEntry { expected.entry }

    private let recovery = OSAllocatedUnfairLock<(backup: String?, candidate: String?, readBackOnly: Bool)>(initialState: (nil, nil, false))
    public var retainedBackup: String? { recovery.withLock { $0.backup } }
    /// A failed rename or an unverified occupant. Never describe this as a known copy.
    public var backupToCheck: String? { recovery.withLock { $0.candidate } }
    public var needsLocalRecovery: Bool { recovery.withLock { $0.readBackOnly || $0.backup != nil || $0.candidate != nil } }
    func checkBackup(at path: String) { recovery.withLock { $0.candidate = path } }
    func retainBackup(at path: String) { recovery.withLock { $0.backup = path } }

    func perform(_ operation: PaneOperation, provider: RemotePaneLocationProvider,
                 progress: @escaping @Sendable (FileOperationProgress) -> Void) async -> PaneOperationReport {
        let destination = PaneEntryReference.remote(profileID: session.profileID, path: session.path)
        func report(_ value: PaneOperationOutcome) -> PaneOperationReport {
            .init(items: [.init(source: operation.sources.first, destination: destination, outcome: value)],
                  wasCancelled: value == .cancelled)
        }
        do {
            try Task.checkCancellation()
            guard OperationAuthority.current == nil, let bytes = bytes.withLock({ value in
                defer { value = nil }
                return value
            }) else { throw CancellationError() }
            try RemoteEditSession.validateEncodedSize(bytes)
            guard !session.requiresLocalSave else { throw RemoteFileSystemError.permissionDenied(session.path) }
            let fs = try await provider.sessions.connectedSession(profileID: session.profileID, expectedGeneration: session.generation)
            guard await fs.canReplaceUploadedFile() else { throw RemoteFileSystemError.replacementUnsupported(session.path) }
            let entry = try await RemoteEditSession.metadata(fs, path: session.path)
            let work = try StagedEntry.createFolder(at: session.folder.url.deletingLastPathComponent()
                .appendingPathComponent("ws-save-\(UUID())", isDirectory: true))
            defer { _ = work.remove() }
            let before = work.url.appendingPathComponent("before")
            let current = try await RemoteEditSession.download(fs, path: session.path, entry: entry, to: before, in: work)
            let hash = SHA256.hash(data: bytes)
            var publishedBytes = before
            if hash != current.hash {
                guard current == expected else {
                    outcome.withLock { $0 = .conflict(current) }
                    return report(.skipped)
                }
                let saved = work.url.appendingPathComponent("saved")
                try RemoteEditSession.write(bytes, to: saved, in: work)
                try Task.checkCancellation()
                publishedBytes = saved
                let result = try await Self.$active.withValue(self) {
                    try await Self.$replacing.withValue(before) {
                        try await StagedEntry.$delivering.withValue(work) {
                            try await fs.upload(from: saved, to: session.path, conflict: .replace) { update in
                                progress(.init(completedItems: 0, totalItems: 1, currentPath: update.path,
                                               bytesCopied: Int64(clamping: update.bytesTransferred), totalBytes: Int64(bytes.count)))
                            }
                        }
                    }
                }
                guard result == .completed, try await fs.content(of: session.path, equals: saved) else {
                    throw RemoteFileSystemError.conflict(session.path)
                }
            }
            let final = try await RemoteEditSession.metadata(fs, path: session.path)
            guard final.permissions == entry.permissions, final.size == nil || final.size == UInt64(bytes.count) else {
                throw RemoteFileSystemError.conflict(session.path)
            }
            // The previous READ could have finished on an unlinked file. Resolve the
            // name independently after the listing, including when a retry was a no-op.
            let matches: Bool
            if let digest = try await fs.contentDigest(of: session.path) {
                matches = try digest.matches(publishedBytes)
            } else {
                recovery.withLock { $0.readBackOnly = true }
                matches = try await fs.content(of: session.path, equals: publishedBytes)
            }
            guard matches, try await RemoteEditSession.metadata(fs, path: session.path) == final else {
                throw RemoteFileSystemError.conflict(session.path)
            }
            try Task.checkCancellation()
            let version = RemoteEditSession.Version(entry: final, hash: hash)
            if needsLocalRecovery {
                outcome.withLock { $0 = .unconfirmed(version) }
                return report(.uploadUnconfirmed)
            }
            outcome.withLock { $0 = .uploaded(version) }
            return report(.completed)
        } catch is CancellationError {
            return report(.cancelled)
        } catch {
            return report(.failed(error.localizedDescription))
        }
    }
}
