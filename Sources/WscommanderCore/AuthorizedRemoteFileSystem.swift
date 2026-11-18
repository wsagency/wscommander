import Foundation

/// The remote file system a pane operation works on, with the operation's authority attached.
///
/// An automation API operation may lose its permission while it waits: for a session, a
/// listing, a comparison, a sheet, or a turn on the connection. Every request that changes
/// something on the server goes through here and is refused when the permission is gone, in
/// the step that makes the request, whatever waited before it. A download changes nothing
/// there, and writes to a name its caller staged; the caller asks before it publishes. The
/// authority is a value of this wrapper, so it is also asked in a task that does not inherit
/// the operation's task-local values, and it is handed on to the provider (`OperationAuthority.current`),
/// which asks once more after its own waits, directly before it sends the request.
///
/// `base` is the provider without the authority. It is for the one request a stopped operation
/// still makes: giving a source that was set aside its name back.
struct AuthorizedRemoteFileSystem: RemoteFileSystem {
    let base: any RemoteFileSystem
    /// Nil for an operation the user started: nothing is asked.
    let authority: OperationAuthority?

    private func changing<T>(removal: Bool = false, replacing key: String? = nil,
                             _ request: () async throws -> T) async throws -> T {
        guard let authority else { return try await request() }
        if removal { try authority.requireRemoval() } else { try authority.requireFileChanges() }
        if let key { try authority.confirmReplacement(of: key) }
        return try await OperationAuthority.$current.withValue(authority) { try await request() }
    }

    func list(path: String) async throws -> [RemoteEntry] { try await base.list(path: path) }

    func download(from remotePath: String, to localURL: URL, conflict: RemoteConflictPolicy,
                  progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
        try await base.download(from: remotePath, to: localURL, conflict: conflict, progress: progress)
    }

    func upload(from localURL: URL, to remotePath: String, conflict: RemoteConflictPolicy,
                progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
        try await changing { try await base.upload(from: localURL, to: remotePath, conflict: conflict, progress: progress) }
    }

    func makeDirectory(path: String) async throws {
        try await changing { try await base.makeDirectory(path: path) }
    }

    func delete(path: String, isDirectory: Bool) async throws {
        try await changing(removal: true) { try await base.delete(path: path, isDirectory: isDirectory) }
    }

    func rename(from sourcePath: String, to destinationPath: String) async throws {
        try await changing { try await base.rename(from: sourcePath, to: destinationPath) }
    }

    func renameAcceptingUnconfirmedName(from sourcePath: String, to destinationPath: String) async throws {
        try await changing { try await base.renameAcceptingUnconfirmedName(from: sourcePath, to: destinationPath) }
    }

    func canReplaceUploadedFile() async -> Bool { await base.canReplaceUploadedFile() }

    func canRenameReplacingFile() async -> Bool { await base.canRenameReplacingFile() }

    /// Replaces the file at `destinationPath`: an Overwrite answer nobody gave for that file
    /// must still be one that may be given.
    func renameReplacingFile(from sourcePath: String, to destinationPath: String) async throws {
        try await changing(replacing: destinationPath) { try await base.renameReplacingFile(from: sourcePath, to: destinationPath) }
    }

    func contentDigest(of path: String) async throws -> RemoteContentDigest? { try await base.contentDigest(of: path) }

    func content(of path: String, equals localURL: URL) async throws -> Bool { try await base.content(of: path, equals: localURL) }

    func disconnect() async { await base.disconnect() }
}
