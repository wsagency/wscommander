import CoreServices
import Darwin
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

    private let recursive: Bool

    public init(latency: TimeInterval = 0.2, recursive: Bool = false) {
        self.recursive = recursive
        self.latency = max(latency, 0.01)
    }

    public static func normalizedWatchPath(_ path: String) -> String {
        guard path.count > 1 else { return path }
        var normalized = path
        while normalized.count > 1, normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return normalized
    }

    /// Returns `true` only when `eventPath` names one of `watchedRoots` or an immediate child inside it,
    /// discarding deep subtree chatter (such as nested `~/Library/**` caches when viewing `~`).
    public static func isDirectChildOrSelf(_ eventPath: String, ofWatchedRoots watchedRoots: Set<String>) -> Bool {
        let normalized = normalizedWatchPath(eventPath)
        if watchedRoots.contains(normalized) {
            return true
        }
        guard normalized != "/", let lastSlash = normalized.lastIndex(of: "/") else {
            return false
        }
        let parent = lastSlash == normalized.startIndex ? "/" : String(normalized[..<lastSlash])
        return watchedRoots.contains(parent)
    }

    public func watch(_ directory: URL) throws -> DirectoryWatchSession {
        guard directory.isFileURL else { throw DirectoryWatchError.notALocalDirectory }
        let pair = AsyncStream<DirectoryChangeBatch>.makeStream(bufferingPolicy: .bufferingNewest(1))
        var roots: Set<String> = [
            Self.normalizedWatchPath(directory.standardizedFileURL.path),
            Self.normalizedWatchPath(directory.standardizedFileURL.resolvingSymlinksInPath().path),
        ]
        if let realPtr = Darwin.realpath(directory.path, nil) {
            defer { free(realPtr) }
            roots.insert(Self.normalizedWatchPath(String(cString: realPtr)))
        }
        let controller = FSEventStreamController(
            continuation: pair.continuation,
            watchedRoots: roots, recursive: recursive
        )
        try controller.start(watching: directory, latency: latency)
        return DirectoryWatchSession(events: pair.stream, controller: controller)
    }
}

private final class FSEventStreamController: @unchecked Sendable {
    private let continuation: AsyncStream<DirectoryChangeBatch>.Continuation
    fileprivate let recursive: Bool
    fileprivate let watchedRoots: Set<String>
    private let lock = NSLock()
    private var stream: FSEventStreamRef?
    private var started = false
    private var stopped = false

    init(continuation: AsyncStream<DirectoryChangeBatch>.Continuation, watchedRoots: Set<String>, recursive: Bool) {
        self.recursive = recursive
        self.continuation = continuation
        self.watchedRoots = watchedRoots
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
        // The editor and file commands share our process. IgnoreSelf would lose their writes.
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

private let fseventStreamCallback: FSEventStreamCallback = { _, clientInfo, numberOfEvents, eventPaths, eventFlags, _ in
    guard let clientInfo else { return }
    let controller = Unmanaged<FSEventStreamController>.fromOpaque(clientInfo).takeUnretainedValue()
    let fullRescanFlags = FSEventStreamEventFlags(
        kFSEventStreamEventFlagMustScanSubDirs |
        kFSEventStreamEventFlagUserDropped |
        kFSEventStreamEventFlagKernelDropped |
        kFSEventStreamEventFlagEventIdsWrapped |
        kFSEventStreamEventFlagRootChanged
    )
    let pathsPointer = eventPaths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
    var fullReconciliation = false
    var relevantCount = 0
    for index in 0..<numberOfEvents {
        if eventFlags[index] & fullRescanFlags != 0 {
            fullReconciliation = true
            relevantCount += 1
        } else {
            let path = String(cString: pathsPointer[index])
            if controller.recursive {
                // A failed copy can create and remove a scratch file on every attempt.
                // Keep final-name events, including edits made while a copy was in flight.
                if !DirectorySync.isStagingName((path as NSString).lastPathComponent) { relevantCount += 1 }
            } else if FSEventsDirectoryWatcher.isDirectChildOrSelf(path, ofWatchedRoots: controller.watchedRoots) {
                relevantCount += 1
            }
        }
    }
    guard relevantCount > 0 else { return }
    controller.emit(DirectoryChangeBatch(eventCount: relevantCount, requiresFullReconciliation: fullReconciliation))
}
