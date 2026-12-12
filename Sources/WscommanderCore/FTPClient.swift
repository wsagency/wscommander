import Darwin
import Foundation

/// A serialized FTP or FTPS client backed by URLSessionStreamTask.
public actor FTPClient: RemoteFileSystem, RemoteSyncListing {
    private let profile: RemoteConnectionProfile
    private let credentials: any RemoteCredentialStore
    private let session: URLSession
    private let remoteSettings: RemoteSettings
    private var controlTask: URLSessionStreamTask?
    private var controlBuffer = Data()
    private var supportsUTF8 = false
    /// The lines of the server's FEAT reply, in upper case.
    private var features: [String] = []
    private var protectsData = false
    private var activeDataTask: URLSessionStreamTask?
    private var operationInProgress = false
    private var operationWaiters: [CheckedContinuation<Void, Never>] = []

    public init(
        profile: RemoteConnectionProfile,
        credentials: any RemoteCredentialStore = KeychainRemoteCredentialStore(),
        remoteSettings: RemoteSettings = .init()
    ) {
        self.profile = profile
        self.credentials = credentials
        self.remoteSettings = remoteSettings
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = remoteSettings.connectTimeout
        configuration.timeoutIntervalForResource = max(remoteSettings.connectTimeout,
                                                       max(remoteSettings.readTimeout, remoteSettings.writeTimeout))
        self.session = URLSession(configuration: configuration)
    }

    /// Lists immediate remote directory entries using MLSD or a LIST fallback.
    public func list(path: String) async throws -> [RemoteEntry] {
        try await acquireDirectoryOperation()
        defer { releaseOperation() }
        try Task.checkCancellation()
        try await ensureConnected()
        let directory = path.isEmpty ? profile.initialPath : Self.resolve(path, relativeTo: profile.initialPath)
        let safePath = try Self.safeArgument(directory)
        do {
            let text = String(decoding: try await receiveData(command: "MLSD \(safePath)"), as: UTF8.self)
            let listing = FTPListingParser.parseMLSDListing(text)
            // A server that answers MLSD with `ls -l` records still gets its folder shown.
            if listing.entries.isEmpty, listing.unparsedLineCount > 0 { return FTPListingParser.parseLIST(text) }
            return listing.entries
        } catch let error as FTPReplyError where [500, 501, 502, 504].contains(error.code) {
            do {
                let bytes = try await receiveData(command: "LIST \(safePath)")
                return FTPListingParser.parseLIST(String(decoding: bytes, as: UTF8.self))
            } catch {
                throw Self.normalized(error, path: directory)
            }
        } catch {
            throw Self.normalized(error, path: directory)
        }
    }

    func replaceForSync(_ replacement: RemoteSyncReplacement,
                        progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws {
        throw RemoteFileSystemError.replacementUnsupported(replacement.target)
    }

    /// LIST is suitable for display only. A partial reply cannot establish a sync plan.
    func syncListing(path: String) async throws -> [RemoteEntry] {
        try await acquireDirectoryOperation()
        defer { releaseOperation() }
        try Task.checkCancellation()
        try await ensureConnected()
        let bytes = try await receiveData(command: "MLSD " + Self.safeArgument(path))
        return try FTPListingParser.syncListing(bytes)
    }

    /// Downloads a file to a local URL without overwriting unless requested.
    public func download(
        from remotePath: String,
        to localURL: URL,
        conflict: RemoteConflictPolicy = .fail,
        progress: @escaping @Sendable (RemoteTransferProgress) -> Void = { _ in }
    ) async throws -> RemoteTransferOutcome {
        await acquireOperation()
        defer { releaseOperation() }
        try Task.checkCancellation()
        try await ensureConnected()
        let resolvedPath = Self.resolve(remotePath, relativeTo: profile.initialPath)
        let safePath = try Self.safeArgument(resolvedPath)
        let expectedSize: UInt64?
        do {
            try await setBinaryType()
            expectedSize = try await remoteSize(of: safePath)
        } catch {
            throw Self.normalized(error, path: remotePath)
        }
        let destination = localURL.standardizedFileURL
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        // With `.replace`, the file that has the name now is the one this download may replace.
        let existing = try RemoteDownload.existingFile(at: destination)
        if existing != nil {
            switch conflict {
            case .skip:
                return .skipped
            case .fail:
                throw RemoteFileSystemError.conflict(destination.path)
            case .replace:
                break
            }
        }

        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".wscommander-download-\(UUID().uuidString)")
        var descriptor = open(staging.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else {
            throw RemoteFileSystemError.io(String(cString: strerror(errno)))
        }
        // The staged file as it was created: only that file is published or removed under its name.
        let created = StagedEntry.identity(of: descriptor)
        StagedEntry.created(created)
        var complete = false
        defer {
            if descriptor >= 0 { _ = close(descriptor) }
            if !complete { _ = StagedEntry.remove(staging, created: created) }
        }

        var dataTask: URLSessionStreamTask?
        var received: UInt64 = 0
        do {
            try Task.checkCancellation()
            let transferTask = try await beginDataTransfer(command: "RETR \(safePath)", binaryTypeSet: true)
            dataTask = transferTask
            while true {
                try Task.checkCancellation()
                let chunk = try await readStream(transferTask)
                if !chunk.data.isEmpty {
                    try Self.writeAll(descriptor, bytes: chunk.data)
                    received += UInt64(chunk.data.count)
                    progress(RemoteTransferProgress(
                        path: remotePath,
                        bytesTransferred: received,
                        totalBytes: expectedSize
                    ))
                }
                if chunk.atEOF {
                    break
                }
            }
            try await finishDataTransfer(transferTask)
            if let expectedSize, received != expectedSize {
                throw RemoteFileSystemError.io("FTP download size did not match the reported remote size.")
            }
            guard fsync(descriptor) == 0 else {
                throw RemoteFileSystemError.io(String(cString: strerror(errno)))
            }
            guard close(descriptor) == 0 else {
                descriptor = -1
                throw RemoteFileSystemError.io(String(cString: strerror(errno)))
            }
            descriptor = -1
            complete = true
            try RemoteDownload.publish(staging, created: created, as: destination, replacing: existing)
            if received == 0 { progress(RemoteTransferProgress(path: remotePath, bytesTransferred: 0, totalBytes: 0)) }
            return .completed
        } catch {
            if let dataTask {
                await abortDataTransfer(dataTask)
            }
            // A partial download is removed; when it cannot be, the error says where it remains.
            let failure = Self.normalized(error, path: remotePath)
            throw complete ? failure : LocalFileOperations.discarding(staging, created: created, after: failure)
        }
    }

    /// Uploads a local regular file without overwriting unless requested. The staged upload is
    /// published under its name without a decision only while the server shows that name to be
    /// unused (see `nameEvidence`), checked before the transfer and again before the final RNTO.
    /// With a decision to replace, what has the name is looked up again after the transfer: only
    /// an entry the server reports as a file is replaced, never a folder or an entry of unknown kind
    /// (`replaceFile`). The staged upload is given its name only while the staged name still
    /// holds what was sent (`publish`), and one that is not published is deleted only then
    /// (`discardStagedUpload`). When the connection is lost before a rename is answered, the
    /// failure says where the file may be (`UnansweredRename`).
    public func upload(
        from localURL: URL,
        to remotePath: String,
        conflict: RemoteConflictPolicy = .fail,
        progress: @escaping @Sendable (RemoteTransferProgress) -> Void = { _ in }
    ) async throws -> RemoteTransferOutcome {
        await acquireOperation()
        defer { releaseOperation() }
        try Task.checkCancellation()
        try await ensureConnected()
        let resolvedPath = Self.resolve(remotePath, relativeTo: profile.initialPath)
        let path = try Self.safeArgument(resolvedPath)
        let sourceDescriptor = try Self.openRegularFile(localURL)
        defer { _ = close(sourceDescriptor) }
        try StagedEntry.requireDelivered(sourceDescriptor, at: localURL.path)
        var sourceInfo = stat()
        guard fstat(sourceDescriptor, &sourceInfo) == 0 else {
            throw RemoteFileSystemError.io(String(cString: strerror(errno)))
        }
        let size = UInt64(max(0, sourceInfo.st_size))
        // Only a name the server has shown to be unused is written without a decision; a name
        // it cannot vouch for is treated like an existing one, so the caller asks or skips.
        let evidence: NameEvidence
        do {
            evidence = try await nameEvidence(for: path)
        } catch {
            throw Self.normalized(error, path: remotePath)
        }
        try RemoteSyncUpload.current?.validate()
        if evidence != .unused {
            switch conflict {
            case .skip:
                return .skipped
            case .fail:
                throw RemoteFileSystemError.conflict(path)
            case .replace:
                // A file replaces only a file: moving a folder aside would take its contents
                // with it, and an entry the server does not classify may be one.
                if case .taken(let kind) = evidence, kind != .file { throw RemoteFileSystemError.conflict(path) }
            }
        }

        // STOR replaces what has the name, so only the staged name's randomness keeps it apart.
        let stagingPath = try Self.safeArgument(StagingName.uniqueSibling(ofRemotePath: path))
        let bufferSize = 64 * 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        var dataTask: URLSessionStreamTask?
        var sent: UInt64 = 0
        /// False until STOR is sent: before that, nothing of this upload can be on the server.
        var staged = false
        /// True once the server confirmed the transfer: the staged file then holds the whole file.
        var arrived = false
        do {
            try Task.checkCancellation()
            // The turn on the connection, the lookups, and the opening of the data connection
            // took their time: an automation API operation that lost its permission meanwhile
            // does not begin this file. It is asked directly before STOR.
            let transferTask = try await beginDataTransfer(command: "STOR \(stagingPath)") {
                try OperationAuthority.current?.requireFileChanges()
                staged = true
            }
            dataTask = transferTask
            while true {
                try Task.checkCancellation()
                let count = try Self.readChunk(sourceDescriptor, into: buffer, count: bufferSize)
                if count == 0 {
                    break
                }
                let data = Data(bytes: buffer, count: count)
                try await writeStream(transferTask, data: data)
                sent += UInt64(count)
                progress(RemoteTransferProgress(
                    path: remotePath,
                    bytesTransferred: sent,
                    totalBytes: size
                ))
            }
            try Task.checkCancellation()
            transferTask.closeWrite()
            transferTask.closeRead()
            try await finishDataTransfer(transferTask)
            guard sent == size else {
                throw RemoteFileSystemError.io("FTP upload size did not match the local file size.")
            }
            dataTask = nil
            arrived = true

            // The transfer may have taken long: what has the name now decides how the staged
            // file is published, not what had it before the transfer. An automation API
            // operation that lost its permission meanwhile does not publish the file: every
            // rename below asks directly before each of its two commands.
            // The staged name is only a name. An upload that was told to replace has the file
            // under it read back and compared now, on a server without digest commands: before
            // the lookups of the final name, so that those are not older than they have to be
            // when the rename is sent. Reviewed additions require the same proof.
            let proof = try await proveStagedUpload(stagingPath, sentFrom: localURL,
                                                    replacing: conflict == .replace || RemoteSyncUpload.current != nil)
            let current = try await nameEvidence(for: path)
            try Self.requirePermission(replacing: conflict == .replace && current != .unused ? path : nil)
            if conflict != .replace {
                // Without a decision to replace, the name must still be unused: RNTO would
                // replace a file created in the meantime.
                guard current == .unused else {
                    guard conflict == .skip else { throw RemoteFileSystemError.conflict(path) }
                    let cleanup = await discardStagedUpload(stagingPath, sentFrom: localURL, arrived: true)
                    staged = false
                    if case .left(let leftover) = cleanup { throw ServerRemnant(notes: [leftover], failure: nil) }
                    return .skipped
                }
                try await publish(stagingPath, proof, sentFrom: localURL, as: path)
                staged = false
            } else {
                switch current {
                case .unused:
                    try await publish(stagingPath, proof, sentFrom: localURL, as: path)
                    staged = false
                case .unconfirmed where evidence == .unconfirmed:
                    // The server never told what has the name. RNTO replaces a file there in one
                    // step and fails on a folder; nothing is moved aside.
                    try await publish(stagingPath, proof, sentFrom: localURL, as: path, replacing: path)
                    staged = false
                case .taken(.file):
                    let keptBackup = try await replaceFile(at: path, with: stagingPath, proof, sentFrom: localURL)
                    staged = false
                    if let keptBackup { throw ServerRemnant(notes: [RemoteFileSystemError.previousFileKept(at: keptBackup)], failure: nil) }
                case .taken, .unconfirmed:
                    // A folder, an entry of unknown kind, or a name the server could classify
                    // before the transfer and cannot now: nothing is replaced or moved aside.
                    throw RemoteFileSystemError.conflict(path)
                }
            }
            if size == 0 { progress(RemoteTransferProgress(path: remotePath, bytesTransferred: 0, totalBytes: 0)) }
            return .completed
        } catch {
            if let dataTask {
                await abortDataTransfer(dataTask)
            }
            // A staged upload that is not published is deleted, while its name still holds what
            // this upload sent. What stays on the server is named in the error, also for a
            // cancelled upload: something under the staged name, a file that was set aside, and
            // where the upload may be when a rename was not answered.
            let cleanup = staged ? await discardStagedUpload(stagingPath, sentFrom: localURL, arrived: arrived) : nil
            throw RemoteFileSystemError.endingUpload(error, cleanup: cleanup, stagedPath: stagingPath) {
                Self.normalized($0, path: remotePath)
            }
        }
    }

    /// What shows, directly before the rename, that the staged name holds what the upload sent.
    private enum StagedProof {
        /// The server's digest of the staged name, where it gives one. Where it gives none for
        /// this file, the file is read back and compared with `orReadBack`, and published as
        /// it is without.
        case digest(orReadBack: Bool)
        /// The file was read back and compared, because the server names no digest command.
        /// `unique` is the `unique` fact of its MLST record then, if the server has one: it
        /// shows directly before the rename that the name still holds that file.
        case readBack(unique: String?)
    }

    /// Whether the server's FEAT reply names a command that computes a cryptographic digest.
    private var namesDigest: Bool {
        let commands = ["HASH", "XSHA256", "XSHA512", "XSHA1", "XMD5"]
        return features.contains { feature in commands.contains { feature == $0 || feature.hasPrefix($0 + " ") } }
    }

    /// The staged name is random, but another client of the server can rename the staged file
    /// away and put its own there while the data arrives, and FTP gives a file no identity.
    ///
    /// - *A server that computes a cryptographic digest* is asked for the staged file's
    ///   directly before the rename (`publish`), whatever the upload does with the name.
    ///   Nothing is read back, and nothing is done here.
    /// - *A server that computes none, and an upload to a name that must be unused:* nothing
    ///   is compared. The upload replaces nothing, and reading it back would send every file twice.
    /// - *A server that computes none, and an upload that was told to replace:* the file is
    ///   read back and compared here. The lookups of the final name follow that comparison,
    ///   because they must not be older than a transfer when the rename is sent. Another
    ///   client that swaps the staged name during the read-back, or after it on a server
    ///   without the `unique` fact, has its file put in the old file's place: that is accepted
    ///   for such a server and documented (ADR 0007).
    private func proveStagedUpload(_ stagingPath: String, sentFrom localURL: URL, replacing: Bool) async throws -> StagedProof {
        guard !namesDigest, replacing else { return .digest(orReadBack: replacing) }
        let unique = try await uniqueFact(of: stagingPath)
        guard try await stagedUpload(stagingPath, sentFrom: localURL, arrived: true) == .ours else {
            throw RemoteFileSystemError.stagedUploadReplaced
        }
        return .readBack(unique: unique)
    }

    /// Gives the staged upload the name `path`, and only on what `proof` asks for directly
    /// before the two commands of the rename: the server's digest of the staged name; or, when
    /// the file was read back (`proveStagedUpload`), its `unique` fact as it was then. On a
    /// server that has neither, the comparison of `proveStagedUpload` is the last one, and the
    /// lookups of the final name lie between it and the rename (and, where the server refuses
    /// to replace, the rename that sets the old file aside: the file is not read back a second
    /// time while the destination's name is unused). A file put under the staged name after
    /// the last comparison is published.
    @discardableResult
    private func publish(_ stagingPath: String, _ proof: StagedProof, sentFrom localURL: URL, as path: String,
                         replacing key: String? = nil, acceptingRefusal: Bool = false) async throws -> Bool {
        let confirmed: Bool
        switch proof {
        case .digest(let orReadBack):
            if !namesDigest, !orReadBack {
                confirmed = true
            } else if let digest = try await serverDigest(of: stagingPath) {
                confirmed = (try? digest.matches(localURL)) == true
            } else if orReadBack {
                // A server that names a digest command and gives no digest for this file.
                confirmed = try await stagedUpload(stagingPath, sentFrom: localURL, arrived: true) == .ours
            } else {
                confirmed = true
            }
        case .readBack(let unique?):
            confirmed = try await uniqueFact(of: stagingPath) == unique
        case .readBack(nil):
            confirmed = true
        }
        guard confirmed else { throw RemoteFileSystemError.stagedUploadReplaced }
        return try await sendRename(stagingPath, to: path, replacing: key, acceptingRefusal: acceptingRefusal)
    }

    /// Puts the staged upload in the place of the file at `path`, on an Overwrite answer.
    ///
    /// Where the server lets RNTO replace a file, that is one step, and nothing is set aside.
    /// Where it refuses, the old file is renamed to a name of its own first, the staged file
    /// gets its name, and the old file is deleted. In an automation API operation the
    /// permission, and an Overwrite answer nobody gave for this file, are asked for directly
    /// before every command of this (`sendRename`), and once more before the delete. The
    /// staged name is compared with what was sent before each attempt to publish it.
    ///
    /// Returns nil when the replacement is complete, and the old file's path when the staged
    /// file is in place and the old file was kept under that name: the answer no longer holds,
    /// the server refused, or nothing shows that the name still holds the file that was set
    /// aside (`RemoteIdentity`; another client can put its own file there). Throws when the
    /// staged file was not put in place, or may not have been; the old file then has its name
    /// back, or the error says where it is, or may be (`afterRestoring`).
    private func replaceFile(at path: String, with stagingPath: String, _ proof: StagedProof, sentFrom localURL: URL) async throws -> String? {
        if try await publish(stagingPath, proof, sentFrom: localURL, as: path, replacing: path, acceptingRefusal: true) { return nil }
        // Only an entry the server still reports as a file is moved aside.
        guard try await nameEvidence(for: path) == .taken(.file) else { throw RemoteFileSystemError.conflict(path) }
        // What identifies the old file is recorded before it is renamed, and so is the name it
        // is renamed to: the answer to that rename may never arrive.
        let setAside = await remoteIdentity(of: path)
        let backupPath = try Self.safeArgument(StagingName.uniqueSibling(ofRemotePath: path))
        do {
            try await sendRename(path, to: backupPath, replacing: path)
        } catch let unanswered as UnansweredRename {
            throw await afterRestoring(backupPath, to: path, setAside: setAside, answered: false, error: unanswered.failure)
        }
        do {
            try await publish(stagingPath, proof, sentFrom: localURL, as: path, replacing: path)
        } catch {
            throw await afterRestoring(backupPath, to: path, setAside: setAside, answered: true, error: error)
        }
        // The lookups first: the permission is asked after them, directly before the delete.
        guard let setAside, await remoteIdentity(of: backupPath) == setAside,
              (try? Self.requirePermission(replacing: path)) != nil,
              let reply = try? await sendCommand("DELE \(backupPath)"), [250, 200].contains(reply.code) else {
            return backupPath
        }
        return nil
    }

    /// Gives the file an upload set aside its name back, when the upload is not put in place,
    /// and returns what to report: `error`, with where the file is when it did not get its
    /// name back. `answered` is false when the rename that set it aside was sent and not
    /// answered, so that the file may be under either name. This is the one change a stopped
    /// or cancelled upload still makes; nothing is asked.
    private func afterRestoring(_ backupPath: String, to path: String, setAside: RemoteIdentity?,
                                answered: Bool, error: Error) async -> Error {
        // A task of its own: it has neither the upload's cancellation nor its authority.
        switch await Task.detached(operation: { [self] in await restoreSetAsideFile(backupPath, to: path, setAside: setAside) }).value {
        case .restored:
            return error
        case .kept:
            return ServerRemnant.adding(RemoteFileSystemError.existingFileSetAside(at: backupPath), to: error)
        case .unconfirmed:
            return ServerRemnant.adding(answered ? RemoteFileSystemError.setAsideFileUnconfirmed(at: backupPath)
                                            : RemoteFileSystemError.existingFileMayBeSetAside(at: backupPath), to: error)
        }
    }

    /// Renames the backup to `path` only on two pieces of evidence. The backup name must still
    /// hold the file that was set aside (`setAside`, recorded before it was renamed: the
    /// `unique` fact or a digest): another client can rename the backup away and put its own
    /// file there, and that file is not put in the destination's place. And the server must
    /// show `path` to be unused (`nameEvidence`): what took it meanwhile is never replaced.
    /// On a server that gives no such identity, or cannot show the name to be unused, the file
    /// stays under its backup name. A file that is found under `path` again (the rename aside
    /// was never carried out, or an attempt here was, without its answer) counts as restored.
    private func restoreSetAsideFile(_ backupPath: String, to path: String, setAside: RemoteIdentity?) async -> SetAsideRestoration {
        guard let setAside else { return .unconfirmed }
        for _ in 0..<2 {
            var holdsFile = false
            do {
                try await ensureConnected()
                guard await remoteIdentity(of: backupPath) == setAside else {
                    return await remoteIdentity(of: path) == setAside ? .restored : .unconfirmed
                }
                holdsFile = true
                guard try await nameEvidence(for: path) == .unused else { return .kept }
                // The listing took its time: the backup is identified again, directly before the rename.
                guard await remoteIdentity(of: backupPath) == setAside else { return .unconfirmed }
                try await sendRename(backupPath, to: path)
                return .restored
            } catch is FTPReplyError {
                return holdsFile ? .kept : .unconfirmed
            } catch {
                // A lost connection, also before an answer: the next turn looks where the file is.
                closeControlConnection()
            }
        }
        return .unconfirmed
    }

    /// Creates a remote directory.
    public func makeDirectory(path: String) async throws {
        await acquireOperation()
        defer { releaseOperation() }
        try Task.checkCancellation()
        try await ensureConnected()
        do {
            let resolvedPath = Self.resolve(path, relativeTo: profile.initialPath)
            // After the wait for the connection: an automation API operation's permission.
            try OperationAuthority.current?.requireFileChanges()
            let reply = try await sendCommand("MKD \(try Self.safeArgument(resolvedPath))")
            try Self.require(reply, accepted: [257], path: resolvedPath)
        } catch {
            throw Self.normalized(error, path: path)
        }
    }

    /// Deletes a remote file or an empty remote directory.
    public func delete(path: String, isDirectory: Bool) async throws {
        await acquireOperation()
        defer { releaseOperation() }
        try Task.checkCancellation()
        try await ensureConnected()
        do {
            let command = isDirectory ? "RMD" : "DELE"
            let resolvedPath = Self.resolve(path, relativeTo: profile.initialPath)
            // After the wait for the connection: an automation API operation's permission.
            try OperationAuthority.current?.requireRemoval()
            let reply = try await sendCommand("\(command) \(try Self.safeArgument(resolvedPath))")
            try Self.require(reply, accepted: [250, 200], path: resolvedPath)
        } catch {
            throw Self.normalized(error, path: path)
        }
    }

    /// Renames a remote path without replacing an existing destination. FTP has no exclusive
    /// rename and most servers let RNTO overwrite, so RNTO is sent only after the server has
    /// positively shown the new name to be unused (see `nameEvidence`). An occupied name is a
    /// conflict, and a name the server cannot vouch for renames nothing and is reported as
    /// `absenceUnconfirmed`. A file created on the server after the lookup can still be replaced.
    public func rename(from sourcePath: String, to destinationPath: String) async throws {
        try await rename(from: sourcePath, to: destinationPath, acceptingUnconfirmedName: false)
    }

    /// The rename the user confirmed although the server cannot show the new name to be unused.
    /// The name is looked up again, and one the server does report as taken is still a conflict.
    public func renameAcceptingUnconfirmedName(from sourcePath: String, to destinationPath: String) async throws {
        try await rename(from: sourcePath, to: destinationPath, acceptingUnconfirmedName: true)
    }

    private func rename(from sourcePath: String, to destinationPath: String, acceptingUnconfirmedName: Bool) async throws {
        try await acquireDirectoryOperation()
        defer { releaseOperation() }
        try Task.checkCancellation()
        try await ensureConnected()
        do {
            let resolvedSource = Self.resolve(sourcePath, relativeTo: profile.initialPath)
            let resolvedDestination = Self.resolve(destinationPath, relativeTo: profile.initialPath)
            let safeSource = try Self.safeArgument(resolvedSource)
            let safeDestination = try Self.safeArgument(resolvedDestination)
            guard resolvedSource != resolvedDestination else { return }
            switch try await nameEvidence(for: safeDestination, renaming: safeSource) {
            case .unused:
                break
            case .taken:
                throw RemoteFileSystemError.conflict(resolvedDestination)
            case .unconfirmed:
                guard acceptingUnconfirmedName else { throw RemoteFileSystemError.absenceUnconfirmed(resolvedDestination) }
            }
            // After the lookups, which are several commands and a listing: an automation API
            // operation's permission is asked directly before each of the rename's two commands.
            try await sendRename(safeSource, to: safeDestination)
        } catch {
            throw Self.normalized(error, path: destinationPath)
        }
    }

    /// Retrieves the remote file and compares the data with the local file as it arrives.
    /// Nothing is stored; the first difference aborts the transfer.
    public func content(of remotePath: String, equals localURL: URL) async throws -> Bool {
        await acquireOperation()
        defer { releaseOperation() }
        try Task.checkCancellation()
        try await ensureConnected()
        let safePath = try Self.safeArgument(Self.resolve(remotePath, relativeTo: profile.initialPath))
        let local = try LocalComparison(localURL)
        defer { local.close() }
        var dataTask: URLSessionStreamTask?
        do {
            let transferTask = try await beginDataTransfer(command: "RETR \(safePath)")
            dataTask = transferTask
            var received: UInt64 = 0
            while true {
                try Task.checkCancellation()
                let chunk = try await readStream(transferTask)
                if !chunk.data.isEmpty {
                    guard try local.has(chunk.data, at: received) else {
                        await abortDataTransfer(transferTask)
                        return false
                    }
                    received += UInt64(chunk.data.count)
                }
                if chunk.atEOF { break }
            }
            try await finishDataTransfer(transferTask)
            return received == local.size
        } catch {
            if let dataTask { await abortDataTransfer(dataTask) }
            throw Self.normalized(error, path: remotePath)
        }
    }

    /// A cryptographic digest of the whole file computed by the server, with a command its FEAT
    /// reply names: `HASH` (draft-bryan-ftpext-hash, answered `213 <algorithm> <range> <digest>
    /// <name>`), or one of `XSHA256`, `XSHA512`, `XSHA1`, `XMD5` (answered `250 <digest>`). The
    /// strongest algorithm the server offers is used. A reply that does not contain exactly one
    /// digest of that algorithm counts as none. `XCRC` and `HASH` with CRC32 are never sent: a
    /// CRC does not show that two files are the same (`RemoteContentDigest`), so a server that
    /// offers nothing else has no digest, and its file is read back instead.
    public func contentDigest(of path: String) async throws -> RemoteContentDigest? {
        await acquireOperation()
        defer { releaseOperation() }
        try Task.checkCancellation()
        try await ensureConnected()
        do {
            return try await serverDigest(of: Self.resolve(path, relativeTo: profile.initialPath))
        } catch {
            throw Self.normalized(error, path: path)
        }
    }

    /// `contentDigest` for a caller that has its turn on the connection. Every SHA-2 digest the
    /// server offers through `HASH` is asked for before SHA-1 and MD5.
    private func serverDigest(of resolvedPath: String) async throws -> RemoteContentDigest? {
        do {
            let safePath = try Self.safeArgument(resolvedPath)
            let typeReply = try await sendCommand("TYPE I")
            try Self.require(typeReply, accepted: [200], path: profile.host)
            if let offered = features.first(where: { $0 == "HASH" || $0.hasPrefix("HASH ") }) {
                let algorithms = offered.dropFirst(4).split(separator: ";").map {
                    $0.trimmingCharacters(in: CharacterSet(charactersIn: " *"))
                }
                let names: [(String, ChecksumAlgorithm)] = [("SHA-256", .sha256), ("SHA-512", .sha512), ("SHA-384", .sha384),
                                                             ("SHA-1", .sha1), ("MD5", .md5)]
                if let (name, algorithm) = names.first(where: { algorithms.contains($0.0) }),
                   try await sendCommand("OPTS HASH \(name)").code == 200 {
                    let reply = try await sendCommand("HASH \(safePath)")
                    // "213 SHA-256 0-<last byte> <digest> <name>": the algorithm asked for, from the first byte on.
                    let words = reply.text.split(separator: " ", omittingEmptySubsequences: true)
                    if reply.code == 213, words.count >= 4, words[1].uppercased() == name, words[2].hasPrefix("0-"),
                       let digest = RemoteContentDigest(algorithm: algorithm, hexadecimal: String(words[3])) {
                        return digest
                    }
                }
            }
            // The X commands take optional offsets after the name, and servers disagree about
            // quoting, so a path with a space or a quote is not sent to them.
            if !resolvedPath.contains(" "), !resolvedPath.contains("\"") {
                let commands: [(String, ChecksumAlgorithm)] = [("XSHA256", .sha256), ("XSHA512", .sha512), ("XSHA1", .sha1), ("XMD5", .md5)]
                for (command, algorithm) in commands where features.contains(where: { $0 == command || $0.hasPrefix(command + " ") }) {
                    let reply = try await sendCommand("\(command) \(safePath)")
                    if [213, 250].contains(reply.code), reply.lines.count == 1,
                       let digest = RemoteContentDigest(algorithm: algorithm, replyText: String(reply.text.dropFirst(3))) {
                        return digest
                    }
                }
            }
            return nil
        }
    }

    /// Sends QUIT when possible and closes the control connection.
    public func disconnect() async {
        await acquireOperation()
        defer { releaseOperation() }
        if controlTask != nil {
            _ = try? await sendCommand("QUIT")
        }
        closeControlConnection()
    }

    private func ensureConnected() async throws {
        guard controlTask == nil else {
            return
        }
        guard profile.protocolKind == .ftp else {
            throw RemoteFileSystemError.unsupported(String(localized: "Only FTP is currently available.", bundle: .main, comment: "FTP error."))
        }
        guard let password = try await credentials.password(for: profile.id) else {
            throw RemoteFileSystemError.authenticationFailed
        }

        let task = session.streamTask(withHostName: profile.host, port: Int(profile.port))
        controlTask = task
        task.resume()
        do {
            if profile.tlsMode == .implicit {
                task.startSecureConnection()
            }
            let greeting = try await readReply()
            try Self.require(greeting, accepted: [220], path: profile.host)
            if profile.tlsMode == .explicit {
                let tlsReply = try await sendCommand("AUTH TLS")
                try Self.require(tlsReply, accepted: [234], path: profile.host)
                task.startSecureConnection()
            }

            let userReply = try await sendCommand("USER \(try Self.safeArgument(profile.username))")
            if userReply.code == 331 {
                let passwordReply = try await sendCommand("PASS \(try Self.safeArgument(password))")
                try Self.require(passwordReply, accepted: [230], path: profile.username)
            } else {
                try Self.require(userReply, accepted: [230], path: profile.username)
            }

            let featureReply = try await sendCommand("FEAT")
            if featureReply.code == 211 {
                let normalizedFeatures = featureReply.lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                supportsUTF8 = normalizedFeatures.contains { $0 == "utf8" || $0 == "utf-8" || $0.hasPrefix("utf8 ") }
                features = normalizedFeatures.map { $0.uppercased() }
            }
            if supportsUTF8 {
                let utf8Reply = try await sendCommand("OPTS UTF8 ON")
                try Self.require(utf8Reply, accepted: [200, 202], path: profile.host)
            }

            if profile.tlsMode != .none {
                let bufferReply = try await sendCommand("PBSZ 0")
                try Self.require(bufferReply, accepted: [200], path: profile.host)
                let protectionReply = try await sendCommand("PROT P")
                try Self.require(protectionReply, accepted: [200], path: profile.host)
                protectsData = true
            }
        } catch {
            closeControlConnection()
            throw Self.normalized(error, path: profile.host)
        }
    }

    /// `beforeCommand` runs when the data connection is set up, directly before `command` is
    /// sent: passive setup is two commands and a connection, and a command that changes the
    /// server is checked after them, not before.
    private func beginDataTransfer(command: String, binaryTypeSet: Bool = false,
                                   beforeCommand: () throws -> Void = {}) async throws -> URLSessionStreamTask {
        guard profile.passive else {
            throw RemoteFileSystemError.unsupported(String(localized: "Active FTP mode is not implemented.", bundle: .main, comment: "FTP error."))
        }
        if !binaryTypeSet { try await setBinaryType() }
        let dataTask = try await openPassiveDataConnection()
        let preliminary: FTPReply
        do {
            try beforeCommand()
            preliminary = try await sendCommand(command)
            try Self.require(preliminary, accepted: [125, 150], path: command)
        } catch {
            dataTask.cancel()
            throw error
        }
        activeDataTask = dataTask
        return dataTask
    }

    private func setBinaryType() async throws {
        let typeReply = try await sendCommand("TYPE I")
        try Self.require(typeReply, accepted: [200], path: profile.host)
    }

    private func finishDataTransfer(_ dataTask: URLSessionStreamTask) async throws {
        dataTask.closeWrite()
        dataTask.closeRead()
        activeDataTask = nil
        let reply = try await readReply()
        try Self.require(reply, accepted: [226, 250], path: profile.host)
    }

    private func abortDataTransfer(_ dataTask: URLSessionStreamTask) async {
        dataTask.cancel()
        activeDataTask = nil
        if let controlTask {
            await writeAbortCommand(to: controlTask)
        }
        closeControlConnection()
    }

    private func writeAbortCommand(to task: URLSessionStreamTask) async {
        let command = Data("ABOR\r\n".utf8)
        await withCheckedContinuation { continuation in
            task.write(command, timeout: 2) { _ in
                continuation.resume()
            }
        }
    }

    private func receiveData(command: String) async throws -> Data {
        let dataTask = try await beginDataTransfer(command: command)
        var result = Data()
        do {
            while true {
                try Task.checkCancellation()
                let chunk = try await readStream(dataTask)
                result.append(chunk.data)
                if chunk.atEOF {
                    break
                }
            }
            try Task.checkCancellation()
            try await finishDataTransfer(dataTask)
            return result
        } catch {
            await abortDataTransfer(dataTask)
            throw Self.normalized(error, path: command)
        }
    }

    private func openPassiveDataConnection() async throws -> URLSessionStreamTask {
        let epsvReply = try await sendCommand("EPSV")
        let port: Int
        if epsvReply.code == 229, let parsedPort = Self.epsvPort(from: epsvReply.text) {
            port = parsedPort
        } else {
            let pasvReply = try await sendCommand("PASV")
            try Self.require(pasvReply, accepted: [227], path: profile.host)
            guard let parsedPort = Self.pasvPort(from: pasvReply.text) else {
                throw RemoteFileSystemError.invalidResponse("PASV did not contain a valid port.")
            }
            port = parsedPort
        }

        let dataTask = session.streamTask(withHostName: profile.host, port: port)
        dataTask.resume()
        if protectsData {
            dataTask.startSecureConnection()
        }
        return dataTask
    }

    private func remoteSize(of path: String) async throws -> UInt64? {
        let reply = try await sendCommand("SIZE \(path)")
        guard reply.code == 213 else {
            if [500, 502, 504].contains(reply.code) {
                return nil
            }
            if reply.code == 550 {
                return nil
            }
            try Self.require(reply, accepted: [213], path: path)
            return nil
        }
        let value = reply.text.split(whereSeparator: { !$0.isNumber }).last
        return value.flatMap { UInt64($0) }
    }

    /// Before a command that changes the server, in an automation API operation: it must still
    /// be allowed to change files, and with `key`, the Overwrite answer for the file the
    /// command replaces or removes must still hold when nobody gave it for that file.
    private static func requirePermission(replacing key: String? = nil) throws {
        try RemoteSyncUpload.current?.validate()
        try OperationAuthority.current?.requireFileChanges()
        if let key { try OperationAuthority.confirmReplacement(of: key) }
    }

    /// RNFR and RNTO, one after the other. The permission is asked directly before each: RNFR
    /// changes nothing, but its answer is a wait. `key` names the file RNTO replaces or takes
    /// away on an Overwrite answer. With `acceptingRefusal`, false is returned when the server
    /// refuses RNTO with a permanent error; nothing was renamed then.
    ///
    /// Once RNTO is sent, only its answer tells whether the server renamed. When the answer
    /// does not arrive (the connection is lost, or times out), `UnansweredRename` is thrown
    /// with both names, and the connection is closed: a late answer would be taken for the
    /// next command's.
    @discardableResult
    private func sendRename(_ source: String, to destination: String, replacing key: String? = nil,
                            acceptingRefusal: Bool = false) async throws -> Bool {
        try Self.requirePermission(replacing: key)
        let fromReply = try await sendCommand("RNFR \(source)")
        try Self.require(fromReply, accepted: [350], path: source)
        try Self.requirePermission(replacing: key)
        let toReply: FTPReply
        do {
            toReply = try await sendCommand("RNTO \(destination)")
        } catch {
            closeControlConnection()
            throw UnansweredRename(source: source, destination: destination, failure: error)
        }
        if acceptingRefusal, (500..<600).contains(toReply.code) { return false }
        try Self.require(toReply, accepted: [250], path: destination)
        return true
    }

    /// What tells one file on this server from another under a name: the `unique` fact of its
    /// MLST record (RFC 3659), or a cryptographic digest of its content. Size and time do not.
    private enum RemoteIdentity: Equatable {
        case unique(String)
        case digest(RemoteContentDigest)
    }

    /// Nil when the server offers neither, does not report the file, or cannot be asked.
    private func remoteIdentity(of path: String) async -> RemoteIdentity? {
        if let unique = try? await uniqueFact(of: path) { return .unique(unique) }
        return (try? await serverDigest(of: path)).flatMap { $0 }.map(RemoteIdentity.digest)
    }

    /// The `unique` fact of the MLST record for `path` (RFC 3659): the same for two names of
    /// one file, different for two files. Nil when the server reports no file or no such fact.
    private func uniqueFact(of path: String) async throws -> String? {
        let facts = try await sendCommand("MLST \(path)")
        guard facts.code == 250 else { return nil }
        let records = facts.lines.dropFirst().filter { $0.hasPrefix(" ") }.compactMap { FTPListingParser.parseMLSDRecord(String($0.dropFirst())) }
        guard records.count == 1, let unique = records[0].facts["unique"], !unique.isEmpty else { return nil }
        return unique
    }

    /// Deletes a staged upload that is not published, and only while its name still holds what
    /// this upload sent (`stagedUpload`): the name is random, but another client can rename the
    /// staged file away and put its own under it, and FTP gives a file no identity. A server
    /// that computes digests is asked for one, also for an upload that was interrupted, and
    /// nothing is read back. A server that computes none has the file read back; another
    /// client that swaps the staged name during that read-back has its file deleted, which is
    /// accepted for such a server and documented (ADR 0007). Tells what
    /// became of it: deleted; nothing under the name any more; or something stayed, with the
    /// sentence to report: what has the name is not, or cannot be shown to be, the upload and
    /// was kept, or the upload could not be deleted. This is cleanup of the operation's own;
    /// nothing is asked.
    private func discardStagedUpload(_ path: String, sentFrom localURL: URL, arrived: Bool) async -> StagedUploadCleanup {
        // A task of its own: it has neither the upload's cancellation nor its authority.
        await Task.detached { [self] in await removeStagedUpload(path, sentFrom: localURL, arrived: arrived) }.value
    }

    /// A 550 for the staged name can mean that the server has not created the file yet after
    /// an aborted transfer, so the name is asked about for a moment. An upload the server
    /// confirmed is there at once, or not at all.
    private func removeStagedUpload(_ path: String, sentFrom localURL: URL, arrived: Bool) async -> StagedUploadCleanup {
        var absent = false
        for _ in 0..<40 {
            do {
                try await ensureConnected()
                switch try await stagedUpload(path, sentFrom: localURL, arrived: arrived) {
                case .other:
                    return .left(StagedEntry.kept(at: path))
                case .ours:
                    let reply = try await sendCommand("DELE \(path)")
                    return [250, 200].contains(reply.code) ? .removed : .left(LocalFileOperations.stagedFileRemains(at: path))
                case .absent:
                    absent = true
                }
            } catch {
                absent = false
                closeControlConnection()
            }
            if absent, arrived { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        guard absent else { return .left(LocalFileOperations.stagedFileRemains(at: path)) }
        // The server never let the name be read. It counts as gone unless the server reports it.
        for lookup in ["MLST", "SIZE"] {
            guard let reply = try? await sendCommand("\(lookup) \(path)") else { return .left(LocalFileOperations.stagedFileRemains(at: path)) }
            if [250, 213].contains(reply.code) { return .left(StagedEntry.kept(at: path)) }
        }
        return .absent
    }

    private enum StagedUpload {
        /// The name holds what the upload sent.
        case ours
        /// The name holds something else, or nothing shows that it is the upload.
        case other
        /// The server reports no file under the name.
        case absent
    }

    /// What the staged name holds, compared with the local file the upload read. An upload that
    /// arrived in full must have exactly the file's content, and one that was interrupted must
    /// be a beginning of the file: nothing that is not in the local file is deleted with it.
    /// A server that computes a cryptographic digest is asked for the staged file's, which is
    /// compared with the digest of the local file over the staged file's length (`SIZE`);
    /// nothing is read back then. Where the server gives no digest, or does not tell the
    /// length of an interrupted upload, the file is read back and compared byte for byte.
    private func stagedUpload(_ path: String, sentFrom localURL: URL, arrived: Bool) async throws -> StagedUpload {
        if namesDigest {
            // The length first: the digest is of the file as it is when the server computes it.
            let length = arrived ? nil : try await remoteSize(of: path)
            if arrived || length != nil, let digest = try await serverDigest(of: path) {
                return (try? digest.matches(localURL, first: length)) == true ? .ours : .other
            }
        }
        guard let local = try? LocalComparison(localURL) else { return .other }
        defer { local.close() }
        let transferTask: URLSessionStreamTask
        do {
            transferTask = try await beginDataTransfer(command: "RETR \(path)")
        } catch let error as FTPReplyError where error.code == 550 {
            return .absent
        }
        var received: UInt64 = 0
        do {
            while true {
                let chunk = try await readStream(transferTask)
                if !chunk.data.isEmpty {
                    guard try local.has(chunk.data, at: received) else {
                        await abortDataTransfer(transferTask)
                        return .other
                    }
                    received += UInt64(chunk.data.count)
                }
                if chunk.atEOF { break }
            }
            try await finishDataTransfer(transferTask)
        } catch {
            await abortDataTransfer(transferTask)
            throw error
        }
        return !arrived || received == local.size ? .ours : .other
    }

    /// What the server shows about a name that an operation must not replace.
    private enum NameEvidence: Equatable {
        /// The server reports an entry with this name. Its kind is `unknown` unless the server
        /// says `type=file` or a folder type for it (or answers SIZE, which is for files).
        case taken(FTPListingParser.EntryKind)
        /// `MLST` answered 550 for the name and a completely understood `MLSD` listing of its
        /// folder does not contain it, also not in another letter case.
        case unused
        /// Neither: the name may or may not exist.
        case unconfirmed
    }

    /// Whether a name that must not be replaced is in use. FTP's RNTO replaces an existing file
    /// on most servers, so a rename or an upload proceeds on its own only for `.unused`, and
    /// that needs both machine-readable answers (RFC 3659): `MLST` for the exact name answered
    /// 550, and the folder's `MLSD` listing was understood line by line and does not contain
    /// the name, compared without regard to letter case. One record that does not follow the
    /// MLSD grammar makes the whole listing unfit as proof. A 550 alone proves nothing (servers
    /// also send it for names they hide), and `LIST` is never consulted: its format is not
    /// specified, it leaves dot files out, and names with spaces or link targets are ambiguous.
    /// `SIZE` can only show that a file exists. `renaming` is the source of a rename; it may
    /// match in another letter case (a case-only rename).
    private func nameEvidence(for path: String, renaming source: String? = nil) async throws -> NameEvidence {
        let name = (path as NSString).lastPathComponent
        let typeReply = try await sendCommand("TYPE I")
        try Self.require(typeReply, accepted: [200], path: profile.host)
        let facts = try await sendCommand("MLST \(path)")
        if facts.code == 250 {
            // The entry is the reply's line that starts with a space; without a valid one the kind is unknown.
            let records = facts.lines.dropFirst().filter { $0.hasPrefix(" ") }.compactMap { FTPListingParser.parseMLSDRecord(String($0.dropFirst())) }
            return .taken(records.count == 1 ? records[0].kind : .unknown)
        }
        let size = try await sendCommand("SIZE \(path)")
        if size.code == 213 { return .taken(.file) }
        for reply in [facts, size] where ![550, 500, 501, 502, 504].contains(reply.code) {
            throw FTPReplyError(code: reply.code, message: reply.text, path: path)
        }

        let parent = (path as NSString).deletingLastPathComponent
        let listing: (records: [FTPListingParser.MLSDRecord], unparsedLineCount: Int)
        do {
            let bytes = try await receiveData(command: "MLSD \(try Self.safeArgument(parent.isEmpty ? "." : parent))")
            listing = FTPListingParser.parseMLSDRecords(String(decoding: bytes, as: UTF8.self))
        } catch let error as FTPReplyError where [500, 501, 502, 504].contains(error.code) {
            return .unconfirmed
        }
        let sourceName = source.flatMap { ($0 as NSString).deletingLastPathComponent == parent ? ($0 as NSString).lastPathComponent : nil }
        let folded = name.precomposedStringWithCanonicalMapping.lowercased()
        if let record = listing.records.first(where: {
            $0.name == name || ($0.name != sourceName && $0.name.precomposedStringWithCanonicalMapping.lowercased() == folded)
        }) {
            return .taken(record.kind)
        }
        return facts.code == 550 && listing.unparsedLineCount == 0 ? .unused : .unconfirmed
    }

    private func sendCommand(_ command: String) async throws -> FTPReply {
        try await writeControlLine(command)
        let reply = try await readReply()
        return reply
    }

    private func writeControlLine(_ line: String) async throws {
        guard let task = controlTask else {
            throw RemoteFileSystemError.connectionLost("Control connection is not open.")
        }
        let data = Data((line + "\r\n").utf8)
        do {
            try await writeStream(task, data: data)
        } catch {
            throw Self.normalized(error, path: profile.host)
        }
    }

    private func readReply() async throws -> FTPReply {
        let firstLine = try await readControlLine()
        guard firstLine.count >= 3, let code = Int(firstLine.prefix(3)) else {
            throw RemoteFileSystemError.invalidResponse(firstLine)
        }
        var lines = [firstLine]
        if firstLine.count > 3,
           firstLine[firstLine.index(firstLine.startIndex, offsetBy: 3)] == "-" {
            let terminator = String(format: "%03d ", code)
            while true {
                let line = try await readControlLine()
                lines.append(line)
                if line.hasPrefix(terminator) {
                    break
                }
                guard lines.count < 256 else {
                    throw RemoteFileSystemError.invalidResponse("Multi-line reply is too long.")
                }
            }
        }
        let text = lines.joined(separator: "\n")
        return FTPReply(code: code, text: text, lines: lines)
    }

    private func readControlLine() async throws -> String {
        while true {
            if let newline = controlBuffer.firstRange(of: Data([0x0a])) {
                let lineData = controlBuffer.subdata(in: 0..<newline.lowerBound)
                controlBuffer.removeSubrange(0..<newline.upperBound)
                let line = String(data: lineData, encoding: .utf8) ?? String(decoding: lineData, as: UTF8.self)
                return line.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            }
            guard controlBuffer.count < 65_536 else {
                throw RemoteFileSystemError.invalidResponse("FTP reply line exceeds the size limit.")
            }
            guard let task = controlTask else {
                throw RemoteFileSystemError.connectionLost("Control connection closed.")
            }
            let chunk = try await readStream(task)
            controlBuffer.append(chunk.data)
            if chunk.atEOF && chunk.data.isEmpty {
                throw RemoteFileSystemError.connectionLost("Server closed the control connection.")
            }
        }
    }

    private func readStream(_ task: URLSessionStreamTask) async throws -> FTPStreamChunk {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                task.readData(ofMinLength: 1, maxLength: 64 * 1024, timeout: remoteSettings.readTimeout) { data, atEOF, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: FTPStreamChunk(data: data ?? Data(), atEOF: atEOF))
                    }
                }
            }
        } onCancel: {
            task.closeRead()
            task.closeWrite()
        }
    }

    private func writeStream(_ task: URLSessionStreamTask, data: Data) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                task.write(data, timeout: remoteSettings.writeTimeout) { error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                }
            }
        } onCancel: {
            task.closeRead()
            task.closeWrite()
        }
    }

    private func acquireDirectoryOperation() async throws {
        if InteractiveRenameSource.current == nil {
            await acquireOperation()
        } else {
            guard !operationInProgress else { throw InteractiveRenameError.remoteBusy }
            operationInProgress = true
        }
    }

    private func acquireOperation() async {
        if !operationInProgress {
            operationInProgress = true
            return
        }
        await withCheckedContinuation { continuation in
            operationWaiters.append(continuation)
        }
    }

    private func releaseOperation() {
        if operationWaiters.isEmpty {
            operationInProgress = false
        } else {
            operationWaiters.removeFirst().resume()
        }
    }

    private func closeControlConnection() {
        activeDataTask?.cancel()
        activeDataTask = nil
        controlTask?.cancel()
        controlTask = nil
        controlBuffer.removeAll(keepingCapacity: false)
        features = []
        supportsUTF8 = false
        protectsData = false
    }

    private static func require(_ reply: FTPReply, accepted: Set<Int>, path: String) throws {
        guard accepted.contains(reply.code) else {
            throw FTPReplyError(code: reply.code, message: reply.text, path: path)
        }
    }

    private static func normalized(_ error: Error, path: String) -> Error {
        if error is CancellationError || error is OperationAuthority.Revoked || error is OperationAuthority.AnswerWithdrawn {
            return error
        }
        // Also for a cancelled rename: the item may be under its new name.
        if let unanswered = error as? UnansweredRename {
            return unanswered.reported(normalized(unanswered.failure, path: path))
        }
        if Task.isCancelled {
            return CancellationError()
        }
        if let remoteError = error as? RemoteFileSystemError {
            return remoteError
        }
        if let ftpError = error as? FTPReplyError {
            switch ftpError.code {
            case 530, 532:
                return RemoteFileSystemError.authenticationFailed
            case 421:
                return RemoteFileSystemError.connectionLost(ftpError.message)
            case 550, 553:
                let message = ftpError.message.lowercased()
                if message.contains("permission") || message.contains("denied") || message.contains("not permitted") {
                    return RemoteFileSystemError.permissionDenied(ftpError.path)
                }
                return RemoteFileSystemError.notFound(ftpError.path)
            case 500, 501, 502, 504:
                return RemoteFileSystemError.unsupported(ftpError.message)
            default:
                return RemoteFileSystemError.io("FTP \(ftpError.code): \(ftpError.message)")
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            if [NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate,
                NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid].contains(nsError.code) {
                return RemoteFileSystemError.certificateRejected(nsError.localizedDescription)
            }
            if [NSURLErrorNetworkConnectionLost, NSURLErrorNotConnectedToInternet, NSURLErrorTimedOut,
                NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost].contains(nsError.code) {
                return RemoteFileSystemError.connectionLost(nsError.localizedDescription)
            }
        }
        return RemoteFileSystemError.io(error.localizedDescription)
    }

    private static func resolve(_ path: String, relativeTo initialPath: String) -> String {
        guard !path.hasPrefix("/") else {
            return path
        }
        let base = initialPath.hasSuffix("/") ? String(initialPath.dropLast()) : initialPath
        if base.isEmpty {
            return "/" + path
        }
        return base + "/" + path
    }

    private static func safeArgument(_ value: String) throws -> String {
        guard !value.contains("\r"), !value.contains("\n"), !value.contains("\0") else {
            throw RemoteFileSystemError.invalidResponse("FTP command argument contains a line break.")
        }
        return value
    }

    private static func readChunk(
        _ descriptor: Int32,
        into buffer: UnsafeMutablePointer<UInt8>,
        count: Int
    ) throws -> Int {
        while true {
            let result = read(descriptor, buffer, count)
            if result >= 0 {
                return result
            }
            if errno != EINTR {
                throw RemoteFileSystemError.io(String(cString: strerror(errno)))
            }
        }
    }

    private static func writeAll(_ descriptor: Int32, bytes: Data) throws {
        try bytes.withUnsafeBytes { rawBuffer in
            var offset = 0
            while offset < rawBuffer.count {
                guard let baseAddress = rawBuffer.baseAddress else {
                    throw RemoteFileSystemError.io("Missing download buffer.")
                }
                let result = write(descriptor, baseAddress.advanced(by: offset), rawBuffer.count - offset)
                if result > 0 {
                    offset += result
                } else if result < 0 && errno == EINTR {
                    continue
                } else {
                    throw RemoteFileSystemError.io(String(cString: strerror(errno)))
                }
            }
        }
    }

    private static func openRegularFile(_ url: URL) throws -> Int32 {
        var originalInfo = stat()
        guard lstat(url.path, &originalInfo) == 0 else {
            throw RemoteFileSystemError.io(String(cString: strerror(errno)))
        }
        guard (originalInfo.st_mode & S_IFMT) == S_IFREG else {
            throw RemoteFileSystemError.permissionDenied(url.path)
        }
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard descriptor >= 0 else {
            throw RemoteFileSystemError.io(String(cString: strerror(errno)))
        }
        var openedInfo = stat()
        guard fstat(descriptor, &openedInfo) == 0,
              (openedInfo.st_mode & S_IFMT) == S_IFREG,
              openedInfo.st_dev == originalInfo.st_dev,
              openedInfo.st_ino == originalInfo.st_ino else {
            _ = close(descriptor)
            throw RemoteFileSystemError.permissionDenied(url.path)
        }
        return descriptor
    }

    private static func epsvPort(from text: String) -> Int? {
        guard let opening = text.lastIndex(of: "("), let closing = text[opening...].firstIndex(of: ")") else {
            return nil
        }
        let fields = text[text.index(after: opening)..<closing]
            .split(separator: text[text.index(after: opening)], omittingEmptySubsequences: true)
        return fields.last.flatMap { Int($0) }
    }

    private static func pasvPort(from text: String) -> Int? {
        guard let opening = text.lastIndex(of: "("), let closing = text[opening...].firstIndex(of: ")") else {
            return nil
        }
        let values = text[text.index(after: opening)..<closing]
            .split(separator: ",")
            .compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard values.count == 6 else {
            return nil
        }
        return values[4] * 256 + values[5]
    }
}

/// Parses common MLSD, Unix LIST, and DOS/IIS LIST directory listings.
public enum FTPListingParser {
    /// Parses machine-readable MLSD facts.
    public static func parseMLSD(_ listing: String) -> [RemoteEntry] {
        parseMLSDListing(listing).entries
    }

    /// What a server says an entry is. Anything but a plain file or a folder is `unknown`.
    enum EntryKind: Equatable { case file, folder, unknown }

    /// One valid MLSD record: its facts by lowercased name, and the entry's name exactly as sent.
    struct MLSDRecord: Equatable {
        let facts: [String: String]
        let name: String

        var type: String? { facts["type"]?.lowercased() }
        var kind: EntryKind {
            switch type {
            case "file": .file
            case "dir", "cdir", "pdir": .folder
            default: .unknown
            }
        }
    }

    /// RFC 3659 `RCHAR`: the characters of a fact name; a fact value may also contain `=`.
    private static let factCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789,.:!@#$%^&()-_+?/\\'\"")

    /// Parses one record strictly by the RFC 3659 grammar: zero or more facts, each
    /// `name=value;`, then one space, then the name (everything after that space, exactly as
    /// sent). Nil for anything else, such as an `ls -l` line.
    static func parseMLSDRecord(_ line: String) -> MLSDRecord? {
        guard let separator = line.firstIndex(of: " ") else { return nil }
        let factText = line[..<separator]
        let name = String(line[line.index(after: separator)...])
        guard !name.isEmpty else { return nil }
        var facts: [String: String] = [:]
        if !factText.isEmpty {
            guard factText.last == ";" else { return nil }
            for fact in factText.dropLast().split(separator: ";", omittingEmptySubsequences: false) {
                guard let equals = fact.firstIndex(of: "="), equals != fact.startIndex else { return nil }
                let key = fact[..<equals], value = fact[fact.index(after: equals)...]
                guard key.unicodeScalars.allSatisfy(factCharacters.contains),
                      value.unicodeScalars.allSatisfy({ $0 == "=" || factCharacters.contains($0) }),
                      facts.updateValue(String(value), forKey: key.lowercased()) == nil else { return nil }
            }
        }
        return MLSDRecord(facts: facts, name: name)
    }

    /// The valid records of an MLSD reply, without the current and parent directory records,
    /// plus the number of lines that are not a valid record of an entry in the listed folder.
    /// A line ends at LF, with one CR before it removed. A name that contains a slash is a path
    /// and counts as not understood, because it cannot be compared with a name in this folder.
    static func parseMLSDRecords(_ listing: String) -> (records: [MLSDRecord], unparsedLineCount: Int) {
        var unparsed = 0
        let records = listing.unicodeScalars.split(separator: "\n").compactMap { rawLine -> MLSDRecord? in
            let line = String(Substring(rawLine.last == "\r" ? rawLine.dropLast() : rawLine))
            if line.isEmpty { return nil }
            guard let record = parseMLSDRecord(line) else {
                unparsed += 1
                return nil
            }
            if record.type == "cdir" || record.type == "pdir" { return nil }
            if record.name.contains("/") { unparsed += 1 }
            return record
        }
        return (records, unparsed)
    }

    static func syncListing(_ bytes: Data) throws -> [RemoteEntry] {
        guard let text = String(data: bytes, encoding: .utf8) else { throw RemoteSyncError.incompleteListing }
        let parsed = parseMLSDRecords(text)
        guard parsed.unparsedLineCount == 0, parsed.records.allSatisfy({ $0.kind != .unknown })
        else { throw RemoteSyncError.incompleteListing }
        return parsed.records.map(entry)
    }

    /// MLSD entries plus the number of lines that did not name an entry of the listed folder
    /// (see `parseMLSDRecords`). Only valid records become entries.
    static func parseMLSDListing(_ listing: String) -> (entries: [RemoteEntry], unparsedLineCount: Int) {
        let parsed = parseMLSDRecords(listing)
        return (parsed.records.map(entry), parsed.unparsedLineCount)
    }

    private static func entry(_ record: MLSDRecord) -> RemoteEntry {
        let type = record.type ?? "file"
        return RemoteEntry(
            name: record.name,
            isDirectory: type == "dir",
            isSymlink: type.contains("slink") || type == "symlink",
            size: record.facts["size"].flatMap(UInt64.init),
            modified: record.facts["modify"].flatMap(parseMLSDDate),
            permissions: record.facts["perm"]
        )
    }

    /// Parses Unix `ls -l` and DOS/IIS LIST records for display, ignoring unrecognized lines.
    /// A line ends at LF, with one CR before it removed. A Unix name is everything after the
    /// single space that follows the date, so leading and trailing spaces are kept, and a
    /// symbolic link is listed under its own name without the ` -> target` suffix. LIST output
    /// never decides whether a name is unused.
    public static func parseLIST(_ listing: String) -> [RemoteEntry] {
        listing.unicodeScalars.split(separator: "\n").compactMap { rawLine in
            let line = String(Substring(rawLine.last == "\r" ? rawLine.dropLast() : rawLine))
            return parseUnixLIST(line) ?? parseDOSLIST(line)
        }
    }

    private static func parseUnixLIST(_ line: String) -> RemoteEntry? {
        let pattern = "^([bcdlps-][rwxStTs-]{9})\\s+\\d+\\s+\\S+\\s+\\S+\\s+(\\d+)\\s+(\\w{3})\\s+(\\d{1,2})\\s+(\\d{1,2}:\\d{2}|\\d{4}) (.+)$"
        guard let match = firstMatch(pattern, in: line), match.count == 7,
              let size = UInt64(match[2]), let day = Int(match[4]) else {
            return nil
        }
        let permissions = match[1]
        let type = permissions.first
        var name = match[6]
        if type == "l", let arrow = name.range(of: " -> ") {
            name = String(name[..<arrow.lowerBound])
        }
        return RemoteEntry(
            name: name,
            isDirectory: type == "d",
            isSymlink: type == "l",
            size: size,
            modified: unixDate(month: match[3], day: day, timeOrYear: match[5]),
            permissions: permissions
        )
    }

    private static func parseDOSLIST(_ line: String) -> RemoteEntry? {
        // IIS pads `<DIR>` with ten spaces and follows a size with one; more belong to the name.
        let pattern = "^(\\d{2})-(\\d{2})-(\\d{2,4})\\s+(\\d{1,2}:\\d{2})(AM|PM)\\s+(<DIR>(?= {10})|<DIR>|\\d+)(?: {10}|\\s+?)(.+)$"
        guard let match = firstMatch(pattern, in: line), match.count == 8,
              let month = Int(match[1]), let day = Int(match[2]), let yearValue = Int(match[3]) else {
            return nil
        }
        let year = match[3].count == 2 ? (yearValue >= 80 ? 1900 + yearValue : 2000 + yearValue) : yearValue
        let isDirectory = match[6].uppercased() == "<DIR>"
        let size = isDirectory ? nil : UInt64(match[6])
        return RemoteEntry(
            name: match[7],
            isDirectory: isDirectory,
            isSymlink: false,
            size: size,
            modified: dosDate(year: year, month: month, day: day, time: match[4], meridiem: match[5]),
            permissions: nil
        )
    }

    private static func firstMatch(_ pattern: String, in line: String) -> [String]? {
        // The name group must also take the line separators a name can contain (U+2028, U+0085).
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else {
            return nil
        }
        return (0..<match.numberOfRanges).map { index in
            guard let range = Range(match.range(at: index), in: line) else {
                return ""
            }
            return String(line[range])
        }
    }

    private static func parseMLSDDate(_ value: String) -> Date? {
        let base = String(value.prefix(14))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMddHHmmss"
        return formatter.date(from: base)
    }

    private static func unixDate(month: String, day: Int, timeOrYear: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        if timeOrYear.contains(":") {
            formatter.dateFormat = "MMM d HH:mm yyyy"
            return formatter.date(from: "\(month) \(day) \(timeOrYear) \(Calendar.current.component(.year, from: Date()))")
        }
        formatter.dateFormat = "MMM d yyyy"
        return Int(timeOrYear).flatMap { formatter.date(from: "\(month) \(day) \($0)") }
    }

    private static func dosDate(year: Int, month: Int, day: Int, time: String, meridiem: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd h:mm a"
        return formatter.date(from: String(format: "%04d-%02d-%02d %@ %@", year, month, day, time, meridiem))
    }
}

private struct FTPReply {
    let code: Int
    let text: String
    let lines: [String]
}

private struct FTPReplyError: Error {
    let code: Int
    let message: String
    let path: String
}

private struct FTPStreamChunk {
    let data: Data
    let atEOF: Bool
}
