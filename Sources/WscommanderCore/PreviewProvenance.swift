import Foundation

/// Who changed what a pane shows: its location, its cursor, or its selection.
public enum PaneViewChangeOrigin: Sendable, Equatable {
    /// The user: a key or a click in the main window, or a command of the app's own.
    case user
    /// An automation client: a view method of the API, a command it ran, or a listing while
    /// an operation it queued has not finished.
    case automation
    /// Neither: a folder that changed on disk, a timer, a listing that arrived by itself.
    case ambient
}

/// Whether the preview the user opened may show the entry under a pane's cursor.
///
/// The Quick View pane follows the cursor, and Quick Look requests what an HTML file refers
/// to, also from the network. A client that moves the cursor would so make the app send a
/// request of its choosing. A pane therefore records who moved its cursor last: after an
/// automation client did, the preview is paused, and it stays paused until the user moves the
/// cursor or the selection, or asks for the preview again. Changes that are nobody's leave it
/// as it is.
public struct PreviewProvenance: Sendable, Equatable {
    public private(set) var isPausedByAutomation = false
    public private(set) var selectionIsFromAutomation = false

    public init() {}

    public mutating func record(_ origin: PaneViewChangeOrigin) {
        switch origin {
        case .automation:
            isPausedByAutomation = true
            selectionIsFromAutomation = true
        case .user:
            isPausedByAutomation = false
            selectionIsFromAutomation = false
        case .ambient: break
        }
    }

    /// Opening Quick View resumes that preview while retaining the recorded selection origin.
    public mutating func resumePreview() { isPausedByAutomation = false }
}

/// Whose turn of the main thread is running, for what it changes in a pane.
///
/// A change is attributed in the turn it is made in. What it starts and finishes later (a
/// listing, a cursor that is placed when the listing has arrived) carries the origin it was
/// started with (`origin(ofPendingWork:)`), so that a deferred step is not taken for the
/// user's because the user pressed a key in the meantime.
@MainActor
public enum ViewChangeTurn {
    private static var automationDepth = 0
    private static var userDepth = 0

    /// Whether an operation an automation client queued has not finished. While one has not,
    /// a listing that starts by itself (the folder changed) is the client's doing: what the
    /// operation writes or removes can change what lies under the cursor.
    public static var hasUnfinishedAutomationOperation: @MainActor () -> Bool = { false }

    /// Runs `body` as an automation client's doing.
    public static func automation<T>(_ body: () throws -> T) rethrows -> T {
        automationDepth += 1
        defer { automationDepth -= 1 }
        return try body()
    }

    /// Runs the command or event handler that responds to the user's input.
    public static func user<T>(_ body: () throws -> T) rethrows -> T {
        userDepth += 1
        defer { userDepth -= 1 }
        return try body()
    }

    /// The origin of what the running turn changes. `pending` is the origin of work that was
    /// started earlier and has not finished (nil: there is none).
    public static func origin(ofPendingWork pending: PaneViewChangeOrigin? = nil) -> PaneViewChangeOrigin {
        resolve(automationTurn: automationDepth > 0, userTurn: userDepth > 0,
                pending: pending, automationOperationUnfinished: hasUnfinishedAutomationOperation())
    }

    /// An automation client's change takes precedence. Pending work keeps its origin even
    /// while input is being handled. Ambient changes count as automation while a client's
    /// operation is unfinished.
    public nonisolated static func resolve(automationTurn: Bool, userTurn: Bool, pending: PaneViewChangeOrigin?,
                                           automationOperationUnfinished: Bool) -> PaneViewChangeOrigin {
        if automationTurn || pending == .automation { return .automation }
        if pending == .user || (pending == nil && userTurn) { return .user }
        return automationOperationUnfinished ? .automation : .ambient
    }
}
