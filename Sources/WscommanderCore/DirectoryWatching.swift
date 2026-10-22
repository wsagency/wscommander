import CoreServices
import Foundation

public struct DirectoryChangeBatch: Sendable, Equatable {
    public let eventCount: Int
    public let requiresFullReconciliation: Bool

    public init(eventCount: Int, requiresFullReconciliation: Bool) {
        self.eventCount = eventCount
        self.requiresFullReconciliation = requiresFullReconciliation
    }
}

public struct DirectoryChangeCoalescer: Sendable {
    private var eventCount = 0
    private var requiresFullReconciliation = false

    public init() {}

    public mutating func record(_ batch: DirectoryChangeBatch) {
        eventCount = eventCount > Int.max - batch.eventCount ? Int.max : eventCount + batch.eventCount
        requiresFullReconciliation = requiresFullReconciliation || batch.requiresFullReconciliation
    }

    public mutating func takePending() -> DirectoryChangeBatch? {
        guard eventCount > 0 else { return nil }
        let batch = DirectoryChangeBatch(eventCount: eventCount, requiresFullReconciliation: requiresFullReconciliation)
        eventCount = 0
        requiresFullReconciliation = false
        return batch
    }
}

public struct DirectoryWatchToken: Sendable, Equatable {
    public let location: URL
    fileprivate let generation: UInt64
}

public struct DirectoryWatchState: Sendable {
    private var generation: UInt64 = 0
    private var currentToken: DirectoryWatchToken?
    private var coalescer = DirectoryChangeCoalescer()

    public init() {}

    @discardableResult
    public mutating func startWatching(at location: URL) -> DirectoryWatchToken {
        generation &+= 1
        let token = DirectoryWatchToken(location: location.standardizedFileURL, generation: generation)
        currentToken = token
        coalescer = DirectoryChangeCoalescer()
        return token
    }

    @discardableResult
    public mutating func stopWatching(_ token: DirectoryWatchToken) -> Bool {
        guard currentToken == token else { return false }
        currentToken = nil
        coalescer = DirectoryChangeCoalescer()
        return true
    }

    @discardableResult
    public mutating func record(_ batch: DirectoryChangeBatch, for token: DirectoryWatchToken) -> Bool {
        guard currentToken == token else { return false }
        coalescer.record(batch)
        return true
    }

    public mutating func takePending(for token: DirectoryWatchToken) -> DirectoryChangeBatch? {
        guard currentToken == token else { return nil }
        return coalescer.takePending()
    }

    public func isCurrent(_ token: DirectoryWatchToken) -> Bool { currentToken == token }
}

public protocol DirectoryWatching: Sendable {
    func watch(_ directory: URL) throws -> DirectoryWatchSession
}

public enum DirectoryWatchError: Error, LocalizedError {
    case notALocalDirectory
    case streamCreationFailed(String)
    case streamStartFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notALocalDirectory: return String(localized: "Only local file directories can be watched.", bundle: .main, comment: "Directory watch error for a nonlocal location.")
        case .streamCreationFailed(let path): return String(localized: "Could not create a filesystem event stream for \(path).", bundle: .main, comment: "Directory watch error when creating an event stream.")
        case .streamStartFailed(let path): return String(localized: "Could not start a filesystem event stream for \(path).", bundle: .main, comment: "Directory watch error when starting an event stream.")
        }
    }
}

public final class DirectoryWatchSession: @unchecked Sendable {
    public let events: AsyncStream<DirectoryChangeBatch>
    private let controller: FSEventStreamController

    fileprivate init(events: AsyncStream<DirectoryChangeBatch>, controller: FSEventStreamController) {
        self.events = events
        self.controller = controller
    }

    public func stop() { controller.stop() }
    deinit { stop() }
}

public struct FSEventsDirectoryWatcher: DirectoryWatching {
    private let latency: TimeInterval

    public init(latency: TimeInterval = 0.2) {
        self.latency = max(latency, 0.01)
    }

    public func watch(_ directory: URL) throws -> DirectoryWatchSession {
        guard directory.isFileURL else { throw DirectoryWatchError.notALocalDirectory }
        let pair = AsyncStream<DirectoryChangeBatch>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let controller = FSEventStreamController(continuation: pair.continuation)
        try controller.start(watching: directory, latency: latency)
        return DirectoryWatchSession(events: pair.stream, controller: controller)
    }
}

private final class FSEventStreamController: @unchecked Sendable {
    private let continuation: AsyncStream<DirectoryChangeBatch>.Continuation
    private let lock = NSLock()
    private var stream: FSEventStreamRef?
    private var started = false
    private var stopped = false

    init(continuation: AsyncStream<DirectoryChangeBatch>.Continuation) {
        self.continuation = continuation
    }

    func start(watching directory: URL, latency: TimeInterval) throws {
        let paths = [directory.path] as CFArray
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot)
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            fseventStreamCallback,
            &context,
            paths,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            flags
        ) else {
            continuation.finish()
            throw DirectoryWatchError.streamCreationFailed(directory.path)
        }

        lock.lock()
        self.stream = stream
        lock.unlock()
        FSEventStreamSetDispatchQueue(stream, DispatchQueue.global(qos: .utility))
        guard FSEventStreamStart(stream) else {
            stop()
            throw DirectoryWatchError.streamStartFailed(directory.path)
        }
        lock.lock()
        started = true
        lock.unlock()
    }

    func emit(_ batch: DirectoryChangeBatch) {
        lock.lock()
        let canEmit = !stopped
        lock.unlock()
        if canEmit {
            if case .dropped = continuation.yield(batch) {
                continuation.yield(DirectoryChangeBatch(eventCount: batch.eventCount, requiresFullReconciliation: true))
            }
        }
    }

    func stop() {
        lock.lock()
        guard !stopped else { lock.unlock(); return }
        stopped = true
        let stream = self.stream
        self.stream = nil
        let wasStarted = started
        started = false
        lock.unlock()

        if let stream {
            if wasStarted { FSEventStreamStop(stream) }
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        continuation.finish()
    }

    deinit { stop() }
}

private let fseventStreamCallback: FSEventStreamCallback = { _, clientInfo, numberOfEvents, _, eventFlags, _ in
    guard let clientInfo else { return }
    let controller = Unmanaged<FSEventStreamController>.fromOpaque(clientInfo).takeUnretainedValue()
    let fullRescanFlags = FSEventStreamEventFlags(
        kFSEventStreamEventFlagMustScanSubDirs |
        kFSEventStreamEventFlagUserDropped |
        kFSEventStreamEventFlagKernelDropped |
        kFSEventStreamEventFlagEventIdsWrapped |
        kFSEventStreamEventFlagRootChanged
    )
    var fullReconciliation = false
    for index in 0..<numberOfEvents where eventFlags[index] & fullRescanFlags != 0 {
        fullReconciliation = true
        break
    }
    controller.emit(DirectoryChangeBatch(eventCount: numberOfEvents, requiresFullReconciliation: fullReconciliation))
}
