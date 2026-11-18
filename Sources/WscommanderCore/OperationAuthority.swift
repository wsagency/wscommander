import Foundation

/// What a running automation API operation is still allowed to do.
///
/// The switches a request was allowed under can be turned off while its operation runs. An
/// operation that has not started is withdrawn (`AutomationOperationEvents.mayStart`). One that
/// runs may finish a file it is writing under its final name, and asks here before every later
/// step that changes files: the next file or item, an overwrite, a conflict answer its policy
/// gives, the publication of a staged file, the removal of a source. A permission that was
/// found off stays withdrawn for this operation, also when the switch is turned on again.
///
/// The rule for every caller: the authority is asked after each wait (a sheet, a listing, a
/// comparison, a transfer, a session, a turn on a connection), in the statement before the
/// change. What a stopped operation still does is undo its own unfinished steps: it removes
/// its staged files and gives an entry it had set aside its name back.
///
/// The engines read the authority of the operation they are running from `current`, which the
/// queues set for the operation's task. A task of its own does not inherit it: requests to a
/// server carry it as a value (`AuthorizedRemoteFileSystem`). Operations the user starts have
/// none and are never asked.
public final class OperationAuthority: @unchecked Sendable {
    /// Ends an operation whose permission was turned off while it ran.
    public struct Revoked: Error, LocalizedError, Equatable, Sendable {
        public init() {}
        public var errorDescription: String? {
            String(localized: "Stopped: permission revoked. A permission this operation needs was turned off in Settings > Automation while it was running.", bundle: .main, comment: "Operation failure when the user turned off an automation switch while an automation API operation was running. The operation stopped before its next change to files.")
        }
    }

    /// An Overwrite answer the operation's policy gave no longer holds: unattended overwriting
    /// was turned off before the file was replaced. The conflict is asked again, of the user.
    public struct AnswerWithdrawn: Error, Equatable, Sendable {
        public init() {}
    }

    /// The authority of the operation the current task is running; nil for one the user started.
    @TaskLocal public static var current: OperationAuthority?

    /// Asked immediately before an existing file is replaced on an Overwrite answer, by the
    /// engine or client that replaces it; `key` names the destination (`key(for:)`). The
    /// transfer before it can take long. The running operation must still be allowed to change
    /// files (`Revoked`), and an answer that was given without the user being asked about this
    /// file (by the operation's policy, or remembered from an "apply to all" answer) must
    /// still be one that may be given (`AnswerWithdrawn`). Nothing is asked for an operation
    /// the user started.
    public static func confirmReplacement(of key: String) throws {
        try current?.confirmReplacement(of: key)
    }

    func confirmReplacement(of key: String) throws {
        try requireFileChanges()
        guard confirmsReplacement(of: key) else { throw AnswerWithdrawn() }
    }

    /// How a destination is named in `confirmReplacement`: a local or remote file by its path,
    /// an archive entry by the archive's path and its own.
    static func key(for destination: PaneEntryReference) -> String {
        switch destination {
        case .local(let url): url.path
        case .remote(_, let path): path
        case .archive(let archiveURL, let path): archiveURL.path + "\0" + path
        }
    }

    private let lock = NSLock()
    private let permissions: @Sendable () -> AutomationPermissions
    /// The request's own removals (Trash, delete) were accepted without the user's confirmation.
    private let removesUnattended: Bool
    private var fileChangesWithdrawn = false
    private var unattendedWithdrawn = false
    /// Destinations whose Overwrite answer was given without the user being asked about that
    /// file: by the operation's policy, or remembered from an "apply to all" answer the user
    /// gave while unattended overwriting was allowed. Each is a grant that holds only while
    /// that is still allowed, and it is asked for as often as a step is about to rest on it.
    /// The user's own answer about the destination ends it.
    private var answeredUnattended: Set<String> = []

    /// `removesUnattended`: the request deletes or trashes without the user's confirmation, so
    /// each removal needs "Allow destructive operations without confirmation" as well.
    public init(permissions: @escaping @Sendable () -> AutomationPermissions, removesUnattended: Bool = false) {
        self.permissions = permissions
        self.removesUnattended = removesUnattended
    }

    /// One permission for everything the operation does: when it no longer holds, the
    /// operation stops before its next change. The queues use it for an operation that was
    /// given a start permission and no authority of its own.
    public convenience init(holds: @escaping @Sendable () -> Bool) {
        self.init(permissions: {
            let holds = holds()
            return AutomationPermissions(mutations: holds, unattendedDestructive: holds)
        }, removesUnattended: true)
    }

    /// Reads the switches. What is off now is withdrawn from here on.
    private func read() -> (fileChanges: Bool, unattended: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if !fileChangesWithdrawn || !unattendedWithdrawn {
            let current = permissions()
            if !current.mutations { fileChangesWithdrawn = true }
            if !current.unattendedDestructive { unattendedWithdrawn = true }
        }
        return (!fileChangesWithdrawn, !fileChangesWithdrawn && !unattendedWithdrawn)
    }

    /// Whether the operation may go on changing files ("Allow file changes", and the API itself).
    public func mayChangeFiles() -> Bool { read().fileChanges }

    /// Whether a conflict may still be answered with an overwrite without asking the user.
    public func mayActUnattended() -> Bool { read().unattended }

    /// Before a step that changes files.
    public func requireFileChanges() throws {
        guard read().fileChanges else { throw Revoked() }
    }

    /// Before a removal the request itself asked for (Trash, delete).
    public func requireRemoval() throws {
        let now = read()
        guard now.fileChanges, !removesUnattended || now.unattended else { throw Revoked() }
    }

    /// Whether the operation has been stopped, without reading the switches again.
    public var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return fileChangesWithdrawn || (removesUnattended && unattendedWithdrawn)
    }

    /// Overwrite was answered for this destination without the user being asked about it.
    func noteUnattendedAnswer(for key: String) {
        lock.lock()
        answeredUnattended.insert(key)
        lock.unlock()
    }

    /// The user answered the conflict about this destination.
    func noteUserAnswer(for key: String) {
        lock.lock()
        answeredUnattended.remove(key)
        lock.unlock()
    }

    /// False when Overwrite was answered for this destination without the user being asked
    /// about it, and that answer may no longer be given.
    func confirmsReplacement(of key: String) -> Bool {
        lock.lock()
        let unattended = answeredUnattended.contains(key)
        lock.unlock()
        return !unattended || mayActUnattended()
    }
}
