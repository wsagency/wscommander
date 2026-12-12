import Darwin
import Foundation

/// Scoped to the provider upload. A server lookup or staged comparison can take
/// long enough for the user to edit the original, even after it was opened.
struct RemoteSyncUpload: Sendable {
    @TaskLocal static var current: RemoteSyncUpload?
    let source: URL
    let sourceStamp: SyncStamp
    let snapshot: URL
    let snapshotStamp: SyncStamp

    func validate() throws {
        try Task.checkCancellation()
        guard try SyncStamp.read(source, requireSingleLink: true) == sourceStamp,
              try SyncStamp.read(snapshot, requireSingleLink: true) == snapshotStamp else { throw RemoteSyncError.changed }
    }

    /// Copy only a regular file's data. Do not follow a substituted link, recurse
    /// into a substituted directory, or inherit flags that could prevent cleanup.
    static func snapshot(_ source: URL, stamp: SyncStamp, in workshop: StagedEntry.Workshop) throws {
        let input = open(source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard input >= 0 else { throw CorePOSIXError(code: errno, path: source.path) }
        defer { close(input) }
        var info = stat()
        guard fstat(input, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_dev == stamp.identity.device, info.st_ino == stamp.identity.inode, info.st_size == stamp.size
        else { throw RemoteSyncError.changed }
        let output = try workshop.work.createFile(at: workshop.output).descriptor
        defer { close(output) }
        guard fcopyfile(input, output, nil, copyfile_flags_t(COPYFILE_DATA)) == 0 else {
            throw CorePOSIXError(code: errno, path: workshop.output.path)
        }
    }
}

/// A queue item retains its preview, not a connection. Dequeue and every subsequent
/// operation must use the exact session that supplied the review.
struct RemoteSyncSelection: Sendable {
    let plan: RemoteSyncPreview
    let items: [RemoteSyncRow]
    let validationFailure: String
    let publicationWarning: String
    private var profile: RemoteSyncProfile { plan.profile }
    private var uploading: Bool { profile.direction == .upload }

    var roots: [PaneLocation] {
        let local = PaneLocation.local(profile.local)
        let remote = PaneLocation.remote(profileID: profile.profileID, path: profile.remotePath)
        return uploading ? [local, remote] : [remote, local]
    }

    func references(_ row: RemoteSyncRow) -> (source: PaneEntryReference, destination: PaneEntryReference) {
        let local = PaneEntryReference.local(profile.local.appendingPathComponent(row.path))
        let remote = PaneEntryReference.remote(profileID: profile.profileID, path: profile.remote(row.path))
        return uploading ? (local, remote) : (remote, local)
    }

    func perform(using provider: RemotePaneLocationProvider, beforeItem: PaneFileOperations.TransferCheckpoint?,
                 progress: @escaping @Sendable (FileOperationProgress) -> Void) async -> PaneOperationReport {
        var results: [PaneOperationItemResult] = []
        var folders = plan.folders
        var bytes: Int64 = 0
        var publishedUpload = false
        do {
            guard OperationAuthority.current == nil else { throw RemoteSyncError.invalidProfile }
            try profile.validate()
            try profile.validateStorage(plan.store)
            let lock = try plan.store.acquireLock()
            defer { close(lock) }
            let fs = try await provider.syncSession(profile.profileID, generation: plan.generation)
            for (index, row) in items.enumerated() {
                _ = try await beforeItem?()
                try Task.checkCancellation()
                let base = bytes
                let update: @Sendable (RemoteTransferProgress) -> Void = { event in
                    progress(.init(completedItems: index, totalItems: items.count, currentPath: row.path,
                                   bytesCopied: base + min(.max - base, Int64(clamping: event.bytesTransferred)),
                                   completedBytes: base))
                }
                let local = profile.local.appendingPathComponent(row.path)
                let remote = profile.remote(row.path)
                try await validate(row, folders: folders, fs: fs)
                if row.action == .createFolder {
                    if uploading {
                        try await fs.makeDirectory(path: remote)
                    } else {
                        guard mkdir(local.path, 0o700) == 0, let stamp = try SyncStamp.read(local),
                              stamp.identity.directory else { throw RemoteSyncError.changed }
                        folders[row.path] = stamp.identity
                    }
                } else if uploading {
                    try await upload(row, local: local, remote: remote, fs: fs, update: update, published: &publishedUpload)
                    publishedUpload = false
                } else {
                    try await download(row, folders: folders, fs: fs, update: update)
                }
                let pair = references(row)
                results.append(.init(source: pair.source, destination: pair.destination, outcome: .completed))
                bytes += min(.max - bytes, (uploading ? row.localBytes : row.remoteBytes) ?? 0)
                progress(.init(completedItems: results.count, totalItems: items.count, currentPath: row.path,
                               bytesCopied: bytes, completedBytes: bytes))
            }
        } catch {
            let cancelled = error is CancellationError || Task.isCancelled
            for (index, row) in items.dropFirst(results.count).enumerated() {
                let pair = references(row)
                let outcome: PaneOperationOutcome
                // A successful rename is a committed copy even if the final comparison
                // or scratch cleanup stops. Preserve the paths and stop the remaining batch.
                if publishedUpload && index == 0 {
                    let remote = profile.remote(row.path)
                    var lines = [publicationWarning, remote]
                    if let previous = row.previousName {
                        lines.append(StagingName.sibling(ofRemotePath: remote, named: previous))
                    }
                    if !(error is CancellationError || error is RemoteSyncError || error is SyncFailure) {
                        lines.append(error.localizedDescription)
                    }
                    results.append(.init(source: pair.source, destination: pair.destination,
                                         outcome: .copied(lines.joined(separator: "\n"))))
                    bytes += min(.max - bytes, row.localBytes ?? 0)
                    progress(.init(completedItems: results.count, totalItems: items.count, currentPath: row.path,
                                   bytesCopied: bytes, completedBytes: bytes))
                    continue
                }
                // A cancelled transfer may also have left a recovery file. Keep its
                // exact name in the first failure, alongside the report's cancellation.
                if error is CancellationError || (cancelled && index > 0) { outcome = .cancelled }
                else if index > 0 { outcome = .skipped }
                else if error as? RemoteSyncError == .disconnected {
                    outcome = .failed(RemotePaneSessionRegistry.disconnectedError.localizedDescription)
                } else if error is RemoteSyncError || error is SyncFailure {
                    outcome = .failed(validationFailure)
                } else { outcome = .failed(error.localizedDescription) }
                results.append(.init(source: pair.source, destination: pair.destination, outcome: outcome))
            }
            var report = PaneOperationReport(items: results, wasCancelled: cancelled)
            report.hasUnverifiedSyncUpload = publishedUpload
            return report
        }
        return .init(items: results, wasCancelled: false)
    }

    private func upload(_ row: RemoteSyncRow, local: URL, remote: String, fs: any RemoteSyncListing,
                        update: @escaping @Sendable (RemoteTransferProgress) -> Void, published: inout Bool) async throws {
        guard let source = row.local, let fingerprint = row.sourceFingerprint else { throw RemoteSyncError.changed }
        try await withSyncScratch { workshop in
            let snapshot = workshop.output
            try RemoteSyncUpload.snapshot(local, stamp: source, in: workshop)
            try workshop.work.require(snapshot)
            guard let stamp = try SyncStamp.read(snapshot, requireSingleLink: true), !stamp.identity.directory,
                  stamp.size == source.size, try FileChecksums.digest(snapshot, algorithm: .blake3) == fingerprint
            else { throw RemoteSyncError.changed }
            let review = RemoteSyncUpload(source: local, sourceStamp: source, snapshot: snapshot, snapshotStamp: stamp)
            try review.validate()
            try await StagedEntry.$delivering.withValue(workshop.work) {
                try await RemoteSyncUpload.$current.withValue(review) {
                    if let previous = row.previousName, let entry = row.remote, let digest = row.digest {
                        let backup = StagingName.sibling(ofRemotePath: remote, named: previous)
                        try await fs.replaceForSync(.init(source: snapshot, stamp: stamp, target: remote, previous: entry,
                                                          digest: digest, backup: backup), progress: update)
                    } else {
                        guard row.action == .add,
                              try await fs.upload(from: snapshot, to: remote, conflict: .fail, progress: update) == .completed
                        else { throw RemoteSyncError.changed }
                    }
                }
            }
            published = true
            guard try await fs.content(of: remote, equals: snapshot) else { throw RemoteSyncError.changed }
            try review.validate()
        }
    }

    private func validate(_ row: RemoteSyncRow, folders: [String: SyncIdentity], fs: any RemoteSyncListing) async throws {
        let remote = profile.remote(row.path)
        let parent = (remote as NSString).deletingLastPathComponent
        try await RemoteSyncDirectory.validateRoot(parent, fs: fs)
        let name = (row.path as NSString).lastPathComponent
        let listing = try RemoteSyncDirectory(local: [name], remote: await fs.syncListing(path: parent))
        guard listing.remote[name] == row.remote else { throw RemoteSyncError.changed }
        if let digest = row.digest, try await fs.contentDigest(of: remote) != digest { throw RemoteSyncError.changed }
        try Task.checkCancellation()
        var path = ""
        var folder = profile.local
        guard try SyncStamp.read(folder)?.identity == folders[""] else { throw RemoteSyncError.changed }
        for part in row.path.split(separator: "/").dropLast() {
            path = path.isEmpty ? String(part) : path + "/" + part
            folder.appendPathComponent(String(part), isDirectory: true)
            guard let expected = folders[path], try SyncStamp.read(folder)?.identity == expected else {
                throw RemoteSyncError.changed
            }
        }
        guard try SyncStamp.read(folder.appendingPathComponent(name), requireSingleLink: true) == row.local
        else { throw RemoteSyncError.changed }
    }

    /// Download into the existing transfer workshop, compare the bytes before publication
    /// and re-check the entire reviewed pair. A swap leaves the original at the displayed
    /// sibling name. A filesystem without atomic swaps refuses the replacement.
    private func download(_ row: RemoteSyncRow, folders: [String: SyncIdentity], fs: any RemoteSyncListing,
                          update: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws {
        let target = profile.local.appendingPathComponent(row.path)
        let remote = profile.remote(row.path)
        let name = row.previousName ?? ".wsc-sync-" + UUID().uuidString
        let staged = target.deletingLastPathComponent().appendingPathComponent(name)
        let workshop = try StagedEntry.Workshop(for: staged)
        do {
            guard try await workshop.producing({
                try await fs.download(from: remote, to: workshop.output, conflict: .fail, progress: update)
            }) == .completed, let stamp = try SyncStamp.read(workshop.output, requireSingleLink: true),
                  !stamp.identity.directory, stamp.size == row.remoteBytes else { throw RemoteSyncError.changed }
            if let digest = row.digest {
                guard try digest.matches(workshop.output) else { throw RemoteSyncError.changed }
            } else {
                guard let fingerprint = row.sourceFingerprint,
                      try FileChecksums.digest(workshop.output, algorithm: .blake3) == fingerprint,
                      try await fs.content(of: remote, equals: workshop.output) else { throw RemoteSyncError.changed }
            }
            try await validate(row, folders: folders, fs: fs)
            guard try SyncStamp.read(workshop.output, requireSingleLink: true) == stamp else { throw RemoteSyncError.changed }
        } catch { throw workshop.abandon(after: error) }
        let created = try workshop.deliver()
        do {
            try Task.checkCancellation()
            guard StagedEntry.identity(at: staged) == created,
                  try SyncStamp.read(target, requireSingleLink: true) == row.local else { throw RemoteSyncError.changed }
            let flags = row.action == .replace ? RENAME_SWAP : RENAME_EXCL
            guard renamex_np(staged.path, target.path, UInt32(flags)) == 0 else {
                throw CorePOSIXError(code: errno, path: target.path)
            }
        } catch { throw LocalFileOperations.discarding(staged, created: created, after: error) }
    }
}
