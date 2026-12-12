import CryptoKit
import Darwin
import Foundation

/// SFTP version 3 client using SSH subsystem pipes or an injected byte transport.
public actor SFTPClient: RemoteFileSystem {
    private let profile: RemoteConnectionProfile
    private let transport: any SFTPByteTransport
    private var initialized = false
    private var canonicalInitialPath: String?
    private var supportsPosixRename = false
    /// The extensions the server named in its VERSION packet.
    private var serverExtensions: Set<String> = []
    private var nextRequestID: UInt32 = 1
    private var handles = Set<Data>()
    private var operationInProgress = false
    private var operationWaiters: [CheckedContinuation<Void, Never>] = []

    /// Creates a client that launches `/usr/bin/ssh -s sftp`.
    /// SSH key configuration and the user's known_hosts file are honored.
    public init(profile: RemoteConnectionProfile) {
        self.init(profile: profile, remoteSettings: .init())
    }

    public init(profile: RemoteConnectionProfile, remoteSettings: RemoteSettings,
                credentials: any RemoteCredentialStore = KeychainRemoteCredentialStore(),
                password: String? = nil) {
        self.profile = profile
        let connectSeconds = max(1, Int(remoteSettings.connectTimeout.rounded(.up)))
        self.transport = SFTPProcessTransport(
            executableURL: URL(fileURLWithPath: "/usr/bin/ssh"),
            arguments: Self.sshArguments(profile: profile, connectSeconds: connectSeconds),
            readTimeout: remoteSettings.readTimeout,
            writeTimeout: remoteSettings.writeTimeout,
            password: password,
            profileID: profile.id,
            credentials: credentials
        )
    }

    public static func sshArguments(
        profile: RemoteConnectionProfile,
        connectSeconds: Int,
        knownHostsURL: URL? = nil
    ) -> [String] {
        let knownHostsOption: String
        if let knownHostsURL {
            let escapedPath = knownHostsURL.path
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            knownHostsOption = "UserKnownHostsFile=\"\(escapedPath)\""
        } else {
            knownHostsOption = "UserKnownHostsFile=~/.ssh/known_hosts"
        }
        var arguments = [
            "-s", "-p", String(profile.port),
            "-o", "StrictHostKeyChecking=yes",
            "-o", knownHostsOption,
            "-o", "ConnectTimeout=\(connectSeconds)"
        ]
        if profile.sftpAuthentication == .password {
            arguments += [
                "-o", "BatchMode=no",
                "-o", "PreferredAuthentications=password",
                "-o", "NumberOfPasswordPrompts=1",
                "-o", "PubkeyAuthentication=no"
            ]
        } else {
            arguments += [
                "-o", "BatchMode=yes",
                "-o", "PreferredAuthentications=publickey"
            ]
        }
        arguments += ["-l", profile.username, profile.host, "sftp"]
        return arguments
    }

    /// Creates an SFTP client with an injected packet transport.
    public init(profile: RemoteConnectionProfile, transport: any SFTPByteTransport) {
        self.profile = profile
        self.transport = transport
    }

    /// Lists entries using OPENDIR and READDIR.
    public func list(path: String) async throws -> [RemoteEntry] {
        try await acquireDirectoryOperation()
        defer { releaseOperation() }
        try Task.checkCancellation()
        try await ensureInitialized()
        let remotePath = try resolve(path)
        let handle = try await openDirectory(remotePath)
        do {
            var entries: [RemoteEntry] = []
            while true {
                try Task.checkCancellation()
                let response = try await sendRequest(type: .readDirectory) { packet in
                    packet.putString(handle)
                }
                if response.type == SFTPMessageType.status {
                    let status = try Self.readStatus(response)
                    if status.code == SFTPStatus.eof {
                        break
                    }
                    throw Self.mapStatus(status, path: remotePath)
                }
                guard response.type == SFTPMessageType.name else {
                    throw RemoteFileSystemError.invalidResponse("READDIR returned packet type \(response.type).")
                }
                var reader = SFTPPacketReader(response.payload)
                let count = try reader.readUInt32()
                guard count <= 65_536 else {
                    throw RemoteFileSystemError.invalidResponse("READDIR returned too many entries.")
                }
                for _ in 0..<count {
                    let nameData = try reader.readString()
                    let name = String(decoding: nameData, as: UTF8.self)
                    _ = try reader.readString() // SFTP v3 longname
                    let attributes = try Self.readAttributes(from: &reader)
                    if name == "." || name == ".." {
                        continue
                    }
                    entries.append(Self.entry(name: name, attributes: attributes))
                }
            }
            try await closeHandle(handle)
            return entries
        } catch {
            if error is CancellationError || Task.isCancelled {
                await terminateAfterCancellation(handlesToClose: [handle])
                throw CancellationError()
            }
            await closeHandleAfterFailure(handle)
            throw Self.normalized(error, from: transport, path: remotePath)
        }
    }

    /// Returns file metadata using the SFTP STAT request.
    public func stat(path: String) async throws -> RemoteEntry {
        try await metadata(path: path, requestType: .stat)
    }

    /// Returns link metadata without following a symbolic link using LSTAT.
    public func lstat(path: String) async throws -> RemoteEntry {
        try await metadata(path: path, requestType: .lstat)
    }

    /// Downloads a regular file with bounded, pipelined SFTP READ requests.
    public func download(
        from remotePath: String,
        to localURL: URL,
        conflict: RemoteConflictPolicy = .fail,
        progress: @escaping @Sendable (RemoteTransferProgress) -> Void = { _ in }
    ) async throws -> RemoteTransferOutcome {
        await acquireOperation()
        defer { releaseOperation() }
        try Task.checkCancellation()
        try await ensureInitialized()
        let path = try resolve(remotePath)
        let attributes = try await attributes(path: path, requestType: .stat)
        guard let totalSize = attributes.size else {
            throw RemoteFileSystemError.invalidResponse("SFTP STAT did not report the file size.")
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
            case .skip: return .skipped
            case .fail: throw RemoteFileSystemError.conflict(destination.path)
            case .replace: break
            }
        }
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".wscommander-download-\(UUID().uuidString)")
        var outputDescriptor = open(staging.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard outputDescriptor >= 0 else {
            throw RemoteFileSystemError.io(String(cString: strerror(errno)))
        }
        // The staged file as it was created: only that file is published or removed under its name.
        let created = StagedEntry.identity(of: outputDescriptor)
        StagedEntry.created(created)
        var complete = false
        defer {
            if outputDescriptor >= 0 { _ = close(outputDescriptor) }
            if !complete { _ = StagedEntry.remove(staging, created: created) }
        }

        let handle = try await openFile(path, flags: SFTPOpenFlags.read)
        do {
            let descriptor = outputDescriptor
            try await readFile(handle: handle, path: remotePath, size: totalSize, progress: progress) { data, offset in
                try Self.pwriteAll(descriptor, data: data, offset: offset)
            }
            try Task.checkCancellation()
            try await closeHandle(handle)
            var stagedInfo = Darwin.stat()
            guard fstat(outputDescriptor, &stagedInfo) == 0,
                  UInt64(max(0, stagedInfo.st_size)) == totalSize else {
                throw RemoteFileSystemError.io("SFTP download size did not match the remote file size.")
            }
            guard fsync(outputDescriptor) == 0 else {
                throw RemoteFileSystemError.io(String(cString: strerror(errno)))
            }
            guard close(outputDescriptor) == 0 else {
                outputDescriptor = -1
                throw RemoteFileSystemError.io(String(cString: strerror(errno)))
            }
            outputDescriptor = -1
            complete = true
            try RemoteDownload.publish(staging, created: created, as: destination, replacing: existing)
            if totalSize == 0 { progress(RemoteTransferProgress(path: remotePath, bytesTransferred: 0, totalBytes: 0)) }
            return .completed
        } catch {
            // A partial download is removed; when it cannot be, the error says where it remains.
            if error is CancellationError || Task.isCancelled {
                await terminateAfterCancellation(handlesToClose: [handle])
                throw complete ? CancellationError() : LocalFileOperations.discarding(staging, created: created, after: CancellationError())
            }
            await closeHandleAfterFailure(handle)
            let failure = Self.normalized(error, from: transport, path: remotePath)
            throw complete ? failure : LocalFileOperations.discarding(staging, created: created, after: failure)
        }
    }

    /// Uploads a regular file with bounded, pipelined SFTP WRITE requests.
    public func upload(
        from localURL: URL,
        to remotePath: String,
        conflict: RemoteConflictPolicy = .fail,
        progress: @escaping @Sendable (RemoteTransferProgress) -> Void = { _ in }
    ) async throws -> RemoteTransferOutcome {
        await acquireOperation()
        defer { releaseOperation() }
        try Task.checkCancellation()
        try await ensureInitialized()
        let path = try resolve(remotePath)
        let sourceDescriptor = try Self.openRegularFile(localURL)
        defer { _ = close(sourceDescriptor) }
        try StagedEntry.requireDelivered(sourceDescriptor, at: localURL.path)
        var sourceInfo = Darwin.stat()
        guard fstat(sourceDescriptor, &sourceInfo) == 0 else {
            throw RemoteFileSystemError.io(String(cString: strerror(errno)))
        }
        let size = UInt64(max(0, sourceInfo.st_size))

        let existingAttributes: SFTPFileAttributes?
        do {
            existingAttributes = try await attributes(path: path, requestType: .lstat)
        } catch RemoteFileSystemError.notFound {
            existingAttributes = nil
        }
        if let existingAttributes {
            if existingAttributes.isSymlink || existingAttributes.isDirectory {
                throw RemoteFileSystemError.conflict(path)
            }
            switch conflict {
            case .skip:
                return .skipped
            case .fail:
                throw RemoteFileSystemError.conflict(path)
            case .replace:
                // Refused before anything is sent where the server cannot replace a file safely.
                guard canReplaceFiles else { throw RemoteFileSystemError.replacementUnsupported(path) }
            }
        }

        let edit: EditReplacement?
        if let before = RemoteEditUpload.replacing {
            guard conflict == .replace, let original = existingAttributes,
                  let mode = original.permissions, mode & ~0o777 == UInt32(S_IFREG),
                  original.owner != nil, original.group != nil else {
                throw RemoteFileSystemError.permissionDenied(path)
            }
            if let approved = RemoteEditUpload.active?.approvedEntry,
               Self.entry(name: approved.name, attributes: original) != approved {
                throw RemoteFileSystemError.conflict(path)
            }
            edit = EditReplacement(before: before, original: original, mode: mode & 0o777)
        } else {
            edit = nil
        }

        // The turn on the connection and the lookup took their time: an automation API
        // operation that lost its permission meanwhile does not begin this file. It is asked
        // directly before every attempt to create the staged file.
        let (stagingPath, handle) = try await exclusively(replacing: path, before: { try OperationAuthority.current?.requireFileChanges() }) { candidate in
            try await self.openFile(candidate, flags: SFTPOpenFlags.write | SFTPOpenFlags.create | SFTPOpenFlags.exclusive,
                                    privateFile: edit != nil)
        }
        /// True once the server took the last byte: the staged file then holds the whole file.
        var arrived = false
        var publishedEdit = false
        do {
            if let edit {
                try await verifyEditHandle(handle, path: stagingPath, edit: edit, mode: 0o600)
            }
            try await writeFile(
                handle: handle,
                path: remotePath,
                size: size,
                sourceDescriptor: sourceDescriptor,
                progress: progress
            )
            try Task.checkCancellation()
            if let edit {
                arrived = true
                try await commitEdit(edit, handle: handle, stage: stagingPath, destination: path,
                                     sentFrom: localURL, published: &publishedEdit)
            } else {
                try await closeHandle(handle)
                arrived = true
                try await commitUploadedFile(stagingPath: stagingPath, destination: path,
                                             replacingExisting: existingAttributes != nil, sentFrom: localURL)
            }
            if size == 0 { progress(RemoteTransferProgress(path: remotePath, bytesTransferred: 0, totalBytes: 0)) }
            return .completed
        } catch {
            // A staged upload that is not published is deleted, while its name still holds what
            // this upload sent. What stays on the server is named in the error, also for a
            // cancelled upload: something under the staged name, a file that was set aside, and
            // where the upload may be when a rename was not answered.
            if error is CancellationError || Task.isCancelled {
                await terminateAfterCancellation(handlesToClose: [handle])
            } else {
                await closeHandleAfterFailure(handle)
            }
            // After a successful rename the old staging name is free for someone else to use.
            let cleanup = publishedEdit ? nil : await discardStagedUpload(stagingPath, sentFrom: localURL, arrived: arrived)
            throw RemoteFileSystemError.endingUpload(error, cleanup: cleanup, stagedPath: stagingPath) {
                Self.normalized($0, from: transport, path: remotePath)
            }
        }
    }

    /// Puts an entry next to `path` under a staged name, with `create`, a request that refuses a
    /// name that is in use. The server answers a taken name, and a path that is too long, with
    /// the same general failure, so after one the next name is tried (`StagingName`). Each
    /// answer is a wait: `before` runs directly before every attempt.
    private func exclusively<T>(replacing path: String, before: () throws -> Void,
                                _ create: (String) async throws -> T) async throws -> (path: String, value: T) {
        var refusal: Error = RemoteFileSystemError.conflict(path)
        for name in StagingName.exclusiveCandidates(replacing: (path as NSString).lastPathComponent) {
            let candidate = StagingName.sibling(ofRemotePath: path, named: name)
            do {
                try before()
                return (candidate, try await create(candidate))
            } catch RemoteFileSystemError.io(let reason) {
                refusal = RemoteFileSystemError.io(reason)
            }
        }
        throw refusal
    }

    /// Creates a remote directory with MKDIR.
    public func makeDirectory(path: String) async throws {
        await acquireOperation()
        defer { releaseOperation() }
        try Task.checkCancellation()
        try await ensureInitialized()
        let remotePath = try resolve(path)
        // After the wait for the connection: an automation API operation's permission.
        try OperationAuthority.current?.requireFileChanges()
        let response = try await sendRequest(type: .makeDirectory) { packet in
            packet.putString(remotePath)
            packet.putEmptyAttributes()
        }
        try Self.requireSuccess(response, path: remotePath)
    }

    /// Removes a remote file or an empty directory.
    public func delete(path: String, isDirectory: Bool) async throws {
        await acquireOperation()
        defer { releaseOperation() }
        try Task.checkCancellation()
        try await ensureInitialized()
        let remotePath = try resolve(path)
        let type: SFTPRequestType = isDirectory ? .removeDirectory : .remove
        // After the wait for the connection: an automation API operation's permission.
        try OperationAuthority.current?.requireRemoval()
        let response = try await sendRequest(type: type) { packet in
            packet.putString(remotePath)
        }
        try Self.requireSuccess(response, path: remotePath)
    }

    /// Renames a remote path without replacing an existing destination.
    public func rename(from sourcePath: String, to destinationPath: String) async throws {
        try await acquireDirectoryOperation()
        defer { releaseOperation() }
        try Task.checkCancellation()
        try await ensureInitialized()
        let source = try resolve(sourcePath)
        let destination = try resolve(destinationPath)
        do {
            _ = try await attributes(path: destination, requestType: .lstat)
            throw RemoteFileSystemError.conflict(destination)
        } catch RemoteFileSystemError.notFound {
            // The destination does not exist; continue with the SFTP v3 RENAME request.
        }
        // After the lookup: an automation API operation's permission, directly before the request.
        try OperationAuthority.current?.requireFileChanges()
        do {
            try await renameRemote(source, to: destination)
        } catch let unanswered as UnansweredRename {
            throw unanswered.reported(Self.normalized(unanswered.failure, from: transport, path: destinationPath))
        }
    }

    /// Whether the server names an extension that computes a digest of a file (`check-file`,
    /// `md5-hash`). OpenSSH's server names neither.
    private var namesDigest: Bool {
        serverExtensions.contains("check-file") || serverExtensions.contains("md5-hash")
    }

    /// Whether an upload can replace a file on this server.
    ///
    /// With `posix-rename@openssh.com` the staged upload takes the name in one request, and
    /// the old file is never without its name. Without it the old file is renamed aside first,
    /// and the staged upload is renamed to the name afterwards, by its path. Only a digest the
    /// server computes for that path, asked for directly before the rename, shows that the
    /// path still holds the upload. So a server that has neither the extension nor a digest
    /// (`check-file`, `md5-hash`) gets no replacing upload: it is refused before anything is sent.
    private var canReplaceFiles: Bool { supportsPosixRename || namesDigest }

    /// See `canReplaceFiles`. True when the connection cannot be made: the upload then fails with that.
    public func canReplaceUploadedFile() async -> Bool {
        await acquireOperation()
        defer { releaseOperation() }
        guard (try? await ensureInitialized()) != nil else { return true }
        return canReplaceFiles
    }

    /// Whether the server offers `posix-rename@openssh.com`, the only SFTP request that replaces
    /// an existing file in one atomic step.
    public func canRenameReplacingFile() async -> Bool {
        guard (try? await acquireDirectoryOperation()) != nil else { return false }
        defer { releaseOperation() }
        guard (try? await ensureInitialized()) != nil else { return false }
        return supportsPosixRename
    }

    /// Renames a file onto an existing file with `posix-rename@openssh.com`. Nothing is deleted
    /// first, a folder on either side is refused, and a server without the extension is refused.
    public func renameReplacingFile(from sourcePath: String, to destinationPath: String) async throws {
        try await acquireDirectoryOperation()
        defer { releaseOperation() }
        try Task.checkCancellation()
        try await ensureInitialized()
        let source = try resolve(sourcePath)
        let destination = try resolve(destinationPath)
        guard supportsPosixRename, source != destination,
              try await !attributes(path: source, requestType: .lstat).isDirectory else {
            throw RemoteFileSystemError.conflict(destination)
        }
        do {
            guard try await !attributes(path: destination, requestType: .lstat).isDirectory else {
                throw RemoteFileSystemError.conflict(destination)
            }
        } catch RemoteFileSystemError.notFound {
            // The destination went away; the rename no longer replaces anything.
        }
        // After the lookups, directly before the request: an automation API operation must
        // still be allowed to change files, and to replace this file on the answer it has.
        try OperationAuthority.confirmReplacement(of: destinationPath)
        do {
            try await renameRemote(source, to: destination, usePosixOverwrite: true)
        } catch let unanswered as UnansweredRename {
            throw unanswered.reported(Self.normalized(unanswered.failure, from: transport, path: destinationPath))
        }
    }

    /// Reads the remote file with the same pipelined requests as a download and compares each
    /// piece with the local file as it arrives. Nothing is stored; the first difference ends it.
    public func content(of remotePath: String, equals localURL: URL) async throws -> Bool {
        await acquireOperation()
        defer { releaseOperation() }
        try Task.checkCancellation()
        try await ensureInitialized()
        let path = try resolve(remotePath)
        return try await compareContents(path, equals: localURL)
    }

    private func compareContents(_ remotePath: String, equals localURL: URL) async throws -> Bool {
        let path = remotePath
        let attributes = try await attributes(path: path, requestType: .stat)
        guard let totalSize = attributes.size else {
            throw RemoteFileSystemError.invalidResponse("SFTP STAT did not report the file size.")
        }
        let local = try LocalComparison(localURL)
        defer { local.close() }
        guard local.size == totalSize, !attributes.isDirectory else { return false }
        let handle = try await openFile(path, flags: SFTPOpenFlags.read)
        do {
            var equal = true
            try await readFile(handle: handle, path: remotePath, size: totalSize, progress: { _ in }) { data, offset in
                if equal, try !local.has(data, at: offset) {
                    // Drain replies on an edit mismatch so a displaced file can be
                    // restored on this connection, without reopening the transport.
                    guard RemoteEditUpload.replacing != nil else { throw ContentDiffers() }
                    equal = false
                }
            }
            try Task.checkCancellation()
            try await closeHandle(handle)
            return equal
        } catch {
            if error is CancellationError || Task.isCancelled {
                await terminateAfterCancellation(handlesToClose: [handle])
                throw CancellationError()
            }
            // Answers to requests that are still outstanding would be taken for later replies.
            if error is ContentDiffers {
                await terminateAfterCancellation(handlesToClose: [handle])
                return false
            }
            await closeHandleAfterFailure(handle)
            throw Self.normalized(error, from: transport, path: remotePath)
        }
    }

    private struct ContentDiffers: Error {}

    /// A cryptographic digest of the whole file computed by the server, through the `check-file`
    /// or the `md5-hash` extension (draft-ietf-secsh-filexfer-extensions), where the server
    /// names one in its VERSION packet. OpenSSH's server has neither. A reply that is not a
    /// single digest of an algorithm that was asked for counts as none. `crc32` is not asked
    /// for, and a server that answers with it anyway has given no digest (`RemoteContentDigest`).
    public func contentDigest(of path: String) async throws -> RemoteContentDigest? {
        await acquireOperation()
        defer { releaseOperation() }
        try Task.checkCancellation()
        try await ensureInitialized()
        return try await serverDigest(of: try resolve(path))
    }

    /// `contentDigest` for a caller that has its turn on the connection.
    private func serverDigest(of remotePath: String) async throws -> RemoteContentDigest? {
        do {
            if serverExtensions.contains("check-file") {
                // One hash over the whole file: offset 0, length 0 (to the end), block size 0.
                let names: [(String, ChecksumAlgorithm)] = [("sha256", .sha256), ("sha512", .sha512), ("sha384", .sha384),
                                                             ("sha1", .sha1), ("md5", .md5)]
                let response = try await sendExtendedRequest("check-file-name") { packet in
                    packet.putString(remotePath)
                    packet.putString(names.map(\.0).joined(separator: ","))
                    packet.putUInt64(0)
                    packet.putUInt64(0)
                    packet.putUInt32(0)
                }
                if response.type == SFTPMessageType.extendedReply {
                    var reader = SFTPPacketReader(response.payload)
                    let kind = String(decoding: try reader.readString(), as: UTF8.self)
                    let used = String(decoding: try reader.readString(), as: UTF8.self).lowercased()
                    if kind == "check-file", let algorithm = names.first(where: { $0.0 == used })?.1,
                       let digest = RemoteContentDigest(algorithm: algorithm, bytes: reader.remaining) {
                        return digest
                    }
                }
            }
            if serverExtensions.contains("md5-hash") {
                // Offset 0 and length 0 are the whole file; an empty quick-check hash skips that check.
                let response = try await sendExtendedRequest("md5-hash") { packet in
                    packet.putString(remotePath)
                    packet.putUInt64(0)
                    packet.putUInt64(0)
                    packet.putString(Data())
                }
                if response.type == SFTPMessageType.extendedReply {
                    var reader = SFTPPacketReader(response.payload)
                    let kind = String(decoding: try reader.readString(), as: UTF8.self)
                    if kind == "md5-hash", let digest = RemoteContentDigest(algorithm: .md5, bytes: try reader.readString()) {
                        return digest
                    }
                }
            }
            return nil
        } catch RemoteFileSystemError.invalidResponse {
            // A reply this client cannot read is no digest; the caller reads the file instead.
            return nil
        } catch {
            throw Self.normalized(error, from: transport, path: remotePath)
        }
    }

    private func sendExtendedRequest(_ name: String, encode: (inout SFTPPacketBuilder) -> Void) async throws -> SFTPPacket {
        let requestID = allocateRequestID()
        var packet = SFTPPacketBuilder(type: SFTPMessageType.extended, id: requestID)
        packet.putString(name)
        encode(&packet)
        try await transport.writePacket(packet.packet())
        let response = try await transport.readPacket()
        guard response.id == requestID else {
            throw RemoteFileSystemError.invalidResponse("SFTP response request id did not match.")
        }
        return response
    }

    /// Resolves a path with SFTP REALPATH.
    public func realPath(path: String) async throws -> String {
        await acquireOperation()
        defer { releaseOperation() }
        try Task.checkCancellation()
        try await ensureInitialized()
        let remotePath = try resolve(path)
        return try await realPathRequest(remotePath)
    }

    /// Closes outstanding handles and terminates the owned SSH process group.
    public func disconnect() async {
        await acquireOperation()
        defer { releaseOperation() }
        await closeOutstandingHandles()
        await transport.close()
        initialized = false
        canonicalInitialPath = nil
        supportsPosixRename = false
    }

    private func ensureInitialized() async throws {
        guard !initialized else {
            return
        }
        guard profile.protocolKind == .sftp else {
            throw RemoteFileSystemError.unsupported(String(localized: "The profile does not select SFTP.", bundle: .main, comment: "SFTP error."))
        }
        do {
            try await transport.start()
            var initPacket = SFTPPacketBuilder(type: SFTPMessageType.initialize)
            initPacket.putUInt32(3)
            try await transport.writePacket(initPacket.packet())
            let versionPacket = try await transport.readPacket()
            guard versionPacket.type == SFTPMessageType.version else {
                throw RemoteFileSystemError.invalidResponse("Expected SFTP VERSION.")
            }
            var versionReader = SFTPPacketReader(versionPacket.payload)
            let version = try versionReader.readUInt32()
            guard version == 3 else {
                throw RemoteFileSystemError.unsupported("SFTP version \(version) is not supported.")
            }
            serverExtensions = []
            while versionReader.hasRemaining {
                let extensionName = String(decoding: try versionReader.readString(), as: UTF8.self)
                _ = try versionReader.readString()
                serverExtensions.insert(extensionName)
                if extensionName == "posix-rename@openssh.com" {
                    supportsPosixRename = true
                }
            }
            canonicalInitialPath = try await realPathRequest(profile.initialPath)
            initialized = true
        } catch {
            let diagnostic = transport.stderrText
            await transport.close()
            if let mapped = SSHHostKeySupport.mapSSHFailure(diagnostic, host: profile.host, port: profile.port) {
                throw mapped
            }
            throw Self.normalized(error, from: transport, path: profile.host)
        }
    }

    private func resolve(_ path: String) throws -> String {
        let value: String
        if path.isEmpty {
            value = canonicalInitialPath ?? profile.initialPath
        } else if path.hasPrefix("/") {
            value = path
        } else {
            let base = canonicalInitialPath ?? profile.initialPath
            value = (base as NSString).appendingPathComponent(path)
        }
        guard !value.contains("\0") else {
            throw RemoteFileSystemError.invalidResponse("SFTP path contains a NUL byte.")
        }
        return value
    }

    private func realPathRequest(_ path: String) async throws -> String {
        let response = try await sendRequest(type: .realPath) { packet in
            packet.putString(path)
        }
        guard response.type == SFTPMessageType.name else {
            try Self.requireSuccess(response, path: path)
            throw RemoteFileSystemError.invalidResponse("REALPATH did not return a name packet.")
        }
        var reader = SFTPPacketReader(response.payload)
        let count = try reader.readUInt32()
        guard count > 0 else {
            throw RemoteFileSystemError.invalidResponse("REALPATH returned no canonical path.")
        }
        let canonical = try reader.readString()
        _ = try reader.readString()
        _ = try Self.readAttributes(from: &reader)
        return String(decoding: canonical, as: UTF8.self)
    }

    private func metadata(path: String, requestType: SFTPRequestType) async throws -> RemoteEntry {
        await acquireOperation()
        defer { releaseOperation() }
        try Task.checkCancellation()
        try await ensureInitialized()
        let remotePath = try resolve(path)
        let attributes = try await attributes(path: remotePath, requestType: requestType)
        return Self.entry(name: (remotePath as NSString).lastPathComponent, attributes: attributes)
    }

    private func attributes(path: String, requestType: SFTPRequestType) async throws -> SFTPFileAttributes {
        let response = try await sendRequest(type: requestType) { packet in
            packet.putString(path)
        }
        guard response.type == SFTPMessageType.attributes else {
            try Self.requireSuccess(response, path: path)
            throw RemoteFileSystemError.invalidResponse("STAT did not return attributes.")
        }
        var reader = SFTPPacketReader(response.payload)
        return try Self.readAttributes(from: &reader)
    }

    private func openDirectory(_ path: String) async throws -> Data {
        let response = try await sendRequest(type: .openDirectory) { packet in
            packet.putString(path)
        }
        let handle = try Self.readHandle(response, path: path)
        handles.insert(handle)
        return handle
    }

    private func openFile(_ path: String, flags: UInt32, privateFile: Bool = false) async throws -> Data {
        let response = try await sendRequest(type: .open) { packet in
            packet.putString(path)
            packet.putUInt32(flags)
            if privateFile {
                packet.putUInt32(SFTPAttributeFlags.permissions)
                packet.putUInt32(0o600)
            } else {
                packet.putEmptyAttributes()
            }
        }
        let handle = try Self.readHandle(response, path: path)
        handles.insert(handle)
        return handle
    }

    private func closeHandle(_ handle: Data) async throws {
        let response = try await sendRequest(type: .close) { packet in
            packet.putString(handle)
        }
        try Self.requireSuccess(response, path: "handle")
        handles.remove(handle)
    }

    private func closeHandleWithoutWaiting(_ handle: Data) async {
        var builder = SFTPPacketBuilder(type: SFTPMessageType.close, id: allocateRequestID())
        builder.putString(handle)
        try? await transport.writePacket(builder.packet())
        handles.remove(handle)
    }
    private func closeHandleAfterFailure(_ handle: Data) async {
        guard handles.contains(handle) else { return }
        do {
            try await closeHandle(handle)
        } catch {
            await transport.close()
            initialized = false
            canonicalInitialPath = nil
            supportsPosixRename = false
        }
    }

    private func closeOutstandingHandles() async {
        let handlesToClose = Array(handles)
        for handle in handlesToClose {
            await closeHandleWithoutWaiting(handle)
        }
        handles.removeAll()
    }

    private func terminateAfterCancellation(handlesToClose: [Data]) async {
        for handle in handlesToClose {
            await closeHandleWithoutWaiting(handle)
        }
        await closeOutstandingHandles()
        await transport.close()
        initialized = false
        canonicalInitialPath = nil
    }

    /// Reads `size` bytes of an open file with pipelined requests and hands each piece, with
    /// its offset, to `receive`; pieces can arrive out of order.
    private func readFile(
        handle: Data,
        path: String,
        size: UInt64,
        progress: @escaping @Sendable (RemoteTransferProgress) -> Void,
        receive: (Data, UInt64) throws -> Void
    ) async throws {
        let chunkSize: UInt32 = 64 * 1024
        let maximumOutstanding = 32
        var nextOffset: UInt64 = 0
        var bytesReceived: UInt64 = 0
        var pending: [UInt32: (offset: UInt64, requested: UInt32)] = [:]

        while nextOffset < size || !pending.isEmpty {
            try Task.checkCancellation()
            while nextOffset < size && pending.count < maximumOutstanding {
                let length = UInt32(min(UInt64(chunkSize), size - nextOffset))
                let offset = nextOffset
                let requestID = try await sendRequestPacket(type: .read) { packet in
                    packet.putString(handle)
                    packet.putUInt64(offset)
                    packet.putUInt32(length)
                }
                pending[requestID] = (offset, length)
                nextOffset += UInt64(length)
            }

            let response = try await transport.readPacket()
            guard let requestID = response.id,
                  let request = pending.removeValue(forKey: requestID) else {
                throw RemoteFileSystemError.invalidResponse("READ response had an unknown request id.")
            }
            guard response.type == SFTPMessageType.data else {
                try Self.requireSuccess(response, path: path, allowEOF: true)
                continue
            }
            var reader = SFTPPacketReader(response.payload)
            let data = try reader.readString()
            guard !data.isEmpty, data.count <= Int(request.requested) else {
                throw RemoteFileSystemError.invalidResponse("SFTP READ returned an invalid data length.")
            }
            try receive(data, request.offset)
            bytesReceived += UInt64(data.count)
            progress(RemoteTransferProgress(
                path: path,
                bytesTransferred: bytesReceived,
                totalBytes: size
            ))
        }
        guard bytesReceived == size else {
            throw RemoteFileSystemError.connectionLost("SFTP file ended before its STAT size.")
        }
    }

    private func writeFile(
        handle: Data,
        path: String,
        size: UInt64,
        sourceDescriptor: Int32,
        progress: @escaping @Sendable (RemoteTransferProgress) -> Void
    ) async throws {
        let chunkSize = 64 * 1024
        let maximumOutstanding = 32
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { buffer.deallocate() }
        var nextOffset: UInt64 = 0
        var bytesWritten: UInt64 = 0
        var pending: [UInt32: UInt32] = [:]

        while nextOffset < size || !pending.isEmpty {
            try Task.checkCancellation()
            while nextOffset < size && pending.count < maximumOutstanding {
                let requested = Int(min(UInt64(chunkSize), size - nextOffset))
                let data = try Self.preadChunk(sourceDescriptor, into: buffer, count: requested, offset: nextOffset)
                guard data > 0 else {
                    throw RemoteFileSystemError.io("Local upload file ended before its recorded size.")
                }
                let offset = nextOffset
                let length = UInt32(data)
                let payload = Data(bytes: buffer, count: data)
                let requestID = try await sendRequestPacket(type: .write) { packet in
                    packet.putString(handle)
                    packet.putUInt64(offset)
                    packet.putString(payload)
                }
                pending[requestID] = length
                nextOffset += UInt64(data)
            }

            let response = try await transport.readPacket()
            guard let requestID = response.id,
                  let length = pending.removeValue(forKey: requestID) else {
                throw RemoteFileSystemError.invalidResponse("WRITE response had an unknown request id.")
            }
            try Self.requireSuccess(response, path: path)
            bytesWritten += UInt64(length)
            progress(RemoteTransferProgress(
                path: path,
                bytesTransferred: bytesWritten,
                totalBytes: size
            ))
        }
    }

    private func sendRequest(
        type: SFTPRequestType,
        encode: (inout SFTPPacketBuilder) -> Void
    ) async throws -> SFTPPacket {
        let requestID = try await sendRequestPacket(type: type, encode: encode)
        let response = try await transport.readPacket()
        guard response.id == requestID else {
            throw RemoteFileSystemError.invalidResponse("SFTP response request id did not match.")
        }
        return response
    }

    private func sendRequestPacket(
        type: SFTPRequestType,
        encode: (inout SFTPPacketBuilder) -> Void
    ) async throws -> UInt32 {
        let requestID = allocateRequestID()
        var packet = SFTPPacketBuilder(type: type.rawValue, id: requestID)
        encode(&packet)
        try await transport.writePacket(packet.packet())
        return requestID
    }

    private func allocateRequestID() -> UInt32 {
        defer { nextRequestID &+= 1 }
        return nextRequestID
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

    private static func readHandle(_ packet: SFTPPacket, path: String) throws -> Data {
        guard packet.type == SFTPMessageType.handle else {
            try requireSuccess(packet, path: path)
            throw RemoteFileSystemError.invalidResponse("SFTP OPEN did not return a handle.")
        }
        var reader = SFTPPacketReader(packet.payload)
        return try reader.readString()
    }

    private static func readAttributes(from reader: inout SFTPPacketReader) throws -> SFTPFileAttributes {
        let flags = try reader.readUInt32()
        let size = flags & SFTPAttributeFlags.size != 0 ? try reader.readUInt64() : nil
        let owner = flags & SFTPAttributeFlags.uidGid != 0 ? try reader.readUInt32() : nil
        let group = flags & SFTPAttributeFlags.uidGid != 0 ? try reader.readUInt32() : nil
        let permissions = flags & SFTPAttributeFlags.permissions != 0 ? try reader.readUInt32() : nil
        var modified: Date?
        if flags & SFTPAttributeFlags.accessModifyTime != 0 {
            _ = try reader.readUInt32()
            let seconds = try reader.readUInt32()
            modified = Date(timeIntervalSince1970: TimeInterval(seconds))
        }
        if flags & SFTPAttributeFlags.extended != 0 {
            let count = try reader.readUInt32()
            guard count <= 4096 else {
                throw RemoteFileSystemError.invalidResponse("SFTP attributes contain too many extensions.")
            }
            for _ in 0..<count {
                _ = try reader.readString()
                _ = try reader.readString()
            }
        }
        return SFTPFileAttributes(size: size, owner: owner, group: group, permissions: permissions, modified: modified)
    }

    private static func entry(name: String, attributes: SFTPFileAttributes) -> RemoteEntry {
        let mode = attributes.permissions ?? 0
        let fileType = mode & UInt32(S_IFMT)
        let isDirectory = fileType == UInt32(S_IFDIR)
        let isSymlink = fileType == UInt32(S_IFLNK)
        let permissionString = attributes.permissions.map { String($0 & 0o7777, radix: 8) }
        return RemoteEntry(
            name: name,
            isDirectory: isDirectory,
            isSymlink: isSymlink,
            size: attributes.size,
            modified: attributes.modified,
            permissions: permissionString
        )
    }

    private static func readStatus(_ packet: SFTPPacket) throws -> SFTPStatus {
        guard packet.type == SFTPMessageType.status else {
            throw RemoteFileSystemError.invalidResponse("Expected an SFTP STATUS packet.")
        }
        var reader = SFTPPacketReader(packet.payload)
        let code = try reader.readUInt32()
        let message = String(decoding: try reader.readString(), as: UTF8.self)
        _ = try reader.readString() // language tag
        return SFTPStatus(code: code, message: message)
    }

    private static func requireSuccess(
        _ packet: SFTPPacket,
        path: String,
        allowEOF: Bool = false
    ) throws {
        let status = try readStatus(packet)
        if status.code == SFTPStatus.ok || (allowEOF && status.code == SFTPStatus.eof) {
            return
        }
        throw mapStatus(status, path: path)
    }

    private static func mapStatus(_ status: SFTPStatus, path: String) -> RemoteFileSystemError {
        switch status.code {
        case SFTPStatus.noSuchFile:
            return .notFound(path)
        case SFTPStatus.permissionDenied:
            return .permissionDenied(path)
        case SFTPStatus.noConnection, SFTPStatus.connectionLost:
            return .connectionLost(status.message)
        case SFTPStatus.operationUnsupported:
            return .unsupported(status.message)
        default:
            return .io("SFTP status \(status.code) for \(path): \(status.message)")
        }
    }

    private static func normalized(
        _ error: Error,
        from transport: any SFTPByteTransport,
        path: String
    ) -> Error {
        if error is CancellationError || error is OperationAuthority.Revoked || error is OperationAuthority.AnswerWithdrawn {
            return error
        }
        if let unanswered = error as? UnansweredRename {
            return unanswered.reported(normalized(unanswered.failure, from: transport, path: path))
        }
        if let reason = processLaunchFailureReason(error) {
            return RemoteFileSystemError.processLaunchFailed(reason)
        }
        let reason: String
        if let remoteError = error as? RemoteFileSystemError {
            if case .connectionLost(let message) = remoteError {
                let diagnostic = transport.stderrText
                reason = diagnostic.isEmpty ? message : diagnostic
            } else {
                return remoteError
            }
        } else {
            let diagnostic = transport.stderrText
            reason = diagnostic.isEmpty ? error.localizedDescription : diagnostic
        }
        let lowercased = reason.lowercased()
        if lowercased.contains("host key verification failed")
            || lowercased.contains("remote host identification has changed") {
            return RemoteFileSystemError.hostKeyRejected(reason)
        }
        if lowercased.contains("permission denied") || lowercased.contains("authentication failed") {
            return RemoteFileSystemError.authenticationFailed
        }
        return RemoteFileSystemError.connectionLost(reason.isEmpty ? path : reason)
    }

    fileprivate static func processLaunchFailureReason(_ error: Error) -> String? {
        if let remoteError = error as? RemoteFileSystemError,
           case .processLaunchFailed(let reason) = remoteError {
            return reason
        }
        if let runnerError = error as? ProcessGroupRunnerError,
           case .launch(let reason) = runnerError {
            return reason
        }
        let cocoaError = error as NSError
        guard cocoaError.domain == NSCocoaErrorDomain,
              cocoaError.code == CocoaError.Code.executableLoad.rawValue else { return nil }
        guard let underlying = cocoaError.userInfo[NSUnderlyingErrorKey] as? NSError else {
            return cocoaError.localizedDescription
        }
        let errno = underlying.domain == NSPOSIXErrorDomain ? " (errno \(underlying.code))" : ""
        return "\(cocoaError.localizedDescription): \(underlying.localizedDescription)\(errno)"
    }

    private static func openRegularFile(_ url: URL) throws -> Int32 {
        var original = Darwin.stat()
        guard Darwin.lstat(url.path, &original) == 0 else {
            throw RemoteFileSystemError.io(String(cString: strerror(errno)))
        }
        guard (original.st_mode & S_IFMT) == S_IFREG else {
            throw RemoteFileSystemError.permissionDenied(url.path)
        }
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard descriptor >= 0 else {
            throw RemoteFileSystemError.io(String(cString: strerror(errno)))
        }
        var opened = Darwin.stat()
        guard fstat(descriptor, &opened) == 0,
              opened.st_dev == original.st_dev,
              opened.st_ino == original.st_ino else {
            _ = close(descriptor)
            throw RemoteFileSystemError.permissionDenied(url.path)
        }
        return descriptor
    }

    /// What shows that a staged name holds what the upload sent, where the server gives no
    /// digest of it. A digest the server does give is always compared (`isStagedUpload`).
    private enum StagedEvidence {
        /// Nothing else: a name the server gives no digest for is not shown to hold the upload.
        case digest
        /// Nothing is compared. An upload to a name that was unused publishes its staged file
        /// as it is: it replaces nothing, and reading it back would send every file twice.
        case digestIfOffered
        /// The file is read back and compared byte for byte. A swap of the staged name after
        /// that comparison's handle was opened is not seen: the accepted residual of a
        /// replacement, and of a cleanup, on a server without digests.
        case digestOrReadBack
    }

    private struct EditReplacement {
        let before: URL
        let original: SFTPFileAttributes
        let mode: UInt32

        func matches(_ attributes: SFTPFileAttributes, mode: UInt32) -> Bool {
            attributes.permissions == UInt32(S_IFREG) | mode &&
                attributes.owner == original.owner && attributes.group == original.group
        }
    }

    private func verifyEditHandle(_ handle: Data, path: String, edit: EditReplacement, mode: UInt32) async throws {
        let response = try await sendRequest(type: .fstat) { $0.putString(handle) }
        var reader = SFTPPacketReader(response.payload)
        guard response.type == SFTPMessageType.attributes,
              edit.matches(try Self.readAttributes(from: &reader), mode: mode) else {
            throw RemoteFileSystemError.permissionDenied(path)
        }
    }

    /// READ describes an open handle, not necessarily the file still under the name.
    /// Only a digest of the name is sufficient evidence for removing a displaced file.
    @discardableResult
    private func verifyOriginal(_ edit: EditReplacement, at path: String) async throws -> Bool {
        guard try await attributes(path: path, requestType: .lstat) == edit.original,
              try await compareContents(path, equals: edit.before),
              try await attributes(path: path, requestType: .lstat) == edit.original else {
            throw RemoteFileSystemError.conflict(path)
        }
        if let digest = try await serverDigest(of: path) {
            guard try digest.matches(edit.before) else { throw RemoteFileSystemError.conflict(path) }
            return true
        }
        guard supportsPosixRename else { throw RemoteFileSystemError.replacementUnsupported(path) }
        return false
    }

    /// The entry claimed by RENAME can be newer than the approved version. Record
    /// what was actually displaced, so rollback can return that newer version too.
    private struct DisplacedEdit: Equatable {
        let attributes: SFTPFileAttributes
        let sha256: RemoteContentDigest
        let serverDigest: RemoteContentDigest?
    }

    private func displacedEdit(at path: String) async throws -> DisplacedEdit {
        let start = try await attributes(path: path, requestType: .lstat)
        guard let mode = start.permissions, mode & UInt32(S_IFMT) == UInt32(S_IFREG),
              let size = start.size, size <= TextDocumentCodec.maximumEditableFileSize else {
            throw RemoteFileSystemError.conflict(path)
        }
        let handle = try await openFile(path, flags: SFTPOpenFlags.read)
        // Pipelined replies may arrive out of order. Bound this snapshot by the editor limit.
        var data = Data(count: Int(size))
        do {
            try await readFile(handle: handle, path: path, size: size, progress: { _ in }) { chunk, offset in
                data.replaceSubrange(Int(offset)..<(Int(offset) + chunk.count), with: chunk)
            }
            try await closeHandle(handle)
        } catch {
            if Task.isCancelled { await terminateAfterCancellation(handlesToClose: [handle]) }
            else { await closeHandleAfterFailure(handle) }
            throw error
        }
        guard try await attributes(path: path, requestType: .lstat) == start,
              let hash = RemoteContentDigest(algorithm: .sha256, bytes: Data(SHA256.hash(data: data))) else {
            throw RemoteFileSystemError.conflict(path)
        }
        return DisplacedEdit(attributes: start, sha256: hash, serverDigest: try await serverDigest(of: path))
    }

    private func verifyEditFile(_ edit: EditReplacement, at path: String, mode: UInt32, sentFrom localURL: URL) async throws {
        let start = try await attributes(path: path, requestType: .lstat)
        guard edit.matches(start, mode: mode) else { throw RemoteFileSystemError.conflict(path) }
        let matches: Bool
        if let digest = try await serverDigest(of: path) {
            matches = try digest.matches(localURL)
        } else {
            guard supportsPosixRename else { throw RemoteFileSystemError.replacementUnsupported(path) }
            matches = try await compareContents(path, equals: localURL)
        }
        guard matches, try await attributes(path: path, requestType: .lstat) == start else {
            throw RemoteFileSystemError.conflict(path)
        }
    }

    /// SFTP v3 has no conditional replace. Even posix-rename can destroy a change that
    /// took the destination name while READ was still comparing its former occupant.
    /// Claim the actual entry with a non-replacing rename and check it under its new
    /// name. Keep it until both the publication and the displaced version are verified.
    private func commitEdit(_ edit: EditReplacement, handle: Data, stage: String, destination: String,
                            sentFrom localURL: URL, published: inout Bool) async throws {
        try await verifyEditFile(edit, at: stage, mode: 0o600, sentFrom: localURL)
        try await verifyOriginal(edit, at: destination)
        let backup: String
        do {
            backup = try await exclusively(replacing: destination, before: { try Task.checkCancellation() }) { candidate in
                try await self.renameRemote(destination, to: candidate)
            }.path
        } catch let unanswered as UnansweredRename {
            // An unanswered claim does not prove that the candidate belonged to this save.
            throw ServerRemnant.adding(RemoteFileSystemError.existingFileMayBeSetAside(at: unanswered.destination),
                                       to: unanswered.failure)
        }

        var displaced: DisplacedEdit?
        do {
            let version = try await displacedEdit(at: backup)
            displaced = version
            guard version.attributes == edit.original, try version.sha256.matches(edit.before),
                  try version.serverDigest?.matches(edit.before) ?? supportsPosixRename else {
                throw RemoteFileSystemError.conflict(backup)
            }
            // Change mode only through the exclusive handle, never through a mutable path.
            try await verifyEditHandle(handle, path: stage, edit: edit, mode: 0o600)
            if edit.mode != 0o600 {
                let response = try await sendRequest(type: .fsetstat) { packet in
                    packet.putString(handle)
                    packet.putUInt32(SFTPAttributeFlags.permissions)
                    packet.putUInt32(edit.mode)
                }
                try Self.requireSuccess(response, path: stage)
                try await verifyEditHandle(handle, path: stage, edit: edit, mode: edit.mode)
            }
            try await closeHandle(handle)
            try await verifyEditFile(edit, at: stage, mode: edit.mode, sentFrom: localURL)
            try Task.checkCancellation()
            // If another writer has filled the gap, v3 RENAME refuses to replace it.
            try await renameRemote(stage, to: destination)
            published = true
            try await verifyEditFile(edit, at: destination, mode: edit.mode, sentFrom: localURL)
            let mayRemove = try await verifyOriginal(edit, at: backup)
            try Task.checkCancellation()
            if !mayRemove {
                // A writer may have kept the displaced inode open across RENAME. Never
                // unlink it based on a READ, even when size, time and permissions match.
                guard let upload = RemoteEditUpload.active else {
                    throw RemoteFileSystemError.conflict(backup)
                }
                upload.retainBackup(at: backup)
                guard try await compareContents(backup, equals: edit.before) else {
                    throw RemoteFileSystemError.conflict(backup)
                }
                return
            }
        } catch {
            let restoration = await Task.detached { [self, displaced] in
                await restoreEdit(backup, to: destination, displaced: displaced)
            }.value
            switch restoration {
            case .restored: throw error
            case .kept: throw ServerRemnant.adding(RemoteFileSystemError.existingFileSetAside(at: backup), to: error)
            case .unconfirmed: throw ServerRemnant.adding(RemoteFileSystemError.setAsideFileUnconfirmed(at: backup), to: error)
            }
        }
        do { try await removeRemoteFile(backup) }
        catch { throw ServerRemnant.adding(RemoteFileSystemError.previousFileKept(at: backup), to: error) }
    }

    private func restoreEdit(_ backup: String, to destination: String, displaced: DisplacedEdit?) async -> SetAsideRestoration {
        guard let displaced else { return .unconfirmed }
        do {
            try await ensureInitialized()
            do {
                _ = try await attributes(path: destination, requestType: .lstat)
                return .kept
            } catch RemoteFileSystemError.notFound {
                // Owner and mode alone cannot identify a file substituted after the claim.
                guard try await displacedEdit(at: backup) == displaced else { return .unconfirmed }
                try await renameRemote(backup, to: destination)
                return .restored
            }
        } catch { return .unconfirmed }
    }

    /// Publishes the staged upload under `destination`. With `replacingExisting` that replaces a
    /// file on an Overwrite answer: in one request where the server has
    /// `posix-rename@openssh.com`. Elsewhere the old file is renamed to a name of its own
    /// first, the staged file gets its name, and the old file is deleted. In an automation API
    /// operation the permission, and an Overwrite answer nobody gave for this file, are asked
    /// for directly before every request of this.
    ///
    /// What is compared before the staged file gets its name (`publish`):
    ///
    /// - *A name that was unused:* the server's digest of the staged name where it gives one,
    ///   and nothing where it gives none. Nothing is read back, and nothing is replaced.
    /// - *A file that is replaced with `posix-rename`:* the server's digest, or, on a server
    ///   without one, the staged file read back and compared. Another client that swaps the
    ///   staged name during that read-back has its file put in the old file's place; that is
    ///   accepted for such a server and documented (ADR 0007).
    /// - *A file that is replaced without `posix-rename`:* the server's digest, twice: before
    ///   the old file is renamed aside, so that nothing is set aside for an upload that is
    ///   gone, and again when that rename has been answered, directly before the rename that
    ///   publishes. A server that gives none is refused in `upload`, and here again before
    ///   anything is renamed.
    ///
    /// The file that was set aside is deleted only while its backup name still
    /// holds it, by the digest that was recorded before it was renamed; otherwise it stays, and
    /// the error names it. When the staged file cannot be put in place, the old file gets its
    /// name back on the same evidence, with a rename that replaces nothing; otherwise the
    /// error says where it is, or may be (`afterRestoring`).
    private func commitUploadedFile(
        stagingPath: String,
        destination: String,
        replacingExisting: Bool,
        sentFrom localURL: URL
    ) async throws {
        func requirePermission() throws {
            try OperationAuthority.current?.requireFileChanges()
            if replacingExisting { try OperationAuthority.confirmReplacement(of: destination) }
        }
        // The data has arrived; an automation API operation asks before it publishes the file,
        // and before an existing file goes.
        try requirePermission()
        guard replacingExisting && !supportsPosixRename else {
            try await publish(stagingPath, sentFrom: localURL, as: destination, usePosixOverwrite: replacingExisting,
                              evidence: replacingExisting ? .digestOrReadBack : .digestIfOffered, before: requirePermission)
            return
        }
        // What identifies the old file is recorded before it is renamed: without it the file
        // could be neither put back nor removed afterwards, so nothing is renamed.
        guard let setAside = try await serverDigest(of: destination) else { throw RemoteFileSystemError.replacementUnsupported(destination) }
        // The old file is not set aside for an upload that is no longer under its staged name.
        guard try await holdsUpload(stagingPath, sentFrom: localURL, evidence: .digest) else { throw RemoteFileSystemError.stagedUploadReplaced }
        try requirePermission()
        // The name the old file is renamed to is on record with the request
        // (`UnansweredRename`): its answer may never arrive.
        let backupPath: String
        do {
            backupPath = try await exclusively(replacing: destination, before: requirePermission) { candidate in
                try await self.renameRemote(destination, to: candidate)
            }.path
        } catch let unanswered as UnansweredRename {
            throw await afterRestoring(unanswered.destination, to: destination, setAside: setAside, answered: false, error: unanswered.failure)
        }
        do {
            // Compared again, now that the old file has been set aside, with the server's
            // digest. What took the staged name while that request was answered is not
            // published; the old file then gets its name back where its backup name still
            // holds it, and otherwise stays under that name.
            try await publish(stagingPath, sentFrom: localURL, as: destination, evidence: .digest, before: requirePermission)
        } catch {
            throw await afterRestoring(backupPath, to: destination, setAside: setAside, answered: true, error: error)
        }
        // The replacement is in place. Its old version goes while the answer still holds and
        // the backup name still holds it; otherwise it stays, and the error names it.
        // The lookup first: the permission is asked after it, directly before the removal.
        guard ((try? await serverDigest(of: backupPath)) ?? nil) == setAside,
              (try? requirePermission()) != nil,
              (try? await removeRemoteFile(backupPath)) != nil else {
            throw ServerRemnant(notes: [RemoteFileSystemError.previousFileKept(at: backupPath)], failure: nil)
        }
    }

    /// Gives the staged upload the name `destination`. The name was created by a request that
    /// refuses a taken one, but another client of the server can rename the staged file away
    /// and put its own there while the data arrives, and SFTP gives a file no identity. So
    /// where the server computes a digest, the staged name must have the digest of what was
    /// sent, asked for directly before the request. Where it computes none, `evidence` says
    /// what is done instead (`StagedEvidence`): nothing for a name that was unused, a
    /// read-back for a file that is replaced. The comparison is a wait: `requirePermission` is
    /// asked after it. A file put under the staged name between the comparison and the request
    /// is published.
    private func publish(_ stagingPath: String, sentFrom localURL: URL, as destination: String, usePosixOverwrite: Bool = false,
                         evidence: StagedEvidence, before requirePermission: () throws -> Void) async throws {
        // A server that names no digest extension is not asked about a name that was unused.
        if evidence != .digestIfOffered || namesDigest {
            guard try await holdsUpload(stagingPath, sentFrom: localURL, evidence: evidence) else { throw RemoteFileSystemError.stagedUploadReplaced }
            try requirePermission()
        }
        try await renameRemote(stagingPath, to: destination, usePosixOverwrite: usePosixOverwrite)
    }

    /// Whether the staged name holds what the upload sent in full; false also when nothing has the name.
    private func holdsUpload(_ stagingPath: String, sentFrom localURL: URL, evidence: StagedEvidence) async throws -> Bool {
        do {
            return try await isStagedUpload(stagingPath, sentFrom: localURL, arrived: true, evidence: evidence)
        } catch RemoteFileSystemError.notFound {
            return false
        }
    }

    /// Gives the file an upload set aside its name back, when the upload is not put in place,
    /// and returns what to report: `error`, with where the file is when it did not get its
    /// name back. `answered` is false when the request that set it aside was sent and not
    /// answered, so that the file may be under either name. This is the one change a stopped
    /// or cancelled upload still makes; nothing is asked.
    private func afterRestoring(_ backupPath: String, to destination: String, setAside: RemoteContentDigest,
                                answered: Bool, error: Error) async -> Error {
        // A task of its own: it has neither the upload's cancellation nor its authority.
        switch await Task.detached(operation: { [self] in await restoreSetAsideFile(backupPath, to: destination, setAside: setAside) }).value {
        case .restored:
            return error
        case .kept:
            return ServerRemnant.adding(RemoteFileSystemError.existingFileSetAside(at: backupPath), to: error)
        case .unconfirmed:
            return ServerRemnant.adding(answered ? RemoteFileSystemError.setAsideFileUnconfirmed(at: backupPath)
                                            : RemoteFileSystemError.existingFileMayBeSetAside(at: backupPath), to: error)
        }
    }

    /// Renames the backup to `destination` only on two pieces of evidence. The backup name
    /// must still hold the file that was set aside (`setAside`, its digest from the server,
    /// recorded before it was renamed): another client can rename the backup away and put its
    /// own file there, and that file is not put in the destination's place. And `destination`
    /// must be unused; the rename is the one that refuses a name that is in use. A file that is found
    /// under `destination` again (the rename aside was never carried out, or the one back was,
    /// without its answer) counts as restored.
    private func restoreSetAsideFile(_ backupPath: String, to destination: String, setAside: RemoteContentDigest) async -> SetAsideRestoration {
        func holdsFile(_ path: String) async -> Bool { ((try? await serverDigest(of: path)) ?? nil) == setAside }
        var identified = false
        for _ in 0..<2 {
            do {
                try await ensureInitialized()
                guard await holdsFile(backupPath) else { return await holdsFile(destination) ? .restored : .unconfirmed }
                identified = true
                do {
                    _ = try await attributes(path: destination, requestType: .lstat)
                    return .kept
                } catch RemoteFileSystemError.notFound {
                    try await renameRemote(backupPath, to: destination)
                    return .restored
                }
            } catch is UnansweredRename {
                // The next turn looks where the file is, over a new connection.
                identified = false
                continue
            } catch {
                return identified ? .kept : .unconfirmed
            }
        }
        return .unconfirmed
    }

    /// Once a rename is sent, only its answer tells whether the server carried it out. When
    /// the answer does not arrive (the connection is lost, or times out), `UnansweredRename`
    /// is thrown with both names, and the connection is given up: a late answer would be taken
    /// for the next request's.
    private func renameRemote(_ source: String, to destination: String, usePosixOverwrite: Bool = false) async throws {
        let response: SFTPPacket
        do {
            if usePosixOverwrite && supportsPosixRename {
                response = try await sendExtendedRequest("posix-rename@openssh.com") { packet in
                    packet.putString(source)
                    packet.putString(destination)
                }
            } else {
                response = try await sendRequest(type: .rename) { packet in
                    packet.putString(source)
                    packet.putString(destination)
                }
            }
        } catch {
            await transport.close()
            initialized = false
            canonicalInitialPath = nil
            supportsPosixRename = false
            throw UnansweredRename(source: source, destination: destination, failure: error)
        }
        try Self.requireSuccess(response, path: destination)
    }

    private func removeRemoteFile(_ path: String) async throws {
        let response = try await sendRequest(type: .remove) { packet in
            packet.putString(path)
        }
        try Self.requireSuccess(response, path: path)
    }
    /// Deletes a staged upload that is not published, over a fresh connection, and only while
    /// its name still holds what this upload sent: the name was created by a request that
    /// refuses a taken one, but another client can rename the staged file away and put its own
    /// there, and SFTP gives a file no identity. A server that computes digests is asked for
    /// one, also for an upload that was interrupted, and nothing is read back. A server that
    /// computes none has the file read back; another client that swaps the staged name during
    /// that read-back has its file deleted, which is accepted for such a server and documented
    /// (ADR 0007). Tells what became of it: deleted; nothing
    /// under the name any more; or something stayed, with the sentence to report: what has
    /// the name is not, or cannot be shown to be, the upload and was kept, or the upload could
    /// not be deleted. The pre-existing destination is untouched. This is cleanup of the
    /// operation's own; nothing is asked.
    private func discardStagedUpload(_ path: String, sentFrom localURL: URL, arrived: Bool) async -> StagedUploadCleanup {
        // A task of its own: it has neither the upload's cancellation nor its authority.
        await Task.detached { [self] in await removeStagedUpload(path, sentFrom: localURL, arrived: arrived) }.value
    }

    private func removeStagedUpload(_ path: String, sentFrom localURL: URL, arrived: Bool) async -> StagedUploadCleanup {
        await transport.close()
        initialized = false
        canonicalInitialPath = nil
        supportsPosixRename = false
        do {
            try await ensureInitialized()
            guard try await isStagedUpload(path, sentFrom: localURL, arrived: arrived, evidence: .digestOrReadBack) else {
                return .left(StagedEntry.kept(at: path))
            }
            try await removeRemoteFile(path)
            return .removed
        } catch RemoteFileSystemError.notFound {
            return .absent
        } catch {
            return .left(LocalFileOperations.stagedFileRemains(at: path))
        }
    }

    /// Whether the staged name holds what the upload sent, compared with the local file it
    /// read. An upload that arrived in full must have exactly the file's content, and one that
    /// was interrupted must be a beginning of the file: nothing that is not in the local file
    /// is deleted with it. A server that computes a cryptographic digest is asked for the
    /// staged file's, which is compared with the digest of the local file over the staged
    /// file's length; nothing is read back then. Where the server gives none, `evidence`
    /// decides: the name is not shown to hold the upload, it is taken at its word, or the file
    /// is read back and compared byte for byte. Throws `notFound` when nothing has the name.
    private func isStagedUpload(_ path: String, sentFrom localURL: URL, arrived: Bool, evidence: StagedEvidence) async throws -> Bool {
        let attributes = try await attributes(path: path, requestType: .lstat)
        let local = try LocalComparison(localURL)
        defer { local.close() }
        guard !attributes.isDirectory, !attributes.isSymlink, let size = attributes.size,
              arrived ? size == local.size : size <= local.size else { return false }
        if let digest = try await serverDigest(of: path) { return try digest.matches(localURL, first: size) }
        switch evidence {
        case .digest: return false
        case .digestIfOffered: return true
        case .digestOrReadBack: break
        }
        let handle = try await openFile(path, flags: SFTPOpenFlags.read)
        do {
            try await readFile(handle: handle, path: path, size: size, progress: { _ in }) { data, offset in
                guard try local.has(data, at: offset) else { throw ContentDiffers() }
            }
            try await closeHandle(handle)
            return true
        } catch is ContentDiffers {
            // Answers to requests that are still outstanding would be taken for later replies.
            await terminateAfterCancellation(handlesToClose: [handle])
            try await ensureInitialized()
            return false
        } catch {
            await closeHandleAfterFailure(handle)
            throw error
        }
    }

    private static func pwriteAll(_ descriptor: Int32, data: Data, offset: UInt64) throws {
        try data.withUnsafeBytes { bytes in
            var written = 0
            while written < bytes.count {
                guard let base = bytes.baseAddress else {
                    throw RemoteFileSystemError.io("Missing SFTP download data.")
                }
                let result = pwrite(
                    descriptor,
                    base.advanced(by: written),
                    bytes.count - written,
                    off_t(offset + UInt64(written))
                )
                if result > 0 {
                    written += result
                } else if result < 0 && errno == EINTR {
                    continue
                } else {
                    throw RemoteFileSystemError.io(String(cString: strerror(errno)))
                }
            }
        }
    }

    private static func preadChunk(
        _ descriptor: Int32,
        into buffer: UnsafeMutablePointer<UInt8>,
        count: Int,
        offset: UInt64
    ) throws -> Int {
        while true {
            let result = pread(descriptor, buffer, count, off_t(offset))
            if result >= 0 {
                return result
            }
            if errno != EINTR {
                throw RemoteFileSystemError.io(String(cString: strerror(errno)))
            }
        }
    }
}

public protocol SFTPByteTransport: Sendable {
    func start() async throws
    func writePacket(_ packet: Data) async throws
    func readPacket() async throws -> SFTPPacket
    func close() async
    var stderrText: String { get }
}

/// Pipe-backed process transport. The process owns a process group so cancellation
/// cannot leave an ssh or sftp-server child running.
final class SFTPProcessTransport: SFTPByteTransport, @unchecked Sendable {
    typealias ProcessSpawner = @Sendable (
        String, [String], Int32, Int32, Int32, [Int32], [String: String]
    ) throws -> pid_t
    private let executableURL: URL
    private let askpassExecutableURL: URL
    private let arguments: [String]
    private let readTimeout: TimeInterval
    private let writeTimeout: TimeInterval
    private let password: String?
    private let profileID: String
    private let credentials: any RemoteCredentialStore
    private let processSpawner: ProcessSpawner
    private var askpassChannel: SSHAskpassChannel?
    private let lock = NSLock()
    private let writeLock = NSLock()
    private var processID: pid_t = 0
    private var inputDescriptor: Int32 = -1
    private var outputDescriptor: Int32 = -1
    private var stderrDescriptor: Int32 = -1
    private var stderrSource: DispatchSourceRead?
    private var stderrData = Data()
    private var isClosed = false

    init(
        executableURL: URL,
        askpassExecutableURL: URL? = nil,
        arguments: [String],
        readTimeout: TimeInterval = 60,
        writeTimeout: TimeInterval = 60,
        password: String? = nil,
        profileID: String = "",
        credentials: any RemoteCredentialStore = KeychainRemoteCredentialStore(),
        processSpawner: @escaping ProcessSpawner = { executable, arguments, stdin, stdout, stderr, closeInChild, environment in
            try ProcessGroupRunner.spawnProcess(
                executable: executable,
                arguments: arguments,
                stdinDescriptor: stdin,
                stdoutDescriptor: stdout,
                stderrDescriptor: stderr,
                closeInChild: closeInChild,
                environment: environment
            )
        }
    ) {
        self.executableURL = executableURL
        self.askpassExecutableURL = askpassExecutableURL ?? Bundle.main.executableURL
            ?? URL(fileURLWithPath: CommandLine.arguments[0])
        self.arguments = arguments
        self.readTimeout = max(1, readTimeout)
        self.writeTimeout = max(1, writeTimeout)
        self.password = password
        self.profileID = profileID
        self.credentials = credentials
        self.processSpawner = processSpawner
    }
    deinit {
        terminateProcessGroup()
    }

    var stderrText: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: stderrData, as: UTF8.self)
    }
    var isTerminated: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isClosed
    }

    func start() async throws {
        guard prepareStart() else { return }
        var environment: [String: String] = [:]
        if arguments.contains("BatchMode=no") {
            let suppliedPassword: String?
            if let password = self.password {
                suppliedPassword = password
            } else {
                suppliedPassword = try await credentials.password(for: profileID)
            }
            guard let password = suppliedPassword, !password.isEmpty else {
                throw RemoteFileSystemError.authenticationFailed
            }
            let channel = try SSHAskpassChannel(password: password)
            setAskpassChannel(channel)
            environment = channel.environment.merging([
                "SSH_ASKPASS": askpassExecutableURL.path,
                "SSH_ASKPASS_REQUIRE": "force"
            ]) { _, new in new }
            try spawnProcess(environment: environment)
            DispatchQueue.global(qos: .userInitiated).async {
                try? channel.serveOnce()
            }
        } else {
            try spawnProcess(environment: environment)
        }
    }

    private func setAskpassChannel(_ channel: SSHAskpassChannel?) {
        lock.lock()
        askpassChannel = channel
        lock.unlock()
    }

    private func prepareStart() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if processID > 0 && !isClosed {
            return false
        }
        isClosed = false
        stderrData.removeAll(keepingCapacity: true)
        return true
    }

    func writePacket(_ packet: Data) async throws {
        let descriptor = activeInputDescriptor()
        guard descriptor >= 0 else {
            throw connectionError("SFTP process stdin is closed.")
        }
        try await Task.detached(priority: .userInitiated) {
            try self.writeSynchronously(descriptor, bytes: packet, timeout: self.writeTimeout)
        }.value
    }

    func readPacket() async throws -> SFTPPacket {
        let descriptor = activeOutputDescriptor()
        guard descriptor >= 0 else {
            throw connectionError("SFTP process stdout is closed.")
        }
        let header = try await Task.detached(priority: .userInitiated) {
            try self.readExactlySynchronously(descriptor, count: 4, timeout: self.readTimeout)
        }.value
        let packetLength = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard packetLength >= 1, packetLength <= 16 * 1024 * 1024 else {
            throw RemoteFileSystemError.invalidResponse("SFTP packet length is invalid.")
        }
        let body = try await Task.detached(priority: .userInitiated) {
            try self.readExactlySynchronously(descriptor, count: Int(packetLength), timeout: self.readTimeout)
        }.value
        guard let type = body.first else {
            throw RemoteFileSystemError.invalidResponse("SFTP packet has no type.")
        }
        if type == SFTPMessageType.version {
            return SFTPPacket(type: type, id: nil, payload: Data(body.dropFirst()))
        }
        guard body.count >= 5 else {
            throw RemoteFileSystemError.invalidResponse("SFTP response packet has no request id.")
        }
        let id = body[1..<5].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return SFTPPacket(type: type, id: id, payload: Data(body.dropFirst(5)))
    }

    func close() async {
        await Task.detached(priority: .utility) {
            self.terminateProcessGroup()
        }.value
    }

    private func spawnProcess(environment: [String: String] = [:]) throws {
        var inputPipe: [Int32] = [0, 0]
        var outputPipe: [Int32] = [0, 0]
        var errorPipe: [Int32] = [0, 0]
        guard Darwin.pipe(&inputPipe) == 0 else {
            let code = errno
            throw RemoteFileSystemError.processLaunchFailed("Could not create SSH stdin pipe: \(String(cString: strerror(code))) (errno \(code))")
        }
        guard Darwin.pipe(&outputPipe) == 0 else {
            let code = errno
            Self.closeDescriptors(inputPipe)
            throw RemoteFileSystemError.processLaunchFailed("Could not create SSH stdout pipe: \(String(cString: strerror(code))) (errno \(code))")
        }
        guard Darwin.pipe(&errorPipe) == 0 else {
            let code = errno
            Self.closeDescriptors(inputPipe + outputPipe)
            throw RemoteFileSystemError.processLaunchFailed("Could not create SSH stderr pipe: \(String(cString: strerror(code))) (errno \(code))")
        }
        for descriptor in inputPipe + outputPipe + errorPipe {
            let flags = fcntl(descriptor, F_GETFD, 0)
            if flags >= 0 {
                _ = fcntl(descriptor, F_SETFD, flags | FD_CLOEXEC)
            }
        }
        let inputFlags = fcntl(inputPipe[1], F_GETFL, 0)
        guard inputFlags >= 0,
              fcntl(inputPipe[1], F_SETFL, inputFlags | O_NONBLOCK) == 0 else {
            let code = errno
            Self.closeDescriptors(inputPipe + outputPipe + errorPipe)
            throw RemoteFileSystemError.processLaunchFailed("Could not configure SSH stdin pipe: \(String(cString: strerror(code))) (errno \(code))")
        }

        let childID: pid_t
        do {
            childID = try processSpawner(
                executableURL.path,
                arguments,
                inputPipe[0],
                outputPipe[1],
                errorPipe[1],
                inputPipe + outputPipe + errorPipe,
                environment
            )
        } catch {
            Self.closeDescriptors(inputPipe + outputPipe + errorPipe)
            let reason = SFTPClient.processLaunchFailureReason(error) ?? error.localizedDescription
            throw RemoteFileSystemError.processLaunchFailed(reason)
        }

        _ = Darwin.close(inputPipe[0])
        _ = Darwin.close(outputPipe[1])
        _ = Darwin.close(errorPipe[1])
        let stderrFlags = fcntl(errorPipe[0], F_GETFL, 0)
        if stderrFlags >= 0 {
            _ = fcntl(errorPipe[0], F_SETFL, stderrFlags | O_NONBLOCK)
        }
        lock.lock()
        processID = childID
        inputDescriptor = inputPipe[1]
        outputDescriptor = outputPipe[0]
        stderrDescriptor = errorPipe[0]
        isClosed = false
        lock.unlock()
        startStderrReader(errorPipe[0])
    }

    private func startStderrReader(_ descriptor: Int32) {
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: .global(qos: .utility))
        source.setEventHandler { [weak self] in
            self?.drainStderr(descriptor)
        }
        source.resume()
        lock.lock()
        stderrSource = source
        lock.unlock()
    }

    private func drainStderr(_ descriptor: Int32) {
        var buffer = [UInt8](repeating: 0, count: 2048)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count <= 0 {
                return
            }
            lock.lock()
            stderrData.append(contentsOf: buffer.prefix(count))
            if stderrData.count > 8192 {
                stderrData.removeFirst(stderrData.count - 8192)
            }
            lock.unlock()
        }
    }

    private func activeInputDescriptor() -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        return isClosed ? -1 : inputDescriptor
    }

    private func activeOutputDescriptor() -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        return isClosed ? -1 : outputDescriptor
    }

    private func readExactlySynchronously(_ descriptor: Int32, count: Int, timeout: TimeInterval) throws -> Data {
        var data = Data(count: count)
        try data.withUnsafeMutableBytes { buffer in
            guard let baseAddress = buffer.baseAddress else {
                throw RemoteFileSystemError.invalidResponse("SFTP receive buffer is empty.")
            }
            var offset = 0
            while offset < count {
                try waitForDescriptor(descriptor, events: Int16(POLLIN), timeout: timeout)
                let received = Darwin.read(descriptor, baseAddress.advanced(by: offset), count - offset)
                if received > 0 {
                    offset += received
                } else if received < 0 && errno == EINTR {
                    continue
                } else if received == 0 {
                    throw connectionError("SFTP subprocess closed its output stream.")
                } else {
                    throw connectionError(String(cString: strerror(errno)))
                }
            }
        }
        return data
    }

    private func writeSynchronously(_ descriptor: Int32, bytes: Data, timeout: TimeInterval) throws {
        writeLock.lock()
        defer { writeLock.unlock() }
        let timeoutNanoseconds = UInt64(min(Double(UInt64.max), max(1, timeout * 1_000_000_000)))
        var deadline = DispatchTime.now().uptimeNanoseconds &+ timeoutNanoseconds
        try bytes.withUnsafeBytes { buffer in
            guard let baseAddress = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                try waitForWritableDescriptor(descriptor, deadline: deadline, timeout: timeout)
                let sent = Darwin.write(descriptor, baseAddress.advanced(by: offset), buffer.count - offset)
                if sent > 0 {
                    offset += sent
                    deadline = DispatchTime.now().uptimeNanoseconds &+ timeoutNanoseconds
                } else if sent < 0 {
                    let writeError = errno
                    if writeError == EINTR || writeError == EAGAIN || writeError == EWOULDBLOCK { continue }
                    throw connectionError(String(cString: strerror(writeError)))
                } else {
                    throw connectionError("SFTP subprocess accepted no data.")
                }
            }
        }
    }

    private func waitForWritableDescriptor(_ descriptor: Int32, deadline: UInt64,
                                           timeout: TimeInterval) throws {
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else {
                throw RemoteFileSystemError.connectionLost(String(localized: "SFTP network operation timed out after \(timeout) seconds.", bundle: .main, comment: "SFTP error."))
            }
            let remainingNanoseconds = deadline - now
            let milliseconds = Int32(min(UInt64(Int32.max), max(UInt64(1), (remainingNanoseconds + 999_999) / 1_000_000)))
            var item = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
            let ready = Darwin.poll(&item, 1, milliseconds)
            if ready > 0 { return }
            if ready == 0 { continue }
            if errno != EINTR { throw connectionError(String(cString: strerror(errno))) }
        }
    }

    private func waitForDescriptor(_ descriptor: Int32, events: Int16, timeout: TimeInterval) throws {
        let milliseconds = Int32(min(Double(Int32.max), max(1, timeout * 1_000)))
        while true {
            var item = pollfd(fd: descriptor, events: events, revents: 0)
            let ready = Darwin.poll(&item, 1, milliseconds)
            if ready > 0 { return }
            if ready == 0 {
                throw RemoteFileSystemError.connectionLost(String(localized: "SFTP network operation timed out after \(timeout) seconds.", bundle: .main, comment: "SFTP error."))
            }
            if errno != EINTR { throw connectionError(String(cString: strerror(errno))) }
        }
    }
    private func drainPendingStderr() {
        lock.lock()
        let descriptor = stderrDescriptor
        lock.unlock()
        if descriptor >= 0 {
            drainStderr(descriptor)
        }
    }

    private func connectionError(_ fallback: String) -> RemoteFileSystemError {
        drainPendingStderr()
        let diagnostic = stderrText
        if !diagnostic.isEmpty {
            return .connectionLost(diagnostic)
        }
        return .connectionLost(fallback)
    }

    private func terminateProcessGroup() {
        lock.lock()
        if isClosed {
            lock.unlock()
            return
        }
        isClosed = true
        let childID = processID
        processID = 0
        let descriptors = [inputDescriptor, outputDescriptor, stderrDescriptor]
        inputDescriptor = -1
        outputDescriptor = -1
        stderrDescriptor = -1
        let source = stderrSource
        stderrSource = nil
        askpassChannel = nil
        lock.unlock()

        source?.cancel()
        Self.closeDescriptors(descriptors)
        if childID > 0 {
            _ = ProcessGroupRunner.terminateAndWait(childID, gracePeriod: 0.5)
        }
    }

    private static func closeDescriptors(_ descriptors: [Int32]) {
        for descriptor in descriptors where descriptor >= 0 {
            _ = Darwin.close(descriptor)
        }
    }
}

private struct SFTPFileAttributes: Equatable {
    let size: UInt64?
    let owner: UInt32?
    let group: UInt32?
    let permissions: UInt32?
    let modified: Date?

    var isDirectory: Bool {
        guard let permissions else { return false }
        return permissions & UInt32(S_IFMT) == UInt32(S_IFDIR)
    }

    var isSymlink: Bool {
        guard let permissions else { return false }
        return permissions & UInt32(S_IFMT) == UInt32(S_IFLNK)
    }
}

private struct SFTPStatus {
    static let ok: UInt32 = 0
    static let eof: UInt32 = 1
    static let noSuchFile: UInt32 = 2
    static let permissionDenied: UInt32 = 3
    static let noConnection: UInt32 = 6
    static let connectionLost: UInt32 = 7
    static let operationUnsupported: UInt32 = 8

    let code: UInt32
    let message: String
}

public struct SFTPPacket: Sendable {
    public let type: UInt8
    public let id: UInt32?
    public let payload: Data
    public init(type: UInt8, id: UInt32?, payload: Data) {
        self.type = type
        self.id = id
        self.payload = payload
    }
}

private enum SFTPMessageType {
    static let initialize: UInt8 = 1
    static let version: UInt8 = 2
    static let open: UInt8 = 3
    static let close: UInt8 = 4
    static let read: UInt8 = 5
    static let write: UInt8 = 6
    static let lstat: UInt8 = 7
    static let fstat: UInt8 = 8
    static let fsetstat: UInt8 = 10
    static let openDirectory: UInt8 = 11
    static let readDirectory: UInt8 = 12
    static let remove: UInt8 = 13
    static let makeDirectory: UInt8 = 14
    static let removeDirectory: UInt8 = 15
    static let realPath: UInt8 = 16
    static let stat: UInt8 = 17
    static let rename: UInt8 = 18
    static let extended: UInt8 = 200
    static let extendedReply: UInt8 = 201
    static let status: UInt8 = 101
    static let handle: UInt8 = 102
    static let data: UInt8 = 103
    static let name: UInt8 = 104
    static let attributes: UInt8 = 105
}

private enum SFTPRequestType {
    case open
    case close
    case read
    case write
    case lstat
    case fstat
    case fsetstat
    case openDirectory
    case readDirectory
    case remove
    case makeDirectory
    case removeDirectory
    case realPath
    case stat
    case rename

    var rawValue: UInt8 {
        switch self {
        case .open: SFTPMessageType.open
        case .close: SFTPMessageType.close
        case .read: SFTPMessageType.read
        case .write: SFTPMessageType.write
        case .lstat: SFTPMessageType.lstat
        case .fstat: SFTPMessageType.fstat
        case .fsetstat: SFTPMessageType.fsetstat
        case .openDirectory: SFTPMessageType.openDirectory
        case .readDirectory: SFTPMessageType.readDirectory
        case .remove: SFTPMessageType.remove
        case .makeDirectory: SFTPMessageType.makeDirectory
        case .removeDirectory: SFTPMessageType.removeDirectory
        case .realPath: SFTPMessageType.realPath
        case .stat: SFTPMessageType.stat
        case .rename: SFTPMessageType.rename
        }
    }
}

private enum SFTPOpenFlags {
    static let read: UInt32 = 1
    static let write: UInt32 = 2
    static let create: UInt32 = 8
    static let truncate: UInt32 = 16
    static let exclusive: UInt32 = 32
}

private enum SFTPAttributeFlags {
    static let size: UInt32 = 1
    static let uidGid: UInt32 = 2
    static let permissions: UInt32 = 4
    static let accessModifyTime: UInt32 = 8
    static let extended: UInt32 = 0x8000_0000
}

private struct SFTPPacketBuilder {
    private(set) var data = Data()

    init(type: UInt8, id: UInt32? = nil) {
        data.append(type)
        if let id {
            putUInt32(id)
        }
    }

    mutating func putUInt32(_ value: UInt32) {
        data.append(UInt8((value >> 24) & 0xff))
        data.append(UInt8((value >> 16) & 0xff))
        data.append(UInt8((value >> 8) & 0xff))
        data.append(UInt8(value & 0xff))
    }

    mutating func putUInt64(_ value: UInt64) {
        putUInt32(UInt32(value >> 32))
        putUInt32(UInt32(value & 0xffff_ffff))
    }

    mutating func putString(_ string: String) {
        putString(Data(string.utf8))
    }

    mutating func putString(_ string: Data) {
        putUInt32(UInt32(string.count))
        data.append(string)
    }

    mutating func putEmptyAttributes() {
        putUInt32(0)
    }

    func packet() -> Data {
        var packet = Data()
        let length = UInt32(data.count)
        packet.append(UInt8((length >> 24) & 0xff))
        packet.append(UInt8((length >> 16) & 0xff))
        packet.append(UInt8((length >> 8) & 0xff))
        packet.append(UInt8(length & 0xff))
        packet.append(data)
        return packet
    }
}

private struct SFTPPacketReader {
    private let data: Data
    private var offset = 0
    var hasRemaining: Bool { offset < data.count }
    /// Everything after what was read so far.
    var remaining: Data { data.subdata(in: offset..<data.count) }

    init(_ data: Data) {
        self.data = data
    }

    mutating func readUInt32() throws -> UInt32 {
        guard offset + 4 <= data.count else {
            throw RemoteFileSystemError.invalidResponse("SFTP packet ended inside a 32-bit field.")
        }
        let value = data[offset..<(offset + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        offset += 4
        return value
    }

    mutating func readUInt64() throws -> UInt64 {
        let high = UInt64(try readUInt32())
        let low = UInt64(try readUInt32())
        return (high << 32) | low
    }

    mutating func readString() throws -> Data {
        let length = Int(try readUInt32())
        guard length >= 0, offset + length <= data.count else {
            throw RemoteFileSystemError.invalidResponse("SFTP string exceeds its packet.")
        }
        defer { offset += length }
        return data.subdata(in: offset..<(offset + length))
    }
}
