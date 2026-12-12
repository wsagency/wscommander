import Darwin
import Foundation

public enum AutomationSocketError: Error, Equatable, LocalizedError, Sendable {
    case pathTooLong
    case insecureDirectory(String)
    case alreadyServed
    case system(String, Int32)
    case notRunning
    case closed
    case timedOut

    public var errorDescription: String? {
        switch self {
        case .pathTooLong: "The automation socket path is too long for a Unix-domain socket."
        case .insecureDirectory(let path): "The automation socket folder is not a private folder owned by this user: \(path)"
        case .alreadyServed: "Another running copy of WS Commander already serves the automation socket."
        case .system(let call, let code): "\(call) failed: \(String(cString: strerror(code)))"
        case .notRunning: "No automation endpoint is listening."
        case .closed: "The automation connection was closed."
        case .timedOut: "The automation endpoint did not answer in time."
        }
    }
}

private enum SocketSupport {
    static func address(for path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw AutomationSocketError.pathTooLong }
        withUnsafeMutableBytes(of: &address.sun_path) { target in
            target.initializeMemory(as: CChar.self, repeating: 0)
            target.copyBytes(from: bytes.map { UInt8(bitPattern: $0) })
        }
        return address
    }

    static func makeSocket() throws -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw AutomationSocketError.system("socket", errno) }
        var enabled: Int32 = 1
        _ = setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        return descriptor
    }

    static func connect(to path: String) throws -> Int32 {
        var address = try address(for: path)
        let descriptor = try makeSocket()
        let status = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard status == 0 else {
            let code = errno
            close(descriptor)
            throw [ENOENT, ECONNREFUSED, ENOTDIR].contains(code)
                ? AutomationSocketError.notRunning : AutomationSocketError.system("connect", code)
        }
        return descriptor
    }

    static func writeAll(_ descriptor: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { buffer -> Bool in
            guard let base = buffer.baseAddress else { return true }
            var offset = 0
            while offset < buffer.count {
                let count = write(descriptor, base.advanced(by: offset), buffer.count - offset)
                if count > 0 { offset += count }
                else if count < 0, errno == EINTR { continue }
                else { return false }
            }
            return true
        }
    }
}

/// Splits a byte stream into newline-terminated messages with a size limit.
struct AutomationLineBuffer {
    private var pending = Data()
    let maximumBytes: Int

    init(maximumBytes: Int) { self.maximumBytes = maximumBytes }

    /// Keep the receiver from the first byte of a fragmented request. The rest of
    /// the lines in this read share the new receiver, even if an earlier reply
    /// synchronously changes the session's permissions.
    private var partialReceiver: ((Data) -> Void)?

    mutating func deliver(_ bytes: Data, to receive: @escaping (Data) -> Void) -> Bool {
        var current = partialReceiver ?? receive
        let overflow = split(bytes) { line in
            if !Self.isBlank(line) { current(line) }
            current = receive
        }
        partialReceiver = pending.isEmpty || overflow ? nil : current
        return overflow
    }

    /// Returns complete lines; `overflow` is true when a message exceeded the limit.
    mutating func append(_ bytes: Data) -> (lines: [Data], overflow: Bool) {
        var lines: [Data] = []
        let overflow = split(bytes) { line in
            if !Self.isBlank(line) { lines.append(line) }
        }
        return (lines, overflow)
    }

    private static func isBlank(_ line: Data) -> Bool {
        line.isEmpty || (line.count == 1 && line.first == 0x0d)
    }

    private mutating func split(_ bytes: Data, emit: (Data) -> Void) -> Bool {
        pending.append(bytes)
        while let newline = pending.firstIndex(of: 0x0a) {
            let line = pending.subdata(in: pending.startIndex..<newline)
            pending.removeSubrange(pending.startIndex...newline)
            if line.count > maximumBytes { return true }
            emit(line)
        }
        return pending.count > maximumBytes
    }
}

/// The app's automation endpoint: a same-user Unix-domain socket that speaks one JSON message per line.
public final class AutomationSocketServer: @unchecked Sendable {
    public struct Peer: Sendable, Equatable {
        public let id: UUID
        public let processID: Int32
    }

    /// One accepted connection. Replies are queued and written by the connection's own thread, so
    /// no caller ever waits for a client to read: not a request's task, and not `stop()`.
    private final class Connection: @unchecked Sendable {
        let descriptor: Int32
        let peer: Peer
        private let maximumPendingBytes: Int
        /// Guards the fields below. It is never held across a call that can block.
        private let state = NSCondition()
        private var pending: [Data] = []
        private var pendingBytes = 0
        /// No more output is accepted or written; the socket has been shut down.
        private var isShutDown = false
        /// The queue is being flushed before the connection closes.
        private var isFinishing = false
        private var writerHasExited = false
        var handler: (any AutomationConnectionHandling)?

        init(descriptor: Int32, peer: Peer, maximumPendingBytes: Int) {
            self.descriptor = descriptor
            self.peer = peer
            self.maximumPendingBytes = maximumPendingBytes
        }

        func startWriter() {
            let thread = Thread { [self] in writeLoop() }
            thread.name = "WS Commander automation client output"
            thread.start()
        }

        /// Queues one reply. A client that lets more than the limit pile up is disconnected.
        func send(_ line: Data) {
            var message = line
            message.append(0x0a)
            state.lock()
            defer { state.unlock() }
            guard !isShutDown, !isFinishing else { return }
            guard pendingBytes + message.count <= maximumPendingBytes else {
                shutDownLocked()
                return
            }
            pending.append(message)
            pendingBytes += message.count
            state.broadcast()
        }

        private func writeLoop() {
            while true {
                state.lock()
                while pending.isEmpty, !isShutDown, !isFinishing { state.wait() }
                guard !isShutDown, !pending.isEmpty else { break }
                let message = pending.removeFirst()
                state.unlock()
                // Blocks while the client is not reading; shutdown(2) from another thread ends it.
                let written = SocketSupport.writeAll(descriptor, message)
                state.lock()
                if !isShutDown { pendingBytes -= message.count }
                if !written { shutDownLocked() }
                state.unlock()
            }
            writerHasExited = true
            state.broadcast()
            state.unlock()
        }

        /// The descriptor stays open until `close`, so shutting it down here is always safe.
        private func shutDownLocked() {
            guard !isShutDown else { return }
            isShutDown = true
            pending.removeAll()
            pendingBytes = 0
            _ = shutdown(descriptor, SHUT_RDWR)
            state.broadcast()
        }

        /// Ends the connection at once: wakes its reader and its writer. Never blocks.
        func shutDown() {
            state.lock()
            shutDownLocked()
            state.unlock()
        }

        /// Called once by the reader when it is done. With `flushing`, replies already queued get
        /// a moment to reach a client that is still reading. Closes the descriptor after the
        /// writer has left it.
        func close(flushing: Bool) {
            state.lock()
            if flushing {
                isFinishing = true
                state.broadcast()
                let deadline = Date().addingTimeInterval(2)
                while !writerHasExited, state.wait(until: deadline) {}
            }
            shutDownLocked()
            while !writerHasExited { state.wait() }
            state.unlock()
            Darwin.close(descriptor)
        }
    }

    public let socketURL: URL
    private let maximumConnections: Int
    private let maximumMessageBytes: Int
    private let maximumPendingOutputBytes: Int
    private let lock = NSLock()
    private var listener: Int32 = -1
    /// Written to wake the accept thread, which then closes the listener.
    private var wakeDescriptor: Int32 = -1
    private var socketIdentity: (dev_t, ino_t)?
    private var connections: [UUID: Connection] = [:]
    private var makeHandler: (@Sendable (Peer) -> any AutomationConnectionHandling)?
    private var onDisconnect: (@Sendable (Peer) -> Void)?

    public init(socketURL: URL, maximumConnections: Int = AutomationAPI.maximumConnections,
                maximumMessageBytes: Int = AutomationAPI.maximumMessageBytes,
                maximumPendingOutputBytes: Int = AutomationAPI.maximumPendingOutputBytes) {
        self.socketURL = socketURL
        self.maximumConnections = maximumConnections
        self.maximumMessageBytes = maximumMessageBytes
        self.maximumPendingOutputBytes = maximumPendingOutputBytes
    }

    deinit { stop() }

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return listener >= 0
    }

    /// Creates the private socket folder and starts accepting same-user connections.
    /// `connected` returns the handler for a new connection; `disconnected` reports its end.
    public func start(connected: @escaping @Sendable (Peer) -> any AutomationConnectionHandling,
                      disconnected: @escaping @Sendable (Peer) -> Void = { _ in }) throws {
        lock.lock()
        defer { lock.unlock() }
        guard listener < 0 else { return }
        let directory = socketURL.deletingLastPathComponent().path, path = socketURL.path
        var address = try SocketSupport.address(for: path)
        try FileManager.default.createDirectory(atPath: (directory as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        if mkdir(directory, 0o700) != 0, errno != EEXIST { throw AutomationSocketError.system("mkdir", errno) }
        var info = stat()
        guard lstat(directory, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid() else {
            throw AutomationSocketError.insecureDirectory(directory)
        }
        guard chmod(directory, 0o700) == 0 else { throw AutomationSocketError.system("chmod", errno) }

        var existing = stat()
        if lstat(path, &existing) == 0 {
            // A socket that still answers belongs to another running copy; anything else is stale.
            if let probe = try? SocketSupport.connect(to: path) {
                close(probe)
                throw AutomationSocketError.alreadyServed
            }
            guard existing.st_mode & S_IFMT == S_IFSOCK, unlink(path) == 0 else {
                throw AutomationSocketError.insecureDirectory(directory)
            }
        }
        let descriptor = try SocketSupport.makeSocket()
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(descriptor, 8) == 0 else {
            let code = errno
            close(descriptor)
            if bound == 0 { unlink(path) }
            throw AutomationSocketError.system("bind", code)
        }
        var wake: [Int32] = [-1, -1]
        guard pipe(&wake) == 0 else {
            let code = errno
            close(descriptor)
            unlink(path)
            throw AutomationSocketError.system("pipe", code)
        }
        wake.forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) }
        var created = stat()
        if lstat(path, &created) == 0 { socketIdentity = (created.st_dev, created.st_ino) }
        listener = descriptor
        wakeDescriptor = wake[1]
        makeHandler = connected
        onDisconnect = disconnected
        let wakeRead = wake[0]
        let thread = Thread { [weak self] in
            self?.acceptLoop(descriptor, wake: wakeRead)
            close(descriptor)
            close(wakeRead)
        }
        thread.name = "WS Commander automation accept"
        thread.start()
    }

    /// Stops listening, disconnects every client, and removes the socket this server created.
    /// Returns without waiting for any client: a connection whose client is not reading is shut
    /// down under it, and its threads finish on their own.
    public func stop() {
        lock.lock()
        let descriptor = listener, wake = wakeDescriptor
        listener = -1
        wakeDescriptor = -1
        let open = Array(connections.values)
        let identity = socketIdentity
        socketIdentity = nil
        lock.unlock()
        guard descriptor >= 0 else { return }
        // The accept thread owns the listener and closes it once this wakes it.
        var byte: UInt8 = 1
        _ = write(wake, &byte, 1)
        close(wake)
        var current = stat()
        if let identity, lstat(socketURL.path, &current) == 0, current.st_mode & S_IFMT == S_IFSOCK,
           current.st_dev == identity.0, current.st_ino == identity.1 {
            unlink(socketURL.path)
        }
        open.forEach { $0.shutDown() }
    }

    private func acceptLoop(_ descriptor: Int32, wake: Int32) {
        while true {
            var pollers = [pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0),
                           pollfd(fd: wake, events: Int16(POLLIN), revents: 0)]
            let ready = poll(&pollers, 2, -1)
            if ready < 0, errno == EINTR { continue }
            guard ready > 0, pollers[1].revents == 0 else { return }
            let client = accept(descriptor, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                return
            }
            var uid: uid_t = 0, gid: gid_t = 0
            guard getpeereid(client, &uid, &gid) == 0, uid == geteuid() else {
                close(client)
                continue
            }
            var enabled: Int32 = 1
            _ = setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(client, F_SETFD, FD_CLOEXEC)
            var processID: pid_t = 0
            var length = socklen_t(MemoryLayout<pid_t>.size)
            _ = getsockopt(client, SOL_LOCAL, LOCAL_PEERPID, &processID, &length)
            let connection = Connection(descriptor: client, peer: Peer(id: UUID(), processID: processID),
                                        maximumPendingBytes: maximumPendingOutputBytes)
            lock.lock()
            let accepting = listener == descriptor && connections.count < maximumConnections
            let factory = makeHandler
            if accepting { connections[connection.peer.id] = connection }
            lock.unlock()
            guard accepting, let factory else {
                // One short line into the empty buffer of a new socket cannot block.
                var refusal = AutomationResponse.failure(id: nil, error: AutomationError(.busy, "Too many automation clients are connected."))
                refusal.append(0x0a)
                _ = SocketSupport.writeAll(client, refusal)
                close(client)
                continue
            }
            connection.handler = factory(connection.peer)
            connection.startWriter()
            let thread = Thread { [weak self] in self?.readLoop(connection) }
            thread.name = "WS Commander automation client"
            thread.start()
        }
    }

    private func readLoop(_ connection: Connection) {
        var buffer = AutomationLineBuffer(maximumBytes: maximumMessageBytes)
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        var refusedMessage = false
        reading: while true {
            let count = chunk.withUnsafeMutableBytes { read(connection.descriptor, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            guard let handler = connection.handler else { break }
            let receive = handler.receiverForBatch { [weak connection] reply in connection?.send(reply) }
            if buffer.deliver(Data(chunk[0..<count]), to: receive) {
                connection.send(AutomationResponse.failure(id: nil, error: AutomationError(.invalidRequest, "The message exceeds 1 MiB.")))
                refusedMessage = true
                break reading
            }
        }
        connection.handler?.closed()
        connection.handler = nil
        lock.lock()
        connections.removeValue(forKey: connection.peer.id)
        let disconnected = onDisconnect
        lock.unlock()
        // Only the refusal of an oversized message still has to reach the client.
        connection.close(flushing: refusedMessage)
        disconnected?(connection.peer)
    }
}

/// A blocking client for the automation socket, used by the MCP bridge and by tests.
public final class AutomationSocketClient: @unchecked Sendable {
    private let descriptor: Int32
    private var buffer = AutomationLineBuffer(maximumBytes: 64 * 1024 * 1024)
    private var lines: [Data] = []
    private var nextID: Int64 = 1
    private let writeLock = NSLock()

    /// Connects and checks that the endpoint runs as this user.
    public init(socketURL: URL) throws {
        descriptor = try SocketSupport.connect(to: socketURL.path)
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(descriptor, &uid, &gid) == 0, uid == geteuid() else {
            close(descriptor)
            throw AutomationSocketError.notRunning
        }
    }

    deinit { close(descriptor) }

    public func send(line: Data) throws {
        var message = line
        message.append(0x0a)
        writeLock.lock()
        defer { writeLock.unlock() }
        guard SocketSupport.writeAll(descriptor, message) else { throw AutomationSocketError.closed }
    }

    /// Asks the endpoint to cancel the request this client is waiting for. Safe from another thread.
    public func cancelCurrentCall() {
        writeLock.lock()
        let id = nextID - 1
        writeLock.unlock()
        try? send(line: AutomationRequest(id: nil, method: "api.cancel", params: ["id": .int(id)]).line)
    }

    public func readLine(timeout: TimeInterval) throws -> Data {
        let deadline = Date().addingTimeInterval(timeout)
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while lines.isEmpty {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { throw AutomationSocketError.timedOut }
            var poller = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&poller, 1, Int32(min(remaining * 1000, Double(Int32.max - 1)).rounded(.up)))
            if ready < 0, errno == EINTR { continue }
            guard ready > 0 else { throw AutomationSocketError.timedOut }
            let count = chunk.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw AutomationSocketError.closed }
            let appended = buffer.append(Data(chunk[0..<count]))
            lines.append(contentsOf: appended.lines)
            if appended.overflow { throw AutomationSocketError.closed }
        }
        return lines.removeFirst()
    }

    /// Sends one request and waits for its reply.
    public func call(_ method: String, _ params: JSONValue = .object([:]),
                     timeout: TimeInterval = 120) throws -> Result<JSONValue, AutomationError> {
        writeLock.lock()
        let id = AutomationRequestID.int(nextID)
        nextID += 1
        writeLock.unlock()
        try send(line: AutomationRequest(id: id, method: method, params: params).line)
        while true {
            guard let reply = AutomationResponse.decode(try readLine(timeout: timeout)) else { continue }
            if reply.id == id || reply.id == nil { return reply.outcome }
        }
    }
}
