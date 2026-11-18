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

    public init() {}

    public mutating func record(_ origin: PaneViewChangeOrigin) {
        switch origin {
        case .automation: isPausedByAutomation = true
        case .user: isPausedByAutomation = false
        case .ambient: break
        }
    }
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
    private static var userInputEvents = 0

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

    /// Runs `body` as the user's doing: a command the app invokes for a menu, a key, or a button.
    public static func user<T>(_ body: () throws -> T) rethrows -> T {
        userDepth += 1
        defer { userDepth -= 1 }
        return try body()
    }

    /// A key or mouse event of the user's is about to be handled. What its handling changes
    /// is the user's; that ends with the turn of the main thread the event is handled in.
    public static func userInputArrived() {
        userInputEvents += 1
        DispatchQueue.main.async { MainActor.assumeIsolated { userInputEvents -= 1 } }
    }

    /// The origin of what the running turn changes. `pending` is the origin of work that was
    /// started earlier and has not finished (nil: there is none).
    public static func origin(ofPendingWork pending: PaneViewChangeOrigin? = nil) -> PaneViewChangeOrigin {
        resolve(automationTurn: automationDepth > 0, userTurn: userDepth > 0 || userInputEvents > 0,
                pending: pending, automationOperationUnfinished: hasUnfinishedAutomationOperation())
    }

    /// An automation client's doing counts first: its turn, and what it started earlier. Then
    /// the user's. A change that is nobody's is the client's while an operation it queued
    /// has not finished.
    public nonisolated static func resolve(automationTurn: Bool, userTurn: Bool, pending: PaneViewChangeOrigin?,
                                           automationOperationUnfinished: Bool) -> PaneViewChangeOrigin {
        if automationTurn || pending == .automation { return .automation }
        if userTurn || pending == .user { return .user }
        return automationOperationUnfinished ? .automation : .ambient
    }
}
