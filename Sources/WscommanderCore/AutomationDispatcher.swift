import Darwin
import Foundation

/// Receives the lines of one connection and sends its replies.
public protocol AutomationConnectionHandling: AnyObject, Sendable {
    func receive(_ line: Data, reply: @escaping @Sendable (Data) -> Void)
    func receiverForBatch(reply: @escaping @Sendable (Data) -> Void) -> (Data) -> Void
    func closed()
}

public extension AutomationConnectionHandling {
    func receiverForBatch(reply: @escaping @Sendable (Data) -> Void) -> (Data) -> Void {
        { [self] line in receive(line, reply: reply) }
    }
}

/// Bounds the requests that run at the same time and that wait for a turn, for each connection
/// and across all of them. A request beyond the bounds is refused; it is never queued without limit.
final class AutomationRequestGate: @unchecked Sendable {
    struct Limits: Sendable {
        var runningPerConnection = AutomationAPI.maximumRunningRequestsPerConnection
        var waitingPerConnection = AutomationAPI.maximumWaitingRequestsPerConnection
        var running = AutomationAPI.maximumRunningRequests
        var waiting = AutomationAPI.maximumWaitingRequests
    }

    private struct Waiter {
        let id: UInt64
        let connection: ObjectIdentifier
        let continuation: CheckedContinuation<Void, Error>
    }

    private let limits: Limits
    private let lock = NSLock()
    private var admitted: [ObjectIdentifier: Int] = [:]
    private var running: [ObjectIdentifier: Int] = [:]
    private var waiters: [Waiter] = []
    private var nextWaiterID: UInt64 = 0

    init(limits: Limits = Limits()) { self.limits = limits }

    private var admittedCount: Int { admitted.values.reduce(0, +) }
    private var runningCount: Int { running.values.reduce(0, +) }

    private func mayRun(_ connection: ObjectIdentifier) -> Bool {
        running[connection, default: 0] < limits.runningPerConnection && runningCount < limits.running
    }

    /// Counts a new request against the limits, or refuses it. Every admitted request must end with `leave`.
    func admit(_ connection: ObjectIdentifier) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard admitted[connection, default: 0] < limits.runningPerConnection + limits.waitingPerConnection,
              admittedCount < limits.running + limits.waiting else { return false }
        admitted[connection, default: 0] += 1
        return true
    }

    /// Waits until the admitted request may run. Throws when its task is cancelled first.
    func waitForTurn(_ connection: ObjectIdentifier) async throws {
        lock.lock()
        nextWaiterID += 1
        let id = nextWaiterID
        lock.unlock()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                } else if mayRun(connection) {
                    running[connection, default: 0] += 1
                    lock.unlock()
                    continuation.resume()
                } else {
                    waiters.append(Waiter(id: id, connection: connection, continuation: continuation))
                    lock.unlock()
                }
            }
        } onCancel: {
            lock.lock()
            let waiter = waiters.firstIndex { $0.id == id }.map { waiters.remove(at: $0) }
            lock.unlock()
            waiter?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Ends an admitted request. `ran` is whether `waitForTurn` returned for it.
    func leave(_ connection: ObjectIdentifier, ran: Bool) {
        lock.lock()
        func decrement(_ counts: inout [ObjectIdentifier: Int]) {
            let remaining = counts[connection, default: 0] - 1
            counts[connection] = remaining > 0 ? remaining : nil
        }
        decrement(&admitted)
        if ran { decrement(&running) }
        // Waiting requests start in arrival order, skipping connections that are at their own limit.
        var ready: [Waiter] = []
        var index = 0
        while index < waiters.count, runningCount < limits.running {
            if mayRun(waiters[index].connection) {
                let waiter = waiters.remove(at: index)
                running[waiter.connection, default: 0] += 1
                ready.append(waiter)
            } else {
                index += 1
            }
        }
        lock.unlock()
        ready.forEach { $0.continuation.resume() }
    }
}

/// One client connection: its identity and its in-flight requests.
public final class AutomationSession: AutomationConnectionHandling, @unchecked Sendable {
    public let processID: Int32
    private let dispatcher: AutomationDispatcher
    private let lock = NSLock()
    private var name: String?
    private var tasks: [AutomationRequestID: Task<Void, Never>] = [:]
    private var isClosed = false
    private let onIdentified: @Sendable (String) -> Void

    public init(dispatcher: AutomationDispatcher, processID: Int32,
                onIdentified: @escaping @Sendable (String) -> Void = { _ in }) {
        self.dispatcher = dispatcher
        self.processID = processID
        self.onIdentified = onIdentified
    }

    /// The name the client gave in `api.hello`, or its process id.
    public var clientLabel: String {
        lock.lock()
        defer { lock.unlock() }
        return name ?? "pid \(processID)"
    }

    func identify(as newName: String) {
        // The name is shown to the user: keep it to one printable line.
        let cleaned = AutomationAuditLog.singleLine(newName, limit: 80)
        guard !cleaned.isEmpty else { return }
        lock.lock()
        name = cleaned
        lock.unlock()
        onIdentified(cleaned)
    }

    private enum Admission {
        case started, closed, duplicate, busy
    }

    public func receive(_ line: Data, reply: @escaping @Sendable (Data) -> Void) {
        receiverForBatch(reply: reply)(line)
    }

    /// One socket read can carry several requests. A pause or a change of identity
    /// during decoding must not grant fresh access to the rest of that read.
    public func receiverForBatch(reply: @escaping @Sendable (Data) -> Void) -> (Data) -> Void {
        let context = dispatcher.captureContext(for: self)
        return { [self] line in receive(line, context: context, reply: reply) }
    }

    private func receive(_ line: Data, context: AutomationDispatcher.RequestContext,
                         reply: @escaping @Sendable (Data) -> Void) {
        switch AutomationRequest.decode(line) {
        case .failure(let rejection):
            dispatcher.audit(context, method: "(invalid)", tier: "", outcome: rejection.error.code.rawValue)
            reply(AutomationResponse.failure(id: rejection.id, error: rejection.error))
        case .success(let request):
            guard let id = request.id else {
                if request.method == "api.cancel", let target = request.params["id"].flatMap(AutomationRequestID.init(json:)) {
                    lock.lock()
                    let task = tasks[target]
                    lock.unlock()
                    task?.cancel()
                }
                return
            }
            let gate = dispatcher.gate, connection = ObjectIdentifier(self)
            lock.lock()
            let admission: Admission
            if isClosed {
                admission = .closed
            } else if tasks[id] != nil {
                // Replacing the tracked task would leave the first one running with nothing to cancel it.
                admission = .duplicate
            } else if !gate.admit(connection) {
                admission = .busy
            } else {
                admission = .started
                tasks[id] = Task { [self] in
                    let outcome: Result<JSONValue, AutomationError>
                    do {
                        try await gate.waitForTurn(connection)
                        outcome = await dispatcher.perform(request, session: self, context: context)
                        gate.leave(connection, ran: true)
                    } catch {
                        gate.leave(connection, ran: false)
                        outcome = .failure(AutomationError(mapping: error))
                        dispatcher.audit(context, method: request.method, tier: "",
                                         outcome: AutomationErrorCode.cancelled.rawValue)
                    }
                    finished(id)
                    switch outcome {
                    case .success(let result): reply(AutomationResponse.success(id: id, result: result))
                    case .failure(let error): reply(AutomationResponse.failure(id: id, error: error))
                    }
                }
            }
            lock.unlock()
            let refusal: AutomationError
            switch admission {
            case .started, .closed: return
            case .duplicate:
                refusal = AutomationError(.invalidRequest, "A request with this id is still running on this connection. Use a new id for each request.")
            case .busy:
                refusal = AutomationError(.busy, "Too many requests are running or waiting (at most \(AutomationAPI.maximumRunningRequestsPerConnection + AutomationAPI.maximumWaitingRequestsPerConnection) per connection and \(AutomationAPI.maximumRunningRequests + AutomationAPI.maximumWaitingRequests) in total). Wait for replies before sending more.")
            }
            dispatcher.audit(context, method: request.method, tier: "", outcome: refusal.code.rawValue)
            reply(AutomationResponse.failure(id: id, error: refusal))
        }
    }

    private func finished(_ id: AutomationRequestID) {
        lock.lock()
        tasks[id] = nil
        lock.unlock()
    }

    /// False once the connection has closed.
    var isOpen: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !isClosed
    }

    /// Starts background work that belongs to this connection (a search), unless the connection
    /// has closed or the request was cancelled. `closed()` takes the same lock before it stops the
    /// connection's searches, so whatever starts here is stopped by it, and nothing starts after it.
    func startOwnedWork<T>(_ start: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed, !Task.isCancelled else { throw CancellationError() }
        return try start()
    }

    /// Cancels every request of the connection and the searches it started. Nothing starts afterwards.
    public func closed() {
        lock.lock()
        isClosed = true
        let pending = Array(tasks.values)
        lock.unlock()
        pending.forEach { $0.cancel() }
        dispatcher.connectionClosed(self)
    }
}

/// Validates, authorizes, and routes automation API requests. Runs off the main actor;
/// view and queue work is delegated to the host.
public final class AutomationDispatcher: @unchecked Sendable {
    private let host: any AutomationHost
    private let settings: @Sendable () -> AutomationPermissions
    private let activity = AutomationActivity()
    public var activeRequests: [AutomationActiveRequest] { activity.active }
    public func setWritesPaused(_ paused: Bool) { activity.setPaused(paused) }

    fileprivate struct RequestContext: Sendable {
        let permissions: @Sendable () -> AutomationPermissions
        let client: String
        let processID: Int32
    }

    fileprivate func captureContext(for session: AutomationSession) -> RequestContext {
        RequestContext(permissions: activity.capture(settings), client: session.clientLabel, processID: session.processID)
    }

    @TaskLocal private static var requestContext: RequestContext?
    private var permissions: @Sendable () -> AutomationPermissions {
        Self.requestContext?.permissions ?? activity.capture(settings)
    }

    private let auditLog: AutomationAuditLog?
    let searches = AutomationSearchSessions()
    public let ledger = AutomationOperationLedger()
    private let protectedLocations: ProtectedLocations
    let gate = AutomationRequestGate()

    public init(host: any AutomationHost, permissions: @escaping @Sendable () -> AutomationPermissions,
                auditLog: AutomationAuditLog? = nil, homeDirectory: String = NSHomeDirectory()) {
        self.host = host
        self.settings = permissions
        self.auditLog = auditLog
        protectedLocations = ProtectedLocations(homeDirectory: homeDirectory)
    }

    /// Stops background work started for clients.
    public func shutdown() { activity.stop(); searches.shutdown() }

    func connectionClosed(_ session: AutomationSession) { searches.stopAll(startedBy: ObjectIdentifier(session)) }

    fileprivate func audit(_ context: RequestContext, method: String, tier: String,
                           validatedParams: JSONValue = .null, outcome: String, durationMS: Int = 0) {
        // Do not display unrecognized method names or fields from an unvalidated request.
        let name = AutomationMethod.named(method)?.rawValue ?? "(invalid)"
        let safeParams: JSONValue = outcome == AutomationErrorCode.invalidParams.rawValue ? .null : validatedParams
        auditLog?.record(client: context.client, processID: context.processID, method: name, tier: tier,
                         target: AutomationAuditLog.target(of: safeParams), outcome: outcome, durationMS: durationMS)
    }

    /// Whether the request a piece of code works for was cancelled. `Task.isCancelled` answers
    /// that only inside the request's task; the app also asks from a later main-thread turn
    /// (the one that invokes a command), where there is no such task.
    private final class RequestCancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        func cancel() { lock.lock(); cancelled = true; lock.unlock() }
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    }

    @TaskLocal private static var requestCancellation: RequestCancellation?

    public func perform(_ request: AutomationRequest, session: AutomationSession) async -> Result<JSONValue, AutomationError> {
        await perform(request, session: session, context: captureContext(for: session))
    }

    fileprivate func perform(_ request: AutomationRequest, session: AutomationSession,
                             context: RequestContext) async -> Result<JSONValue, AutomationError> {
        let cancellation = RequestCancellation()
        return await withTaskCancellationHandler {
            await Self.$requestContext.withValue(context) {
                await Self.$requestCancellation.withValue(cancellation) { await performTracked(request, session: session, context: context) }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    private func performTracked(_ request: AutomationRequest, session: AutomationSession,
                                context: RequestContext) async -> Result<JSONValue, AutomationError> {
        guard let method = AutomationMethod.named(request.method) else {
            audit(context, method: request.method, tier: "", outcome: AutomationErrorCode.methodNotFound.rawValue)
            return .failure(AutomationError(.methodNotFound, "Unknown method: \(request.method)"))
        }
        let active = AutomationActiveRequest(client: context.client, method: method, started: .now)
        activity.begin(active)
        var validatedParams: JSONValue = .null
        var tier = method.descriptor.tier.rawValue
        let outcome: Result<JSONValue, AutomationError>
        do {
            guard !activity.isStopped else { throw CancellationError() }
            try AutomationSchemaValidator.validate(request.params, against: method.descriptor.schema)
            validatedParams = request.params
            if method.descriptor.tier == .mutating, !permissions().mutations {
                throw AutomationError(.permissionDenied,
                    "\(method.rawValue) changes files. This request requires \"Allow file changes\" in Settings > Automation and uninterrupted write access.")
            }
            try Task.checkCancellation()
            outcome = .success(try await run(method, Parameters(request.params), session: session, tier: &tier))
        } catch {
            outcome = .failure(AutomationError(mapping: error))
        }
        let result: String
        switch outcome {
        case .success: result = "ok"
        case .failure(let error): result = error.code.rawValue
        }
        activity.end(active.id)
        let elapsed = active.started.duration(to: .now).components
        let durationMS = Int(elapsed.seconds) * 1000 + Int(elapsed.attoseconds / 1_000_000_000_000_000)
        audit(context, method: method.rawValue, tier: tier, validatedParams: validatedParams, outcome: result, durationMS: durationMS)
        return outcome
    }

    // MARK: Parameters

    struct Parameters {
        let value: JSONValue
        init(_ value: JSONValue) { self.value = value }

        func has(_ key: String) -> Bool { value[key] != nil }
        func string(_ key: String) -> String? { value[key]?.stringValue }
        func int(_ key: String, default fallback: Int) -> Int { value[key]?.intValue ?? fallback }
        func bool(_ key: String, default fallback: Bool) -> Bool { value[key]?.boolValue ?? fallback }
        func pane(_ key: String = "pane") -> AutomationPaneSelector? {
            string(key).flatMap(AutomationPaneSelector.init(rawValue:))
        }
        func location(_ key: String) throws -> PaneLocation? {
            try value[key].map { try AutomationPath.location($0, at: "params.\(key)") }
        }
        func reference(_ key: String) throws -> PaneEntryReference? {
            try value[key].map { try AutomationPath.reference($0, at: "params.\(key)") }
        }
        func references(_ key: String) throws -> [PaneEntryReference] {
            try (value[key]?.arrayValue ?? []).enumerated().map { index, element in
                try AutomationPath.reference(element, at: "params.\(key)[\(index)]")
            }
        }
        func name(_ key: String) throws -> String? {
            try string(key).map { try AutomationPath.name($0, at: "params.\(key)") }
        }
        func timeout() -> TimeInterval { TimeInterval(int("timeoutMs", default: 10_000)) / 1000 }
        func uuid(_ key: String) throws -> UUID {
            guard let id = string(key).flatMap(UUID.init(uuidString:)) else {
                throw AutomationError(.invalidParams, "params.\(key) is not a valid identifier.", path: "params.\(key)")
            }
            return id
        }
        func conflictPolicy() -> PaneConflictPolicy {
            string("onConflict").flatMap(PaneConflictPolicy.init(rawValue:)) ?? .ask
        }
        /// Requires exactly one of two alternative parameters.
        func exactlyOne(_ first: String, _ second: String) throws {
            guard has(first) != has(second) else {
                throw AutomationError(.invalidParams, "Pass exactly one of params.\(first) and params.\(second).", path: "params")
            }
        }
    }

    // MARK: Checks

    private func invalid(_ path: String, _ message: String) -> AutomationError {
        AutomationError(.invalidParams, "\(path) \(message)", path: path)
    }

    private func localPath(_ reference: PaneEntryReference, at path: String, what: String) throws -> String {
        guard case .local(let url) = reference else {
            throw AutomationError(.unsupportedLocation, "\(path): \(what) supports local paths only.", path: path)
        }
        return url.path
    }

    private func localPath(_ location: PaneLocation, at path: String, what: String) throws -> String {
        guard case .local(let url) = location else {
            throw AutomationError(.unsupportedLocation, "\(path): \(what) supports local folders only.", path: path)
        }
        return url.path
    }

    private func requireExists(_ path: String, at parameter: String, directory: Bool? = nil) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            throw AutomationError(.notFound, "\(parameter): no such file or directory: \(path)", path: parameter)
        }
        guard let directory else { return }
        var resolved = stat()
        let isDirectory = stat(path, &resolved) == 0 && resolved.st_mode & S_IFMT == S_IFDIR
        if directory, !isDirectory { throw invalid(parameter, "must be an existing folder") }
        if !directory, resolved.st_mode & S_IFMT != S_IFREG { throw invalid(parameter, "must be a regular file") }
    }

    private func requireConnected(_ profiles: Set<String>) async throws {
        guard !profiles.isEmpty else { return }
        let known = try await host.remoteProfiles()
        for id in profiles.sorted() {
            guard let profile = known.first(where: { $0.id == id }) else {
                throw AutomationError(.notFound, "No remote profile with id \(id).")
            }
            guard profile.isConnected else {
                throw AutomationError(.notConnected, "Remote profile \(id) is not connected. The user connects it in WS Commander (File > Connect to Remote).")
            }
        }
    }

    private func profiles(_ references: [PaneEntryReference], _ location: PaneLocation? = nil) -> Set<String> {
        var result = Set(references.compactMap { reference -> String? in
            if case .remote(let profile, _) = reference { return profile }
            return nil
        })
        if case .remote(let profile, _)? = location { result.insert(profile) }
        return result
    }

    private func localPaths(_ references: [PaneEntryReference]) -> [String] {
        references.compactMap { reference in
            if case .local(let url) = reference { return url.path }
            return nil
        }
    }

    /// Refuses entries whose removal or renaming would take a top-level folder, a volume, or Home away.
    private func refuseProtected(_ references: [PaneEntryReference], at parameter: String) throws {
        if let refusal = protectedLocations.refusals(for: localPaths(references)).compactMap({ $0 }).first {
            throw AutomationError(.unsupportedLocation,
                "\(parameter): \(refusal.path) is a top-level folder, a volume, or the home folder (or a folder that contains it) and cannot be moved, renamed, or deleted through the API.",
                path: parameter)
        }
    }

    private func checkSources(_ references: [PaneEntryReference], at parameter: String) async throws {
        func kind(_ reference: PaneEntryReference) -> String {
            switch reference {
            case .local: "local"
            case .archive(let archiveURL, _): "archive:\(archiveURL.path)"
            case .remote(let profile, _): "remote:\(profile)"
            }
        }
        guard Set(references.map(kind)).count == 1 else {
            throw invalid(parameter, "must all be local, or all in one archive, or all on one remote profile")
        }
        for (index, reference) in references.enumerated() {
            switch reference {
            case .local(let url): try requireExists(url.path, at: "\(parameter)[\(index)]")
            case .archive(let archiveURL, _): try requireExists(archiveURL.path, at: "\(parameter)[\(index)].archive", directory: false)
            case .remote: break
            }
        }
        try await requireConnected(profiles(references))
    }

    private func checkDestination(_ location: PaneLocation, at parameter: String) async throws {
        switch location {
        case .local(let url): try requireExists(url.path, at: parameter, directory: true)
        case .archive(let archiveURL, _): try requireExists(archiveURL.path, at: "\(parameter).archive", directory: false)
        case .remote: try await requireConnected(profiles([], location))
        }
    }

    private func checkConflictPolicy(_ policy: PaneConflictPolicy) throws {
        guard policy == .overwrite || policy == .overwriteOlder, !permissions().unattendedDestructive else { return }
        throw AutomationError(.destructiveNotAllowed,
            "onConflict \"\(policy.rawValue)\" replaces existing items without asking. Use \"ask\" (the user decides in WS Commander), \"skip\" or \"keepBoth\", or the user can enable \"Allow destructive operations without confirmation\" in Settings > Automation.",
            path: "params.onConflict")
    }

    private func title(_ kind: String, _ references: [PaneEntryReference], fallback: String = "") -> String {
        func name(_ reference: PaneEntryReference) -> String {
            switch reference {
            case .local(let url): url.lastPathComponent
            case .archive(let archiveURL, let path): path.isEmpty ? archiveURL.lastPathComponent : (path as NSString).lastPathComponent
            case .remote(_, let path): (path as NSString).lastPathComponent
            }
        }
        guard let first = references.first else { return "\(kind) \(fallback)" }
        return references.count == 1 ? "\(kind) \(name(first))" : "\(kind) \(name(first)) (+\(references.count - 1) more)"
    }

    /// The check a mutating request must pass again right before it acts, because the checks
    /// made when it arrived can be stale by then: the request may have waited for the app, for
    /// a turn, or for the user's confirmation. The connection must be open, the request not
    /// cancelled, "Allow file changes" still on, and, where the request relies on it
    /// (`unattendedDestructive`), "Allow destructive operations without confirmation" still on.
    /// Turning the API off closes every connection and withdraws both permissions. The check
    /// can be called from anywhere: it does not rely on running inside the request's task.
    /// `mutations: false` is for a view command, which needs only an open, uncancelled request.
    private func authorization(for session: AutomationSession, method: String, mutations: Bool = true,
                               unattendedDestructive: Bool = false) -> AutomationAuthorization {
        let permissions = self.permissions
        let cancellation = Self.requestCancellation
        let activity = self.activity
        return {
            guard !activity.isStopped, session.isOpen, !Task.isCancelled, cancellation?.isCancelled != true else { throw CancellationError() }
            guard mutations else { return }
            let current = permissions()
            guard current.mutations else {
                throw AutomationError(.permissionDenied,
                    "\(method) changes files. This request requires \"Allow file changes\" in Settings > Automation and uninterrupted write access.")
            }
            guard !unattendedDestructive || current.unattendedDestructive else {
                throw AutomationError(.destructiveNotAllowed,
                    "\(method) was not started: the user turned off \"Allow destructive operations without confirmation\" in Settings > Automation.")
            }
        }
    }

    private func submit(_ method: AutomationMethod, kind: String, _ submission: AutomationSubmission, title: String, itemCount: Int,
                        confirmation: AutomationConfirmation?, session: AutomationSession) async throws -> JSONValue {
        let id = submission.id, ledger = self.ledger
        // Without the third switch the request would have been refused (an overwriting conflict
        // policy) or would wait for the user's confirmation (Trash, delete).
        let reliesOnUnattended: Bool
        // A Trash or delete the user did not confirm needs the third switch for each removal.
        let removesUnattended: Bool
        switch submission {
        case .pane(let operation):
            removesUnattended = operation.kind == .delete && confirmation == nil
            reliesOnUnattended = operation.conflictPolicy == .overwrite || operation.conflictPolicy == .overwriteOlder
                || removesUnattended
        case .trash:
            removesUnattended = confirmation == nil
            reliesOnUnattended = removesUnattended
        }
        let authorize = authorization(for: session, method: method.rawValue, unattendedDestructive: reliesOnUnattended)
        try authorize()
        let permissions = self.permissions
        let mayStart: @Sendable () -> Bool = {
            let current = permissions()
            return current.mutations && (!reliesOnUnattended || current.unattendedDestructive)
        }
        guard let context = Self.requestContext else { throw CancellationError() }
        ledger.register(id: id, kind: kind, title: title, client: context.client, itemCount: itemCount,
                        awaitingConfirmation: confirmation != nil)
        do {
            try await host.submit(submission, confirmation: confirmation, client: context.client,
                                  events: AutomationOperationEvents(authorize: authorize, mayStart: mayStart,
                                                                    authority: OperationAuthority(permissions: permissions,
                                                                                                  removesUnattended: removesUnattended),
                                                                    confirmed: { ledger.markQueued(id) },
                                                                    declined: { ledger.markDeclined(id) },
                                                                    finished: { ledger.finish(id, report: $0) }))
        } catch {
            ledger.forget(id)
            throw error
        }
        let live = (try? await host.liveOperations()) ?? []
        return ledger.status(of: id, live: live) ?? .object([:])
    }

    private func paged(_ entries: [PaneEntry], _ parameters: Parameters, location: PaneLocation? = nil,
                       extra: [String: JSONValue] = [:]) -> JSONValue {
        let page = AutomationPage(entries, offset: parameters.int("offset", default: 0),
                                  limit: parameters.int("limit", default: 500))
        var result = extra
        result["entries"] = .array(page.items.map(AutomationPath.json))
        result["total"] = .int(Int64(page.total))
        result["offset"] = .int(Int64(page.offset))
        if let next = page.nextOffset { result["nextOffset"] = .int(Int64(next)) }
        if let location { result["location"] = AutomationPath.json(location) }
        return .object(result)
    }

    private func merged(_ state: AutomationPaneState, _ extra: [String: JSONValue] = [:]) -> JSONValue {
        var result = state.json.objectValue ?? [:]
        extra.forEach { result[$0.key] = $0.value }
        return .object(result)
    }

    // MARK: Methods

    private func run(_ method: AutomationMethod, _ parameters: Parameters, session: AutomationSession,
                     tier: inout String) async throws -> JSONValue {
        switch method {
        case .hello:
            if let requested = parameters.value["apiVersion"]?.intValue, requested != AutomationAPI.version {
                throw AutomationError(.unsupportedVersion, "This app provides automation API version \(AutomationAPI.version), not \(requested).")
            }
            if let name = parameters.value["client"]?["name"]?.stringValue { session.identify(as: name) }
            return ["apiVersion": .int(Int64(AutomationAPI.version)), "app": await host.appInfo().json,
                    "permissions": permissions().json]

        case .methods:
            return ["apiVersion": .int(Int64(AutomationAPI.version)),
                    "methods": .array(AutomationMethod.allCases.map(\.catalogEntry))]

        case .appState:
            let state = try await host.workspaceState()
            let pending = try await host.liveOperations().filter {
                $0.state == .queued || $0.state == .running || $0.state == .paused
            }.count
            return ["activePane": .string(state.active.rawValue),
                    "panes": ["left": state.left.json, "right": state.right.json],
                    "permissions": permissions().json, "pendingOperations": .int(Int64(pending))]

        case .paneList:
            try parameters.exactlyOne("pane", "location")
            if let pane = parameters.pane() {
                let listing = try await host.paneEntries(pane)
                return paged(listing.entries, parameters, location: listing.location)
            }
            let location = try parameters.location("location")!
            try await requireConnected(profiles([], location))
            let includeHidden = parameters.bool("includeHidden", default: false)
            let entries = try await host.list(location)
                .filter { includeHidden || !$0.name.hasPrefix(".") }
                .sorted { first, second in
                    if (first.kind == .directory) != (second.kind == .directory) { return first.kind == .directory }
                    return first.name.localizedStandardCompare(second.name) == .orderedAscending
                }
            return paged(entries, parameters, location: location)

        case .paneSelection:
            let selection = try await host.paneSelection(parameters.pane()!)
            return paged(selection.entries, parameters,
                         extra: selection.cursor.map { ["cursor": AutomationPath.json($0)] } ?? [:])

        case .fileInfo:
            let reference = try parameters.reference("path")!
            let parent: PaneLocation
            switch reference {
            case .local(let url):
                return try AutomationFileService.info(path: url.path)
            case .archive(let archiveURL, let path):
                guard !path.isEmpty else {
                    throw AutomationError(.unsupportedLocation, "Describe the archive file itself with a local path.", path: "params.path")
                }
                let inner = (path as NSString).deletingLastPathComponent
                parent = .archive(archiveURL: archiveURL, innerPath: inner == "." ? "" : inner)
            case .remote(let profile, let path):
                guard path != "/" else {
                    throw AutomationError(.unsupportedLocation, "The remote root has no metadata.", path: "params.path")
                }
                let folder = (path as NSString).deletingLastPathComponent
                parent = .remote(profileID: profile, path: folder.isEmpty ? "/" : folder)
            }
            try await requireConnected(profiles([reference]))
            guard let entry = try await host.list(parent).first(where: { $0.reference == reference }) else {
                throw AutomationError(.notFound, "No such entry.", path: "params.path")
            }
            return AutomationPath.json(entry)

        case .fileReadText:
            let path = try localPath(try parameters.reference("path")!, at: "params.path", what: "file.readText")
            return try AutomationFileService.readText(
                path: path, offset: UInt64(parameters.int("offset", default: 0)),
                maxBytes: parameters.int("maxBytes", default: 65_536),
                encoding: parameters.string("encoding").flatMap(InspectorTextEncoding.init(rawValue:))
            )

        case .searchStart:
            try parameters.exactlyOne("roots", "pane")
            var roots: [URL] = []
            if let pane = parameters.pane() {
                let location = try await host.workspaceState().pane(pane).location
                roots = [URL(fileURLWithPath: try localPath(location, at: "params.pane", what: "search.start"), isDirectory: true)]
            } else {
                for (index, element) in (parameters.value["roots"]?.arrayValue ?? []).enumerated() {
                    let parameter = "params.roots[\(index)]"
                    let path = try localPath(try AutomationPath.location(element, at: parameter), at: parameter, what: "search.start")
                    try requireExists(path, at: parameter, directory: true)
                    roots.append(URL(fileURLWithPath: path, isDirectory: true))
                }
            }
            let caseSensitive = parameters.bool("caseSensitive", default: false)
            let contentIsRegex = parameters.bool("contentRegex", default: false)
            for (key, pattern) in [("nameRegex", parameters.string("nameRegex")),
                                   ("content", contentIsRegex ? parameters.string("content") : nil)] {
                if let pattern, (try? NSRegularExpression(pattern: pattern)) == nil {
                    throw invalid("params.\(key)", "is not a valid regular expression")
                }
            }
            let criteria = SearchCriteria(
                namePatterns: parameters.string("name") ?? "*",
                nameRegularExpression: parameters.string("nameRegex"),
                nameRegexCaseSensitive: caseSensitive,
                content: parameters.string("content").map {
                    SearchContentCriteria(text: $0, isRegularExpression: contentIsRegex, caseSensitive: caseSensitive)
                },
                maximumDepth: parameters.value["maxDepth"]?.intValue
            )
            // Reading the pane state above may have taken a while: the connection can be gone by now.
            let id = try session.startOwnedWork {
                try searches.start(roots: roots, criteria: criteria,
                                   maximumResults: parameters.int("maxResults", default: 1000),
                                   startedBy: ObjectIdentifier(session))
            }
            return ["searchId": .string(id.uuidString)]

        case .searchResults:
            return try searches.results(try parameters.uuid("searchId"), offset: parameters.int("offset", default: 0),
                                        limit: parameters.int("limit", default: 500))

        case .searchStop:
            return ["stopped": .bool(try searches.stop(try parameters.uuid("searchId")))]

        case .checksumCompute:
            let path = try localPath(try parameters.reference("path")!, at: "params.path", what: "checksum.compute")
            let name = parameters.string("algorithm") ?? "sha256"
            return try AutomationFileService.checksum(path: path, algorithm: AutomationChecksum.algorithm(named: name) ?? .sha256, name: name)

        case .compareDirectories:
            var options = AutomationFileService.CompareOptions()
            options.recursive = parameters.bool("recursive", default: true)
            options.compareContents = parameters.bool("compareContents", default: false)
            options.dateTolerance = TimeInterval(parameters.int("dateToleranceSeconds", default: 0))
            options.include = parameters.string("include")
            options.includeIdentical = parameters.bool("includeIdentical", default: false)
            options.limit = parameters.int("limit", default: 1000)
            switch parameters.string("direction") {
            case "leftToRight": options.direction = .leftToRight
            case "rightToLeft": options.direction = .rightToLeft
            case "both": options.direction = .both
            default: break
            }
            return try AutomationFileService.compare(
                left: try localPath(try parameters.location("left")!, at: "params.left", what: "compare.directories"),
                right: try localPath(try parameters.location("right")!, at: "params.right", what: "compare.directories"),
                options: options
            )

        case .operationList:
            return ["operations": .array(ledger.statuses(live: try await host.liveOperations()))]

        case .operationStatus:
            guard let status = ledger.status(of: try parameters.uuid("operationId"), live: try await host.liveOperations()) else {
                throw AutomationError(.notFound, "No operation with this operationId.")
            }
            return status

        case .commandList:
            return ["commands": .array(try await host.commands().map { command in
                ["id": .string(command.id.rawValue), "title": .string(command.title),
                 "category": .string(command.category.rawValue), "available": .bool(command.isAvailable),
                 "automation": .string(AutomationCommandPolicy.policy(for: command.id).rawValue)]
            })]

        case .remoteProfiles:
            return ["profiles": .array(try await host.remoteProfiles().map(\.json))]

        case .paneNavigate:
            try parameters.exactlyOne("location", "action")
            let target: AutomationNavigationTarget
            if let location = try parameters.location("location") {
                try await requireConnected(profiles([], location))
                target = .location(location)
            } else {
                target = .action(AutomationNavigationAction(rawValue: parameters.string("action")!)!)
            }
            let result = try await host.navigate(parameters.pane()!, to: target, selecting: try parameters.name("select"),
                                                 timeout: parameters.timeout())
            return merged(result.state, ["changed": .bool(result.changed)])

        case .paneActivate:
            return ["activePane": .string(try await host.activate(parameters.pane()!).rawValue)]

        case .paneSelect:
            let mode = AutomationSelectionMode(rawValue: parameters.string("mode")!)!
            let hasNames = parameters.has("names"), hasPattern = parameters.has("pattern")
            switch mode {
            case .replace:
                guard hasNames, !hasPattern else { throw invalid("params", "mode replace takes names and no pattern") }
            case .add, .remove:
                guard hasNames != hasPattern else { throw invalid("params", "mode \(mode.rawValue) takes either names or pattern") }
            case .all, .none, .invert:
                guard !hasNames, !hasPattern else { throw invalid("params", "mode \(mode.rawValue) takes neither names nor pattern") }
            }
            let names = try (parameters.value["names"]?.arrayValue ?? []).enumerated().map { index, element in
                try AutomationPath.name(element.stringValue ?? "", at: "params.names[\(index)]")
            }
            let result = try await host.select(parameters.pane()!, mode: mode, names: names, pattern: parameters.string("pattern"))
            return .compact(["selected": .array(result.selected.prefix(5000).map(JSONValue.string)),
                             "selectedCount": .int(Int64(result.selected.count)),
                             "missing": .array(result.missing.map(JSONValue.string)),
                             "cursor": result.cursor.map(AutomationPath.json)])

        case .tabOpen:
            let location = try parameters.location("location")
            try await requireConnected(profiles([], location))
            return merged(try await host.openTab(parameters.pane()!, at: location, timeout: parameters.timeout()))

        case .tabClose:
            return merged(try await host.closeTab(parameters.pane()!, index: parameters.value["index"]?.intValue))

        case .tabSelect:
            return merged(try await host.selectTab(parameters.pane()!, index: parameters.int("index", default: 0),
                                                   timeout: parameters.timeout()))

        case .operationCopy, .operationMove:
            let sources = try parameters.references("sources")
            let destination = try parameters.location("destination")!
            let name = try parameters.name("name")
            let policy = parameters.conflictPolicy()
            try checkConflictPolicy(policy)
            if name != nil, sources.count != 1 { throw invalid("params.name", "can only be given with exactly one source") }
            if case .remote = sources[0], case .remote = destination {
                throw AutomationError(.unsupportedLocation, "Transfers between two remote locations are not supported.")
            }
            try await checkSources(sources, at: "params.sources")
            try await checkDestination(destination, at: "params.destination")
            let isMove = method == .operationMove
            if isMove { try refuseProtected(sources, at: "params.sources") }
            let operation = (isMove ? PaneOperation.move(sources, to: destination, named: name).protecting(protectedLocations)
                                    : PaneOperation.copy(sources, to: destination, named: name)).withConflictPolicy(policy)
            let kind = isMove ? "move" : "copy"
            return try await submit(method, kind: kind, .pane(operation), title: title(kind, sources), itemCount: sources.count,
                                    confirmation: nil, session: session)

        case .operationRename:
            let source = try parameters.reference("path")!
            let newName = try parameters.name("newName")!
            let policy = parameters.conflictPolicy()
            try checkConflictPolicy(policy)
            try await checkSources([source], at: "params.path")
            try refuseProtected([source], at: "params.path")
            let operation = PaneOperation.rename(source, to: newName).withConflictPolicy(policy).protecting(protectedLocations)
            return try await submit(method, kind: "rename", .pane(operation), title: title("rename", [source]),
                                    itemCount: 1, confirmation: nil, session: session)

        case .operationMkdir:
            let parent = try parameters.location("parent")!
            let name = try parameters.name("name")!
            try await checkDestination(parent, at: "params.parent")
            return try await submit(method, kind: "mkdir", .pane(.createDirectory(named: name, in: parent)), title: "mkdir \(name)",
                                    itemCount: 1, confirmation: nil, session: session)

        case .operationPack:
            let sources = try parameters.references("sources")
            let destination = try parameters.location("destination")!
            let policy = parameters.conflictPolicy()
            try checkConflictPolicy(policy)
            for (index, source) in sources.enumerated() {
                _ = try localPath(source, at: "params.sources[\(index)]", what: "operation.pack")
            }
            _ = try localPath(destination, at: "params.destination", what: "operation.pack")
            try await checkSources(sources, at: "params.sources")
            try await checkDestination(destination, at: "params.destination")
            let format = parameters.string("format").flatMap(ArchiveFormat.init(rawValue:)) ?? .zip
            let options = ArchivePackOptions(format: format,
                                             compressionMethod: parameters.string("compression") == "store" ? .store : .deflate)
            let archiveName = format.archiveFilename(for: try parameters.name("name")!)
            let operation = PaneOperation.pack(sources, named: archiveName, into: destination, options: options)
                .withConflictPolicy(policy)
            return try await submit(method, kind: "pack", .pane(operation), title: "pack \(archiveName)", itemCount: 1,
                                    confirmation: nil, session: session)

        case .operationExtract:
            let archives = try parameters.references("archives")
            let destination = try parameters.location("destination")!
            let policy = parameters.conflictPolicy()
            try checkConflictPolicy(policy)
            var sources: [PaneEntryReference] = []
            for (index, archive) in archives.enumerated() {
                let parameter = "params.archives[\(index)]"
                let path = try localPath(archive, at: parameter, what: "operation.extract")
                try requireExists(path, at: parameter, directory: false)
                sources.append(.archive(archiveURL: URL(fileURLWithPath: path), path: ""))
            }
            try await checkDestination(destination, at: "params.destination")
            let options = ArchiveUnpackOptions(separateSubdirectories: parameters.bool("separateSubdirectories", default: false),
                                               fileMask: parameters.string("fileMask") ?? "*")
            let operation = PaneOperation.extract(sources, to: destination, options: options).withConflictPolicy(policy)
            return try await submit(method, kind: "extract", .pane(operation), title: title("extract", sources),
                                    itemCount: sources.count, confirmation: nil, session: session)

        case .operationTrash:
            let paths = try parameters.references("paths")
            let urls = try paths.enumerated().map { index, reference in
                URL(fileURLWithPath: try localPath(reference, at: "params.paths[\(index)]", what: "operation.trash"))
            }
            try await checkSources(paths, at: "params.paths")
            try refuseProtected(paths, at: "params.paths")
            return try await submit(method, kind: "trash", .trash(id: UUID(), urls: urls, protecting: protectedLocations),
                                    title: title("trash", paths), itemCount: urls.count,
                                    confirmation: permissions().unattendedDestructive ? nil : .trash, session: session)

        case .operationDelete:
            let paths = try parameters.references("paths")
            try await checkSources(paths, at: "params.paths")
            try refuseProtected(paths, at: "params.paths")
            return try await submit(method, kind: "delete", .pane(PaneOperation.delete(paths).protecting(protectedLocations)),
                                    title: title("delete", paths), itemCount: paths.count,
                                    confirmation: permissions().unattendedDestructive ? nil : .delete, session: session)

        case .operationControl:
            let id = try parameters.uuid("operationId")
            guard ledger.status(of: id, live: try await host.liveOperations()) != nil else {
                throw AutomationError(.notFound, "No operation with this operationId.")
            }
            // Reading the queue above may have taken a while; the app asks once more before it acts.
            let authorize = authorization(for: session, method: method.rawValue)
            try authorize()
            // An operation the user started runs as the user's own work: without a permission
            // that a switch withdraws and without an authority that stops it. A client that
            // could resume one, or pause, cancel, or remove it, would decide about work that
            // none of the switches cover. It can read such a row and nothing more.
            guard ledger.isAutomationOperation(id) else {
                throw AutomationError(.permissionDenied, "This operation was not started through automation. A client controls only operations that were queued through the API; the user controls this one in WS Commander's Operations window.")
            }
            let accepted = try await host.control(id, action: AutomationOperationAction(rawValue: parameters.string("action")!)!,
                                                  authorize: authorize)
            let status = ledger.status(of: id, live: try await host.liveOperations())
            return .compact(["accepted": .bool(accepted), "operation": status])

        case .commandRun:
            let id = CommandID(parameters.string("id")!)
            guard try await host.commands().contains(where: { $0.id == id }) else {
                throw AutomationError(.notFound, "No command with id \(id.rawValue).")
            }
            let policy = AutomationCommandPolicy.policy(for: id)
            tier = policy.rawValue
            // An allow-list: only a command that cannot change files is invoked, and no switch
            // unlocks another one.
            guard policy == .view else {
                throw AutomationError(.commandUnavailable, "\(id.rawValue) cannot be run through the API. \(AutomationCommandPolicy.denialHint(for: id))")
            }
            // No switch beyond "Enable", but turning that off closes the connection.
            try await host.runCommand(id, authorize: authorization(for: session, method: id.rawValue, mutations: false))
            return ["invoked": true]
        }
    }
}
