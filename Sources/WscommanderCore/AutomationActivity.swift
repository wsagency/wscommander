import Foundation

/// A snapshot of a running request. Neither request ids (which can be arbitrary strings)
/// nor parameters, response bodies or error messages travel to the activity indicator.
public struct AutomationActiveRequest: Sendable, Identifiable {
    public let id = UUID()
    public let client: String
    public let method: AutomationMethod
    public let started: ContinuousClock.Instant
}

/// One per dispatcher. A pause revokes every earlier write, including calls still waiting
/// for admission or a confirmation. Resuming only grants access to newly received calls.
final class AutomationActivity: @unchecked Sendable {
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var paused = false
    private var stopped = false
    private var running: [AutomationActiveRequest] = []

    var active: [AutomationActiveRequest] { lock.withLock { running } }
    var isStopped: Bool { lock.withLock { stopped } }

    func begin(_ request: AutomationActiveRequest) {
        lock.withLock {
            guard !stopped, running.count < AutomationAPI.maximumRunningRequests else { return }
            running.append(request)
        }
    }

    func end(_ id: UUID) {
        lock.withLock { running.removeAll { $0.id == id } }
    }

    func setPaused(_ value: Bool) {
        lock.withLock {
            if value { generation &+= 1 }
            paused = value
        }
    }

    func stop() {
        lock.withLock {
            stopped = true
            running.removeAll()
        }
    }

    /// Capture before the request task starts. The returned reader also travels with
    /// queue rows and running operations, independently of the request task's lifetime.
    func capture(_ settings: @escaping @Sendable () -> AutomationPermissions) -> @Sendable () -> AutomationPermissions {
        let admitted = lock.withLock { paused || stopped ? nil : generation }
        return { [self] in
            let current = settings()
            return lock.withLock { !stopped && admitted == generation ? current : AutomationPermissions() }
        }
    }
}
