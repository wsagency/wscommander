import Foundation

public struct AutomationAppInfo: Sendable, Equatable {
    public let name: String
    public let version: String
    public let build: String

    public init(name: String, version: String, build: String) {
        self.name = name
        self.version = version
        self.build = build
    }

    public var json: JSONValue { ["name": .string(name), "version": .string(version), "build": .string(build)] }
}

public struct AutomationTabState: Sendable {
    public let location: PaneLocation
    public let displayPath: String
    public let isActive: Bool

    public init(location: PaneLocation, displayPath: String, isActive: Bool) {
        self.location = location
        self.displayPath = displayPath
        self.isActive = isActive
    }
}

/// A value copy of what one pane shows.
public struct AutomationPaneState: Sendable {
    public var side: AutomationPaneSide
    public var isActive: Bool
    public var location: PaneLocation
    public var displayPath: String
    public var tabs: [AutomationTabState]
    public var viewMode: PaneViewMode
    public var sort: DirectorySort
    public var showsHiddenFiles: Bool
    public var listingGeneration: UInt64
    public var isLoading: Bool
    public var entryCount: Int
    public var cursor: PaneEntry?
    public var selectionCount: Int
    public var capabilities: PaneCapabilities
    public var connection: PaneConnectionState
    public var status: String
    public var git: GitSnapshot?

    public init(side: AutomationPaneSide, isActive: Bool, location: PaneLocation, displayPath: String,
                tabs: [AutomationTabState], viewMode: PaneViewMode, sort: DirectorySort, showsHiddenFiles: Bool,
                listingGeneration: UInt64, isLoading: Bool, entryCount: Int, cursor: PaneEntry?, selectionCount: Int,
                capabilities: PaneCapabilities, connection: PaneConnectionState, status: String, git: GitSnapshot? = nil) {
        self.side = side
        self.isActive = isActive
        self.location = location
        self.displayPath = displayPath
        self.tabs = tabs
        self.viewMode = viewMode
        self.sort = sort
        self.showsHiddenFiles = showsHiddenFiles
        self.listingGeneration = listingGeneration
        self.isLoading = isLoading
        self.entryCount = entryCount
        self.cursor = cursor
        self.selectionCount = selectionCount
        self.capabilities = capabilities
        self.connection = connection
        self.status = status
        self.git = git
    }

    public var json: JSONValue {
        var capabilityNames: [JSONValue] = []
        if capabilities.contains(.create) { capabilityNames.append("create") }
        if capabilities.contains(.rename) { capabilityNames.append("rename") }
        if capabilities.contains(.delete) { capabilityNames.append("delete") }
        if capabilities.contains(.write) { capabilityNames.append("write") }
        let connectionName: String
        switch connection {
        case .notApplicable: connectionName = "notApplicable"
        case .disconnected: connectionName = "disconnected"
        case .connecting: connectionName = "connecting"
        case .connected: connectionName = "connected"
        case .failed: connectionName = "failed"
        }
        return .compact([
            "pane": .string(side.rawValue),
            "active": .bool(isActive),
            "location": AutomationPath.json(location),
            "displayPath": .string(displayPath),
            "tabs": .array(tabs.enumerated().map { index, tab in
                ["index": .int(Int64(index)), "location": AutomationPath.json(tab.location),
                 "displayPath": .string(tab.displayPath), "active": .bool(tab.isActive)]
            }),
            "viewMode": .string(viewMode.rawValue),
            "sort": .string(sort.rawValue),
            "showsHiddenFiles": .bool(showsHiddenFiles),
            "listingGeneration": .int(Int64(clamping: listingGeneration)),
            "loading": .bool(isLoading),
            "entryCount": .int(Int64(entryCount)),
            "cursor": cursor.map(AutomationPath.json),
            "selectionCount": .int(Int64(selectionCount)),
            "capabilities": .array(capabilityNames),
            "connection": .string(connectionName),
            "git": git.map { snapshot in
                .compact(["branch": snapshot.branch.map(JSONValue.string), "oid": .string(snapshot.oid),
                          "changes": .int(Int64(snapshot.changes)),
                          "ahead": snapshot.ahead.map { .int(Int64($0)) },
                          "behind": snapshot.behind.map { .int(Int64($0)) }])
            },
            "status": .string(status)
        ])
    }
}

public struct AutomationWorkspaceState: Sendable {
    public let active: AutomationPaneSide
    public let left: AutomationPaneState
    public let right: AutomationPaneState

    public init(active: AutomationPaneSide, left: AutomationPaneState, right: AutomationPaneState) {
        self.active = active
        self.left = left
        self.right = right
    }

    public func pane(_ selector: AutomationPaneSelector) -> AutomationPaneState {
        switch selector {
        case .left: left
        case .right: right
        case .active: active == .left ? left : right
        case .inactive: active == .left ? right : left
        }
    }
}

public enum AutomationNavigationTarget: Sendable, Equatable {
    case location(PaneLocation)
    case action(AutomationNavigationAction)
}

public struct AutomationSelectionResult: Sendable {
    public let selected: [String]
    public let missing: [String]
    public let cursor: PaneEntry?

    public init(selected: [String], missing: [String], cursor: PaneEntry?) {
        self.selected = selected
        self.missing = missing
        self.cursor = cursor
    }
}

public struct AutomationCommandInfo: Sendable {
    public let id: CommandID
    public let title: String
    public let category: CommandCategory
    public let isAvailable: Bool

    public init(id: CommandID, title: String, category: CommandCategory, isAvailable: Bool) {
        self.id = id
        self.title = title
        self.category = category
        self.isAvailable = isAvailable
    }
}

/// The non-secret part of a saved remote profile.
public struct AutomationRemoteProfile: Sendable {
    public let id: String
    public let protocolName: String
    public let host: String
    public let port: Int
    public let username: String
    public let isConnected: Bool

    public init(id: String, protocolName: String, host: String, port: Int, username: String, isConnected: Bool) {
        self.id = id
        self.protocolName = protocolName
        self.host = host
        self.port = port
        self.username = username
        self.isConnected = isConnected
    }

    public init(profile: RemoteConnectionProfile, isConnected: Bool) {
        self.init(id: profile.id, protocolName: profile.protocolKind.rawValue, host: profile.host,
                  port: Int(profile.port), username: profile.username, isConnected: isConnected)
    }

    public var json: JSONValue {
        ["id": .string(id), "protocol": .string(protocolName), "host": .string(host), "port": .int(Int64(port)),
         "username": .string(username), "connected": .bool(isConnected)]
    }
}

/// An operation as the queue currently reports it.
public struct AutomationLiveOperation: Sendable {
    public let id: UUID
    public let title: String
    public let state: FileOperationQueueState
    public let progress: FileOperationProgress
    public let bytesPerSecond: Double?

    public init(id: UUID, title: String, state: FileOperationQueueState, progress: FileOperationProgress,
                bytesPerSecond: Double?) {
        self.id = id
        self.title = title
        self.state = state
        self.progress = progress
        self.bytesPerSecond = bytesPerSecond
    }
}

public enum AutomationSubmission: Sendable {
    case pane(PaneOperation)
    /// `protecting` is checked again for each item immediately before it is moved to the Trash.
    case trash(id: UUID, urls: [URL], protecting: ProtectedLocations)

    public var id: UUID {
        switch self {
        case .pane(let operation): operation.id
        case .trash(let id, _, _): id
        }
    }
}

/// The confirmation the user must give before a destructive submission is queued.
public enum AutomationConfirmation: String, Sendable {
    case trash, delete
}

public struct AutomationOperationItem: Sendable, Equatable {
    public let source: PaneEntryReference?
    public let destination: PaneEntryReference?
    public let outcome: String
    public let message: String?

    public var json: JSONValue {
        .compact(["source": source.map(AutomationPath.json), "destination": destination.map(AutomationPath.json),
                  "outcome": .string(outcome), "message": message.map(JSONValue.string)])
    }
}

public enum AutomationOperationReport: Sendable {
    case pane(PaneOperationReport)
    case file(FileOperationReport)

    var items: [AutomationOperationItem] {
        switch self {
        case .pane(let report):
            return report.items.map { item in
                let (outcome, message): (String, String?)
                switch item.outcome {
                case .completed: (outcome, message) = ("completed", nil)
                case .skipped: (outcome, message) = ("skipped", nil)
                case .cancelled: (outcome, message) = ("cancelled", nil)
                case .failed(let reason): (outcome, message) = ("failed", reason)
                case .unsupported(let reason): (outcome, message) = ("unsupported", reason)
                // Remote edits are UI-only. Never expose an unverified save as completed.
                case .uploadUnconfirmed: (outcome, message) = ("failed", nil)
                // A move that only copied: the copy is in place and the source was kept.
                case .copied(let reason): (outcome, message) = ("copied", reason)
                }
                return AutomationOperationItem(source: item.source, destination: item.destination,
                                               outcome: outcome, message: message)
            }
        case .file(let report):
            return report.items.map { item in
                let (outcome, message): (String, String?)
                switch item.outcome {
                case .completed: (outcome, message) = ("completed", nil)
                case .skipped: (outcome, message) = ("skipped", nil)
                case .cancelled: (outcome, message) = ("cancelled", nil)
                case .failed(let reason): (outcome, message) = ("failed", reason)
                case .partialOutput(_, let reason): (outcome, message) = ("partial", reason)
                }
                return AutomationOperationItem(source: item.source.map(PaneEntryReference.local),
                                               destination: item.destination.map(PaneEntryReference.local),
                                               outcome: outcome, message: message)
            }
        }
    }

    var state: String {
        let wasCancelled: Bool
        switch self {
        case .pane(let report): wasCancelled = report.wasCancelled
        case .file(let report): wasCancelled = report.wasCancelled
        }
        let outcomes = items.map(\.outcome)
        if wasCancelled || outcomes.contains("cancelled") { return "cancelled" }
        if outcomes.contains(where: { ["failed", "unsupported", "partial"].contains($0) }) { return "failed" }
        return "completed"
    }
}

/// Throws when a mutating request may no longer act: its connection has closed, it was
/// cancelled, or the permission it needs has been turned off. The dispatcher checks this when
/// it hands the request to the app, and the app calls it again in the same main-actor turn in
/// which it enqueues the operation, changes a queue row, or invokes a command, also after a
/// confirmation sheet. No turn of the main thread lies between this check and that step.
public typealias AutomationAuthorization = @Sendable () throws -> Void

/// Runs a check and the action it guards in one turn of the main thread.
///
/// `command.run` needs this: a command may open a modal dialog, so the request cannot wait for
/// it, and the invocation used to be sent to a later turn of the main queue after the
/// authorization had passed. A switch turned off between those two turns went unnoticed.
@MainActor
public enum AutomationMainTurn {
    private final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        func cancel() { lock.lock(); cancelled = true; lock.unlock() }
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    }

    /// Schedules one turn that calls `check` and, when it passes, `act` directly after it.
    /// Returns once `check` has passed, without waiting for `act`; throws what `check` throws,
    /// and then `act` is not called. `check` does not run in the caller's task, so a caller
    /// that was cancelled before the turn makes the turn throw `CancellationError` instead.
    ///
    /// The turn is a block of the main run loop, not of the main dispatch queue: a modal
    /// dialog that `act` runs would otherwise hold up everything else waiting for that queue,
    /// including the caller's return.
    public static func perform(check: @escaping @MainActor @Sendable () throws -> Void,
                               act: @escaping @MainActor @Sendable () -> Void) async throws {
        let cancellation = Cancellation()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                RunLoop.main.perform(inModes: [.common]) {
                    MainActor.assumeIsolated {
                        do {
                            if cancellation.isCancelled { throw CancellationError() }
                            try check()
                        } catch {
                            continuation.resume(throwing: error)
                            return
                        }
                        continuation.resume()
                        act()
                    }
                }
                CFRunLoopWakeUp(CFRunLoopGetMain())
            }
        } onCancel: {
            cancellation.cancel()
        }
    }
}

/// What the app reports back about a submission.
public struct AutomationOperationEvents: Sendable {
    /// Called by the app immediately before it enqueues the operation.
    public let authorize: AutomationAuthorization
    /// Whether the operation, once it has its queue row, may still start: the switches the
    /// request was allowed under are still on. The app asks it when a switch is turned off, to
    /// withdraw operations that have not started, and hands it to the queue, which asks it
    /// again immediately before it starts the operation. Unlike `authorize` it does not ask
    /// for the connection or the request, which a queued operation outlives.
    public let mayStart: @Sendable () -> Bool
    /// What the operation may still do once it runs. The app hands it to the queue with the
    /// operation, and asks it when a switch is turned off, so that a permission that was off
    /// once stays withdrawn for a running operation as well.
    public let authority: OperationAuthority
    /// The user confirmed and the operation entered the queue.
    public let confirmed: @Sendable () -> Void
    /// The user declined the confirmation; nothing was queued.
    public let declined: @Sendable () -> Void
    /// The queued operation ended.
    public let finished: @Sendable (AutomationOperationReport) -> Void
}

/// What the app must provide to the automation dispatcher. Implemented on the main actor by
/// the app's controller and by stubs in tests.
public protocol AutomationHost: AnyObject, Sendable {
    func appInfo() async -> AutomationAppInfo
    func workspaceState() async throws -> AutomationWorkspaceState
    /// The pane's displayed entries in display order, without the `..` row.
    func paneEntries(_ pane: AutomationPaneSelector) async throws -> (location: PaneLocation, entries: [PaneEntry])
    func paneSelection(_ pane: AutomationPaneSelector) async throws -> (cursor: PaneEntry?, entries: [PaneEntry])
    /// Lists a location through the app's providers without changing a pane.
    func list(_ location: PaneLocation) async throws -> [PaneEntry]
    func navigate(_ pane: AutomationPaneSelector, to target: AutomationNavigationTarget, selecting name: String?,
                  timeout: TimeInterval) async throws -> (state: AutomationPaneState, changed: Bool)
    func activate(_ pane: AutomationPaneSelector) async throws -> AutomationPaneSide
    func select(_ pane: AutomationPaneSelector, mode: AutomationSelectionMode, names: [String],
                pattern: String?) async throws -> AutomationSelectionResult
    func openTab(_ pane: AutomationPaneSelector, at location: PaneLocation?, timeout: TimeInterval) async throws -> AutomationPaneState
    func closeTab(_ pane: AutomationPaneSelector, index: Int?) async throws -> AutomationPaneState
    func selectTab(_ pane: AutomationPaneSelector, index: Int, timeout: TimeInterval) async throws -> AutomationPaneState
    /// Queues the submission, after the user's confirmation when one is required. Returns once
    /// the operation is queued or the confirmation is showing. `events.authorize` is called
    /// immediately before the enqueue: without a confirmation its error ends the call, and after
    /// a confirmation the submission is reported as declined.
    func submit(_ submission: AutomationSubmission, confirmation: AutomationConfirmation?, client: String,
                events: AutomationOperationEvents) async throws
    func liveOperations() async throws -> [AutomationLiveOperation]
    /// `authorize` is called immediately before the queue row is changed, and again in the turn
    /// that sends the control to the queue.
    func control(_ id: UUID, action: AutomationOperationAction, authorize: @escaping AutomationAuthorization) async throws -> Bool
    func commands() async throws -> [AutomationCommandInfo]
    /// `authorize` is called in the main-thread turn that invokes the command, directly before
    /// the invocation. Returns once the command has been invoked or refused, without waiting
    /// for a dialog the command opens.
    func runCommand(_ id: CommandID, authorize: @escaping AutomationAuthorization) async throws
    func remoteProfiles() async throws -> [AutomationRemoteProfile]
}

/// Remembers operations submitted through the API so their confirmation state and per-item
/// results stay readable after the queue has dropped them.
public final class AutomationOperationLedger: @unchecked Sendable {
    private enum Phase {
        case awaitingConfirmation, declined, queued
        case finished(state: String, items: [AutomationOperationItem])
    }
    private struct Record {
        let id: UUID
        let kind: String
        let title: String
        let client: String
        let itemCount: Int
        var phase: Phase
    }

    public static let maximumReportedItems = 500
    private let lock = NSLock()
    private var records: [Record] = []
    private let capacity: Int

    public init(capacity: Int = 200) { self.capacity = max(1, capacity) }

    func register(id: UUID, kind: String, title: String, client: String, itemCount: Int, awaitingConfirmation: Bool) {
        lock.lock()
        defer { lock.unlock() }
        records.append(Record(id: id, kind: kind, title: title, client: client, itemCount: itemCount,
                              phase: awaitingConfirmation ? .awaitingConfirmation : .queued))
        while records.count > capacity, let index = records.firstIndex(where: {
            switch $0.phase { case .finished, .declined: true; default: false }
        }) { records.remove(at: index) }
    }

    func forget(_ id: UUID) {
        lock.lock()
        records.removeAll { $0.id == id }
        lock.unlock()
    }

    private func update(_ id: UUID, _ phase: Phase) {
        lock.lock()
        if let index = records.firstIndex(where: { $0.id == id }) { records[index].phase = phase }
        lock.unlock()
    }

    func markQueued(_ id: UUID) { update(id, .queued) }
    func markDeclined(_ id: UUID) { update(id, .declined) }
    func finish(_ id: UUID, report: AutomationOperationReport) { update(id, .finished(state: report.state, items: report.items)) }

    private static func stateName(_ state: FileOperationQueueState) -> String {
        switch state {
        case .queued: "queued"
        case .running: "running"
        case .paused: "paused"
        case .completed: "completed"
        case .failed: "failed"
        case .cancelled: "cancelled"
        }
    }

    private static func progress(_ progress: FileOperationProgress) -> JSONValue {
        .compact(["completedItems": .int(Int64(progress.completedItems)), "totalItems": .int(Int64(progress.totalItems)),
                  "bytes": .int(progress.bytesCopied), "currentPath": progress.currentPath.map(JSONValue.string)])
    }

    private func status(_ record: Record, live: AutomationLiveOperation?) -> JSONValue {
        var state: String
        var items: [AutomationOperationItem]?
        switch record.phase {
        case .awaitingConfirmation: state = "awaitingConfirmation"
        case .declined: state = "declined"
        // A queued operation without a queue row was removed from the queue before it ran.
        case .queued: state = live.map { Self.stateName($0.state) } ?? "removed"
        case .finished(let finalState, let finalItems): (state, items) = (finalState, finalItems)
        }
        if case .queued = record.phase, let live, ["completed", "failed", "cancelled"].contains(Self.stateName(live.state)) {
            // The queue finished; the report arrives a moment later.
            state = "running"
        }
        let emptyProgress = FileOperationProgress(completedItems: 0, totalItems: record.itemCount, currentPath: nil, bytesCopied: 0)
        return .compact([
            "operationId": .string(record.id.uuidString),
            "kind": .string(record.kind),
            "title": .string(live?.title ?? record.title),
            "origin": "api",
            "client": .string(record.client),
            "state": .string(state),
            "progress": Self.progress(live?.progress ?? emptyProgress),
            "bytesPerSecond": live?.bytesPerSecond.map { .int(Int64($0)) },
            "items": items.map { .array($0.prefix(Self.maximumReportedItems).map(\.json)) },
            "itemsTruncated": items.map { $0.count > Self.maximumReportedItems ? .bool(true) : nil } ?? nil
        ])
    }

    /// Whether the operation was submitted through the API. Everything else that has a queue
    /// row is the user's, which a client may read (`origin: "user"`) and not control.
    public func isAutomationOperation(_ id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return records.contains { $0.id == id }
    }

    /// The status of one operation: an API submission, or a queue row the user started.
    public func status(of id: UUID, live: [AutomationLiveOperation]) -> JSONValue? {
        let liveOperation = live.first { $0.id == id }
        lock.lock()
        let record = records.first { $0.id == id }
        lock.unlock()
        if let record { return status(record, live: liveOperation) }
        return liveOperation.map(Self.userStatus)
    }

    /// Queue rows in queue order, followed by API submissions that have no row.
    public func statuses(live: [AutomationLiveOperation]) -> [JSONValue] {
        lock.lock()
        let records = self.records
        lock.unlock()
        let byID = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let liveIDs = Set(live.map(\.id))
        return live.map { operation in byID[operation.id].map { status($0, live: operation) } ?? Self.userStatus(operation) }
            + records.filter { !liveIDs.contains($0.id) }.map { status($0, live: nil) }
    }

    private static func userStatus(_ operation: AutomationLiveOperation) -> JSONValue {
        .compact(["operationId": .string(operation.id.uuidString), "kind": "user",
                  "title": .string(operation.title), "origin": "user",
                  "state": .string(stateName(operation.state)), "progress": progress(operation.progress),
                  "bytesPerSecond": operation.bytesPerSecond.map { .int(Int64($0)) }])
    }
}
