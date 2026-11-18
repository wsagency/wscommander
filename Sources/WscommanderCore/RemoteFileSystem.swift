import Foundation
import Security

/// The remote protocol selected by a saved connection profile.
public enum RemoteProtocol: String, Codable, Sendable {
    /// File Transfer Protocol.
    case ftp
    /// SFTP version 3 carried over an SSH session.
    case sftp

}
/// Authentication method for an SFTP connection.
public enum SFTPAuthenticationMethod: String, Codable, Sendable {
    case keyOrAgent
    case password
}

/// TLS mode for a remote control and data connection.
public enum RemoteTLSMode: String, Codable, Sendable {
    /// Plain FTP without TLS.
    case none
    /// Upgrade the control connection with the FTP AUTH TLS command.
    case explicit
    /// Start TLS immediately when opening the control connection.
    case implicit
}

/// A Codable remote connection configuration. Passwords are never serialized here.
public struct RemoteConnectionProfile: Codable, Sendable, Equatable, Identifiable {
    /// Stable identifier used to look up a credential in the credential store.
    public let id: String
    /// Remote server host name or address.
    public var host: String
    /// Remote server control port.
    public var port: UInt16
    /// User name used for login.
    public var username: String
    /// Remote protocol.
    public var protocolKind: RemoteProtocol
    /// SFTP authentication mechanism. Ignored by FTP profiles.
    public var sftpAuthentication: SFTPAuthenticationMethod
    /// Initial remote working directory.
    public var initialPath: String
    /// Whether the client uses passive data connections.
    public var passive: Bool
    /// TLS mode for a remote control and data connection.
    public var tlsMode: RemoteTLSMode
    /// Whether the user explicitly confirmed unencrypted FTP for this profile.
    public var allowsInsecureFTP: Bool

    public init(
        id: String = UUID().uuidString,
        host: String,
        port: UInt16? = nil,
        username: String,
        protocolKind: RemoteProtocol = .ftp,
        sftpAuthentication: SFTPAuthenticationMethod = .keyOrAgent,
        initialPath: String = "/",
        passive: Bool = true,
        allowsInsecureFTP: Bool = false
    ) {
        self.init(
            id: id,
            host: host,
            port: port,
            username: username,
            protocolKind: protocolKind,
            sftpAuthentication: sftpAuthentication,
            initialPath: initialPath,
            passive: passive,
            tlsMode: protocolKind == .ftp ? .explicit : .none,
            allowsInsecureFTP: allowsInsecureFTP
        )
    }

    public init(
        id: String = UUID().uuidString,
        host: String,
        port: UInt16? = nil,
        username: String,
        protocolKind: RemoteProtocol = .ftp,
        sftpAuthentication: SFTPAuthenticationMethod = .keyOrAgent,
        initialPath: String = "/",
        passive: Bool = true,
        tlsMode: RemoteTLSMode,
        allowsInsecureFTP: Bool = false
    ) {
        self.id = id
        self.host = host
        self.port = port ?? (protocolKind == .sftp ? 22 : 21)
        self.username = username
        self.protocolKind = protocolKind
        self.sftpAuthentication = sftpAuthentication
        self.initialPath = initialPath
        self.passive = passive
        self.tlsMode = tlsMode
        self.allowsInsecureFTP = allowsInsecureFTP
    }

    private enum CodingKeys: String, CodingKey {
        case id, host, port, username, protocolKind, sftpAuthentication, initialPath, passive, tlsMode, allowsInsecureFTP
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        host = try values.decode(String.self, forKey: .host)
        port = try values.decode(UInt16.self, forKey: .port)
        username = try values.decode(String.self, forKey: .username)
        protocolKind = try values.decode(RemoteProtocol.self, forKey: .protocolKind)
        sftpAuthentication = try values.decodeIfPresent(SFTPAuthenticationMethod.self, forKey: .sftpAuthentication) ?? .keyOrAgent
        initialPath = try values.decode(String.self, forKey: .initialPath)
        passive = try values.decode(Bool.self, forKey: .passive)
        tlsMode = try values.decodeIfPresent(RemoteTLSMode.self, forKey: .tlsMode) ?? .explicit
        allowsInsecureFTP = try values.decodeIfPresent(Bool.self, forKey: .allowsInsecureFTP) ?? false
    }
}

/// A remote directory entry.
public struct RemoteEntry: Sendable, Equatable, Identifiable {
    /// Name relative to its containing directory.
    public let name: String
    /// Whether this entry is a directory.
    public let isDirectory: Bool
    /// Whether this entry is a symbolic link.
    public let isSymlink: Bool
    /// File size in bytes, when available.
    public let size: UInt64?
    /// Modification time, when available.
    public let modified: Date?
    /// Server-reported permission string, when available.
    public let permissions: String?

    /// Stable identity for a directory row.
    public var id: String { name }

    public init(
        name: String,
        isDirectory: Bool,
        isSymlink: Bool,
        size: UInt64?,
        modified: Date?,
        permissions: String?
    ) {
        self.name = name
        self.isDirectory = isDirectory
        self.isSymlink = isSymlink
        self.size = size
        self.modified = modified
        self.permissions = permissions
    }
}

/// Conflict behavior for a remote upload or local download.
public enum RemoteConflictPolicy: Sendable, Equatable {
    /// Leaves an existing destination unchanged and reports a skipped transfer.
    case skip
    /// Replaces an existing destination only when explicitly selected.
    case replace
    /// Fails when the destination exists.
    case fail
}

/// Outcome of a transfer that may be skipped under its conflict policy.
public enum RemoteTransferOutcome: Sendable, Equatable {
    /// The transfer completed.
    case completed
    /// A destination already existed and the policy requested a skip.
    case skipped
}

/// Progress for one remote file transfer.
public struct RemoteTransferProgress: Sendable, Equatable {
    /// Remote path currently being transferred.
    public let path: String
    /// Bytes transferred so far.
    public let bytesTransferred: UInt64
    /// Expected total size, if known.
    public let totalBytes: UInt64?

    public init(path: String, bytesTransferred: UInt64, totalBytes: UInt64?) {
        self.path = path
        self.bytesTransferred = bytesTransferred
        self.totalBytes = totalBytes
    }
}

/// Errors surfaced by a remote filesystem implementation.
public enum RemoteFileSystemError: Error, LocalizedError, Sendable, Equatable {
    case authenticationFailed
    case notFound(String)
    case permissionDenied(String)
    case connectionLost(String)
    case processLaunchFailed(String)
    case certificateRejected(String)
    case hostKeyRejected(String)
    case hostKeyChanged(String)
    case hostKeyConfirmationRequired(host: String, port: UInt16)
    case conflict(String)
    /// The server cannot show the name at this path to be unused: it may or may not exist.
    case absenceUnconfirmed(String)
    case invalidResponse(String)
    case unsupported(String)
    case io(String)

    public var errorDescription: String? {
        switch self {
        case .authenticationFailed:
            return String(localized: "Remote authentication failed.", bundle: .main, comment: "Remote file system error.")
        case .notFound(let path):
            return String(localized: "Remote path not found: \(path)", bundle: .main, comment: "Remote file system error.")
        case .permissionDenied(let path):
            return String(localized: "Permission denied for remote path: \(path)", bundle: .main, comment: "Remote file system error.")
        case .connectionLost(let reason):
            return String(localized: "Remote connection lost: \(reason)", bundle: .main, comment: "Remote file system error.")
        case .processLaunchFailed(let reason):
            return String(localized: "Could not start the SSH/SFTP process: \(reason)", bundle: .main, comment: "Remote file system error.")
        case .certificateRejected(let reason):
            return String(localized: "Remote TLS certificate rejected: \(reason)", bundle: .main, comment: "Remote file system error.")
        case .hostKeyRejected(let reason):
            return String(localized: "SSH host key rejected: \(reason)", bundle: .main, comment: "Remote file system error.")
        case .hostKeyChanged(let reason):
            return String(localized: "SSH HOST KEY CHANGED. Connection refused and saved key was not replaced.\n\(reason)", bundle: .main, comment: "Remote file system error.")
        case .hostKeyConfirmationRequired(let host, let port):
            return String(localized: "The SSH host key for \(host):\(port) is not trusted yet.", bundle: .main, comment: "Remote file system error.")
        case .conflict(let path):
            return String(localized: "Remote or local destination already exists: \(path)", bundle: .main, comment: "Remote file system error.")
        case .absenceUnconfirmed(let path):
            let name = (path as NSString).lastPathComponent
            return String(localized: "This server cannot confirm that “\(name)” is unused, so nothing was renamed.", bundle: .main, comment: "FTP error when the server offers no way to check a rename's new name.")
        case .invalidResponse(let reason):
            return String(localized: "Invalid remote protocol response: \(reason)", bundle: .main, comment: "Remote file system error.")
        case .unsupported(let reason):
            return String(localized: "Unsupported remote operation: \(reason)", bundle: .main, comment: "Remote file system error.")
        case .io(let reason):
            return reason
        }
    }
}

extension RemoteFileSystemError {
    /// This error with `note` added, for what an operation left on the server: a lost connection
    /// stays a lost connection, everything else becomes a plain failure with both texts.
    func adding(_ note: String) -> RemoteFileSystemError {
        switch self {
        case .connectionLost(let reason): .connectionLost("\(reason) \(note)")
        default: .io("\(localizedDescription) \(note)")
        }
    }

    /// `failure` as an error with a text. An Overwrite answer that was withdrawn has none of
    /// its own; it reads like the permission that went.
    private static func described(_ failure: Error) -> RemoteFileSystemError {
        if let failure = failure as? RemoteFileSystemError { return failure }
        return .io((failure is OperationAuthority.AnswerWithdrawn ? OperationAuthority.Revoked() : failure).localizedDescription)
    }

    /// What to report after `failure` when something stayed under a staged upload's name;
    /// `remains` is the sentence that names it: the upload could not be deleted, or what has
    /// the name could not be shown to be the upload and was kept.
    static func stagedUploadKept(_ remains: String, after failure: Error?) -> RemoteFileSystemError {
        guard let failure else { return .io(remains) }
        return described(failure).adding(remains)
    }

    /// What to report after `failure` when the file an upload set aside to replace could not
    /// be given its name back and is still at `path`.
    static func existingFileSetAside(at path: String, after failure: Error) -> RemoteFileSystemError {
        described(failure)
            .adding(String(localized: "The existing file was set aside and could not be put back; it remains at \(path).", bundle: .main, comment: "Added to an upload's failure when the file it was replacing was renamed to a temporary name and could not be renamed back. The placeholder is the file's full path on the server."))
    }

    /// What to report when the replaced file's old version could not be deleted and is still at `path`.
    static func previousFileKept(at path: String) -> RemoteFileSystemError {
        .io(String(localized: "Replacement was installed, but the previous destination could not be removed; it remains at \(path).", bundle: .main, comment: "File operation item failure."))
    }
}

/// A digest of a remote file's whole content that the server computed, as evidence that the
/// file has the content of a local one. A file is deleted on that evidence, so only a
/// cryptographic digest counts.
public struct RemoteContentDigest: Sendable, Equatable {
    public let algorithm: ChecksumAlgorithm
    /// Lowercase hexadecimal.
    public let hexadecimal: String

    /// The algorithms a server is asked for, strongest first. SHA-256, SHA-384, and SHA-512
    /// leave nothing open. SHA-1 and MD5 are accepted because many servers offer nothing else:
    /// two files that were crafted to collide under them are taken for the same content. That
    /// takes an attacker who prepared both files; it does not happen between files that merely
    /// exist. A CRC is not in this list and is never asked for: among files of one length that
    /// merely exist, two share a CRC-32 once in four billion pairs, and finding such a pair takes seconds.
    public static let acceptedAlgorithms: [ChecksumAlgorithm] = [.sha256, .sha512, .sha384, .sha1, .md5]

    /// Whether a match of this digest shows that two files have the same content.
    public var isEvidenceOfContent: Bool { Self.acceptedAlgorithms.contains(algorithm) }

    private static func length(of algorithm: ChecksumAlgorithm) -> Int? {
        switch algorithm {
        case .md5: 32
        case .sha1: 40
        case .sha256: 64
        case .sha384: 96
        case .sha512: 128
        case .crc32, .sha3_256, .sha3_512, .blake3: nil
        }
    }

    /// Nil unless `algorithm` is an accepted one and `hexadecimal` is a digest of its length.
    public init?(algorithm: ChecksumAlgorithm, hexadecimal: String) {
        let value = hexadecimal.lowercased()
        guard value.utf8.count == Self.length(of: algorithm), value.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }) else {
            return nil
        }
        self.algorithm = algorithm
        self.hexadecimal = value
    }

    init?(algorithm: ChecksumAlgorithm, bytes: Data) {
        self.init(algorithm: algorithm, hexadecimal: bytes.map { String(format: "%02x", $0) }.joined())
    }

    /// The only word of `text` that is a digest of this algorithm's length, as in `250 <digest>`.
    init?(algorithm: ChecksumAlgorithm, replyText text: String) {
        let candidates = text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" || $0 == "\n" })
            .compactMap { RemoteContentDigest(algorithm: algorithm, hexadecimal: String($0)) }
        guard candidates.count == 1 else { return nil }
        self = candidates[0]
    }

    /// Whether the local file has this digest.
    public func matches(_ localURL: URL) throws -> Bool {
        try FileChecksums.digest(localURL, algorithm: algorithm) == hexadecimal
    }
}

/// Operations required by a remote pane.
public protocol RemoteFileSystem: Sendable {
    /// Lists immediate entries at a remote path.
    func list(path: String) async throws -> [RemoteEntry]

    /// Downloads a remote file without silently overwriting a local destination.
    func download(
        from remotePath: String,
        to localURL: URL,
        conflict: RemoteConflictPolicy,
        progress: @escaping @Sendable (RemoteTransferProgress) -> Void
    ) async throws -> RemoteTransferOutcome

    /// Uploads a local file without silently overwriting a remote destination.
    func upload(
        from localURL: URL,
        to remotePath: String,
        conflict: RemoteConflictPolicy,
        progress: @escaping @Sendable (RemoteTransferProgress) -> Void
    ) async throws -> RemoteTransferOutcome

    /// Creates a remote directory.
    func makeDirectory(path: String) async throws

    /// Deletes a remote file or an empty remote directory.
    func delete(path: String, isDirectory: Bool) async throws

    /// Renames a remote path. An existing destination is never replaced: it is reported as
    /// `RemoteFileSystemError.conflict`. A provider that cannot tell whether the new name is in
    /// use renames nothing and throws `RemoteFileSystemError.absenceUnconfirmed`.
    func rename(from sourcePath: String, to destinationPath: String) async throws

    /// Renames after the user accepted that the new name could not be shown to be unused, so
    /// an existing item may be replaced. A name the provider does show as taken is still a conflict.
    func renameAcceptingUnconfirmedName(from sourcePath: String, to destinationPath: String) async throws

    /// Whether `renameReplacingFile` works on this connection.
    func canRenameReplacingFile() async -> Bool

    /// Renames a file onto an existing file, replacing it in one atomic step. Neither side may be
    /// a folder, and the destination is never deleted first. Providers without such a step throw.
    func renameReplacingFile(from sourcePath: String, to destinationPath: String) async throws

    /// A digest of the whole file at `path` that the server computes itself, so that a remote
    /// file can be compared with a local copy without reading it back. Nil when the server
    /// offers no such command or its answer cannot be used.
    func contentDigest(of path: String) async throws -> RemoteContentDigest?

    /// Reads the remote file at `path` in full and tells whether it has exactly the bytes of
    /// the local file. The clients compare as the data arrives and store nothing.
    func content(of path: String, equals localURL: URL) async throws -> Bool

    /// Closes the remote control connection.
    func disconnect() async
}
public extension RemoteFileSystem {
    /// Providers without a server-side digest: the file has to be read back.
    func contentDigest(of path: String) async throws -> RemoteContentDigest? { nil }

    /// Providers without a comparing read: the file is downloaded first, into a temporary
    /// folder that is made for it and removed afterwards.
    func content(of path: String, equals localURL: URL) async throws -> Bool {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("wscommander-compare-\(UUID().uuidString)", isDirectory: true)
        let created = try StagedEntry.createFolder(at: folder)
        defer { _ = StagedEntry.remove(folder, created: created) }
        let temporary = folder.appendingPathComponent("file")
        guard try await download(from: path, to: temporary, conflict: .fail, progress: { _ in }) == .completed else {
            throw RemoteFileSystemError.io(String(localized: "Remote checksum verification could not read the copied file.", bundle: .main, comment: "Pane operation error."))
        }
        return FileManager.default.contentsEqual(atPath: temporary.path, andPath: localURL.path)
    }

    /// Providers that always know whether a name is in use have nothing to accept.
    func renameAcceptingUnconfirmedName(from sourcePath: String, to destinationPath: String) async throws {
        try await rename(from: sourcePath, to: destinationPath)
    }

    /// No atomic replacement unless the provider says so (FTP has none).
    func canRenameReplacingFile() async -> Bool { false }

    func renameReplacingFile(from sourcePath: String, to destinationPath: String) async throws {
        throw RemoteFileSystemError.conflict(destinationPath)
    }

    /// Downloads using the default no-overwrite policy.
    func download(
        from remotePath: String,
        to localURL: URL,
        progress: @escaping @Sendable (RemoteTransferProgress) -> Void = { _ in }
    ) async throws -> RemoteTransferOutcome {
        try await download(
            from: remotePath,
            to: localURL,
            conflict: .fail,
            progress: progress
        )
    }

    /// Uploads using the default no-overwrite policy.
    func upload(
        from localURL: URL,
        to remotePath: String,
        progress: @escaping @Sendable (RemoteTransferProgress) -> Void = { _ in }
    ) async throws -> RemoteTransferOutcome {
        try await upload(
            from: localURL,
            to: remotePath,
            conflict: .fail,
            progress: progress
        )
    }
}

/// A local file that arriving remote data is compared with.
final class LocalComparison {
    private let descriptor: Int32
    private var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    let size: UInt64

    /// Opens the regular file at `url` without following a symbolic link.
    init(_ url: URL) throws {
        descriptor = url.withUnsafeFileSystemRepresentation { path in path.map { open($0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC) } ?? -1 }
        guard descriptor >= 0 else { throw RemoteFileSystemError.io(String(cString: strerror(errno))) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            _ = Darwin.close(descriptor)
            throw RemoteFileSystemError.io(String(cString: strerror(EINVAL)))
        }
        size = UInt64(max(0, info.st_size))
    }

    func close() { _ = Darwin.close(descriptor) }

    /// Whether the file has exactly `data` at `offset`.
    func has(_ data: Data, at offset: UInt64) throws -> Bool {
        guard offset + UInt64(data.count) <= size else { return false }
        if buffer.count < data.count { buffer = [UInt8](repeating: 0, count: data.count) }
        var read = 0
        while read < data.count {
            let count = buffer.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress! + read, data.count - read, off_t(offset) + off_t(read)) }
            if count > 0 { read += count }
            else if count == 0 { return false }
            else if errno != EINTR { throw RemoteFileSystemError.io(String(cString: strerror(errno))) }
        }
        return data.withUnsafeBytes { remote in
            buffer.withUnsafeBytes { local in memcmp(remote.baseAddress, local.baseAddress, data.count) == 0 }
        }
    }
}

/// How the FTP and SFTP clients publish a downloaded file under its local name.
enum RemoteDownload {
    /// The regular file that has the local name, as it is now; nil when the name is free. Any
    /// other kind of entry is a conflict that no policy replaces.
    static func existingFile(at destination: URL) throws -> LocalFileOperations.EntryVersion? {
        let existing: LocalFileOperations.EntryVersion?
        do {
            existing = try LocalFileOperations().entryVersion(at: destination)
        } catch {
            throw RemoteFileSystemError.io(error.localizedDescription)
        }
        guard existing?.isRegularFile != false else { throw RemoteFileSystemError.conflict(destination.path) }
        return existing
    }

    /// Publishes the finished staged file. A name that was free must still be free, and a file
    /// that is replaced must still be `existing`, the file the download was told to replace,
    /// with nothing written to it since: a file that took the name during the transfer, or
    /// newer content, is never overwritten. The staged file does not outlive the call, unless
    /// it cannot be removed: the error then says where it remains. `created` is the staged
    /// file as the client created it; only that file is published, and only that file is
    /// removed under the staged name.
    static func publish(_ staging: URL, created: StagedEntry.Identity?, as destination: URL,
                        replacing existing: LocalFileOperations.EntryVersion?) throws {
        let installation: LocalFileOperations.Installation
        do {
            installation = try LocalFileOperations().install(staging, created: created, at: destination, replacing: existing)
        } catch {
            throw RemoteFileSystemError.io(error.localizedDescription)
        }
        guard installation != .installed else { return }
        // The clients have nobody to ask again. A staged file that cannot be removed is named.
        let refusal: Error = installation == .nameTaken ? RemoteFileSystemError.conflict(destination.path)
            : RemoteFileSystemError.io(LocalFileOperations.destinationChanged(destination).localizedDescription)
        guard let leftover = LocalFileOperations.leftover(afterRemoving: staging, created: created) else { throw refusal }
        throw RemoteFileSystemError.io("\(refusal.localizedDescription) \(leftover)")
    }
}

/// Injectable password storage keyed by a profile identifier.
public protocol RemoteCredentialStore: Sendable {
    /// Retrieves the password for a profile, or nil when none is stored.
    func password(for profileID: String) async throws -> String?

    /// Stores a password for a profile.
    func setPassword(_ password: String, for profileID: String) async throws

    /// Removes a stored password.
    func removePassword(for profileID: String) async throws
}

/// Stores profile passwords in the macOS Keychain generic-password class.
public struct KeychainRemoteCredentialStore: RemoteCredentialStore {
    private let service: String

    public init(service: String = Bundle.main.bundleIdentifier ?? "Wscommander") {
        self.service = service
    }

    public func password(for profileID: String) async throws -> String? {
        var query = baseQuery(profileID: profileID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw keychainError(status)
        }
        guard let data = result as? Data, let password = String(data: data, encoding: .utf8) else {
            throw RemoteFileSystemError.io(String(localized: "The Keychain password is not valid UTF-8.", bundle: .main, comment: "Remote file system error."))
        }
        return password
    }

    public func setPassword(_ password: String, for profileID: String) async throws {
        let query = baseQuery(profileID: profileID)
        let data = Data(password.utf8)
        let updateStatus = SecItemUpdate(
            query as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )
        if updateStatus == errSecSuccess {
            return
        }
        guard updateStatus == errSecItemNotFound else {
            throw keychainError(updateStatus)
        }
        var insert = query
        insert[kSecValueData as String] = data
        let status = SecItemAdd(insert as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw keychainError(status)
        }
    }

    public func removePassword(for profileID: String) async throws {
        let status = SecItemDelete(baseQuery(profileID: profileID) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw keychainError(status)
        }
    }

    private func baseQuery(profileID: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: profileID
        ]
    }

    private func keychainError(_ status: OSStatus) -> RemoteFileSystemError {
        .io(String(localized: "Keychain operation failed with status \(status).", bundle: .main, comment: "Remote file system error."))
    }
}
