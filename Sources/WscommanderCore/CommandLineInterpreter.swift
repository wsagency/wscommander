import Darwin
import Foundation

/// A classified command-line request for the active file panel.
public enum CommandLineAction: Equatable, Sendable {
    case changeDirectory(URL)
    case openItem(URL)
    case runShell(command: String, workingDirectory: URL)
}

/// Parsed, newest-first command history with duplicate suppression and a fixed size limit.
public struct CommandLineHistory: Equatable, Sendable {
    public static let maximumCount = 50
    public private(set) var commands: [String]

    public init(commands: [String] = []) {
        self.commands = []
        for command in commands.reversed() { add(command) }
    }

    /// Adds a nonempty command at the front and removes an older duplicate.
    public mutating func add(_ command: String) {
        let value = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        commands.removeAll { $0 == value }
        commands.insert(value, at: 0)
        if commands.count > Self.maximumCount {
            commands.removeLast(commands.count - Self.maximumCount)
        }
    }
}

/// Parses command-line text and executes shell commands through zsh.
public enum CommandLineInterpreter {
    /// Resolves `cd`, existing item paths, or returns an unrecognized command to the shell.
    public static func parse(
        _ input: String,
        currentDirectory: URL,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> CommandLineAction {
        let command = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else {
            return .runShell(command: command, workingDirectory: currentDirectory)
        }

        if let tokens = tokenize(command), tokens.first == "cd", tokens.count <= 2 {
            let path = tokens.count == 1 ? homeDirectory.path : tokens[1]
            let destination = resolvePath(path, relativeTo: currentDirectory, homeDirectory: homeDirectory)
            var info = stat()
            if stat(destination.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR {
                return .changeDirectory(destination)
            }
        }

        if let tokens = tokenize(command), tokens.count == 1 {
            let candidate = resolvePath(tokens[0], relativeTo: currentDirectory, homeDirectory: homeDirectory)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return .openItem(candidate)
            }
        }
        return .runShell(command: command, workingDirectory: currentDirectory)
    }

    /// Runs `/bin/zsh -lc`, captures bounded stdout and stderr, and supports cancellation and timeout.
    public static func execute(
        command: String,
        workingDirectory: URL,
        timeout: TimeInterval? = nil,
        outputLimit: Int = 1024 * 1024,
        terminationGracePeriod: TimeInterval = 0.5
    ) async throws -> CommandExecutionResult {
        guard outputLimit >= 0,
              terminationGracePeriod >= 0,
              timeout == nil || timeout! > 0 else {
            throw CommandLineExecutionError.invalidOptions
        }
        try Task.checkCancellation()
        let session = ShellExecutionSession(
            command: command,
            workingDirectory: workingDirectory,
            outputLimit: outputLimit,
            timeout: timeout,
            gracePeriod: terminationGracePeriod
        )
        return try await withTaskCancellationHandler {
            let result = try await session.run()
            try Task.checkCancellation()
            return result
        } onCancel: {
            session.cancel()
        }
    }

    private static func resolvePath(_ value: String, relativeTo current: URL, homeDirectory: URL) -> URL {
        let expanded: String
        if value == "~" || value == "~/" {
            expanded = homeDirectory.path
        } else if value.hasPrefix("~/") {
            expanded = homeDirectory.appendingPathComponent(String(value.dropFirst(2))).path
        } else {
            expanded = value
        }
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }
        return current.appendingPathComponent(expanded).standardizedFileURL
    }

    private static func tokenize(_ input: String) -> [String]? {
        var tokens: [String] = []
        var current = ""
        var quote: Character?
        var escaping = false
        var tokenStarted = false

        for character in input {
            if escaping {
                current.append(character)
                escaping = false
                tokenStarted = true
            } else if character == "\\", quote != "'" {
                escaping = true
                tokenStarted = true
            } else if let activeQuote = quote {
                if character == activeQuote {
                    quote = nil
                } else {
                    current.append(character)
                }
                tokenStarted = true
            } else if character == "'" || character == "\"" {
                quote = character
                tokenStarted = true
            } else if character.isWhitespace {
                if tokenStarted {
                    tokens.append(current)
                    current = ""
                    tokenStarted = false
                }
            } else {
                current.append(character)
                tokenStarted = true
            }
        }
        guard quote == nil, !escaping else { return nil }
        if tokenStarted { tokens.append(current) }
        return tokens
    }
}

/// Captured output and status from a shell process.
public struct CommandExecutionResult: Sendable, Equatable {
    public let standardOutput: String
    public let standardError: String
    public let exitStatus: Int32
    public let outputTruncated: Bool
    public let timedOut: Bool

    public init(
        standardOutput: String,
        standardError: String,
        exitStatus: Int32,
        outputTruncated: Bool,
        timedOut: Bool
    ) {
        self.standardOutput = standardOutput
        self.standardError = standardError
        self.exitStatus = exitStatus
        self.outputTruncated = outputTruncated
        self.timedOut = timedOut
    }
}

/// Errors raised while configuring or launching a shell command.
public enum CommandLineExecutionError: Error, LocalizedError, Sendable {
    case invalidOptions
    case launchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidOptions: return "Shell execution options are invalid."
        case .launchFailed(let message): return "Unable to start shell command: \(message)"
        }
    }
}

private final class BoundedCapture: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var captured = Data()
    private var wasTruncated = false

    init(limit: Int) {
        self.limit = limit
    }

    func append(_ buffer: UnsafeRawPointer, count: Int) {
        lock.lock()
        defer { lock.unlock() }
        let remaining = max(0, limit - captured.count)
        if count > remaining { wasTruncated = true }
        if remaining > 0 {
            captured.append(buffer.assumingMemoryBound(to: UInt8.self), count: min(count, remaining))
        }
    }

    var data: Data {
        lock.lock()
        defer { lock.unlock() }
        return captured
    }

    var truncated: Bool {
        lock.lock()
        defer { lock.unlock() }
        return wasTruncated
    }
}

private final class PipeCaptureReader: @unchecked Sendable {
    private let lock = NSLock()
    private let descriptor: Int32
    private let capture: BoundedCapture
    private var stopRequested = false

    init(descriptor: Int32, capture: BoundedCapture) {
        self.descriptor = descriptor
        self.capture = capture
        let flags = fcntl(descriptor, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) }
    }

    func start(in group: DispatchGroup) {
        group.enter()
        DispatchQueue.global().async { [self] in
            defer {
                _ = Darwin.close(descriptor)
                group.leave()
            }
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: 64 * 1024, alignment: 1)
            defer { buffer.deallocate() }
            while !shouldStop {
                let count = Darwin.read(descriptor, buffer, 64 * 1024)
                if count > 0 {
                    capture.append(buffer, count: count)
                } else if count == 0 {
                    break
                } else if errno == EINTR {
                    continue
                } else if errno == EAGAIN || errno == EWOULDBLOCK {
                    usleep(10_000)
                } else {
                    break
                }
            }
        }
    }

    func stop() {
        lock.lock()
        stopRequested = true
        lock.unlock()
    }

    private var shouldStop: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopRequested
    }
}

private struct PipePair {
    let readDescriptor: Int32
    let writeDescriptor: Int32
}

private final class ShellExecutionSession: @unchecked Sendable {
    private let command: String
    private let workingDirectory: URL
    private let stdoutCapture: BoundedCapture
    private let stderrCapture: BoundedCapture
    private let timeout: TimeInterval?
    private let gracePeriod: TimeInterval
    private let stateLock = NSLock()
    private var timedOut = false
    private var cancellationRequested = false
    private var terminationScheduled = false
    private var processGroupID: pid_t?
    private var stdoutReader: PipeCaptureReader?
    private var stderrReader: PipeCaptureReader?

    init(command: String, workingDirectory: URL, outputLimit: Int, timeout: TimeInterval?, gracePeriod: TimeInterval) {
        self.command = command
        self.workingDirectory = workingDirectory
        self.timeout = timeout
        self.gracePeriod = gracePeriod
        stdoutCapture = BoundedCapture(limit: outputLimit)
        stderrCapture = BoundedCapture(limit: outputLimit)
    }

    func run() async throws -> CommandExecutionResult {
        let stdout = try makePipe()
        let stderr = try makePipe()
        let stdinDescriptor = open("/dev/null", O_RDONLY)
        guard stdinDescriptor >= 0 else {
            closePipe(stdout)
            closePipe(stderr)
            throw CommandLineExecutionError.launchFailed(String(cString: strerror(errno)))
        }
        setCloseOnExec(stdinDescriptor)

        let stdoutPipeReader = PipeCaptureReader(descriptor: stdout.readDescriptor, capture: stdoutCapture)
        let stderrPipeReader = PipeCaptureReader(descriptor: stderr.readDescriptor, capture: stderrCapture)
        let readers = DispatchGroup()
        stdoutPipeReader.start(in: readers)
        stderrPipeReader.start(in: readers)

        let processID: pid_t
        do {
            processID = try launch(
                stdin: stdinDescriptor,
                stdout: stdout,
                stderr: stderr,
                stdoutReader: stdoutPipeReader,
                stderrReader: stderrPipeReader
            )
        } catch {
            closePipe(stdout)
            closePipe(stderr)
            close(stdinDescriptor)
            stdoutPipeReader.stop()
            stderrPipeReader.stop()
            await waitForReaders(readers)
            throw error
        }

        close(stdout.writeDescriptor)
        close(stderr.writeDescriptor)
        close(stdinDescriptor)
        scheduleTimeoutIfNeeded()

        let waitStatus = await waitForProcess(processID)
        if processGroupExists(processID) {
            terminateGroup(timedOut: false, cancelled: false)
        }
        await waitForReaders(readers)

        return CommandExecutionResult(
            standardOutput: String(decoding: stdoutCapture.data, as: UTF8.self),
            standardError: String(decoding: stderrCapture.data, as: UTF8.self),
            exitStatus: decodeExitStatus(waitStatus),
            outputTruncated: stdoutCapture.truncated || stderrCapture.truncated,
            timedOut: didTimeOut
        )
    }

    func cancel() {
        terminateGroup(timedOut: false, cancelled: true)
    }

    private var didTimeOut: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return timedOut
    }

    private func scheduleTimeoutIfNeeded() {
        guard let timeout else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.terminateGroup(timedOut: true, cancelled: false)
        }
    }

    private func terminateGroup(timedOut shouldTimeOut: Bool, cancelled: Bool) {
        stateLock.lock()
        if shouldTimeOut { timedOut = true }
        if cancelled { cancellationRequested = true }
        guard let processGroupID else {
            stateLock.unlock()
            return
        }
        guard !terminationScheduled else {
            stateLock.unlock()
            return
        }
        terminationScheduled = true
        let stdoutReader = self.stdoutReader
        let stderrReader = self.stderrReader
        stateLock.unlock()

        if processGroupExists(processGroupID) {
            _ = Darwin.kill(-processGroupID, SIGTERM)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + gracePeriod) {
            if self.processGroupExists(processGroupID) {
                _ = Darwin.kill(-processGroupID, SIGKILL)
            }
            stdoutReader?.stop()
            stderrReader?.stop()
        }
    }

    private func launch(
        stdin: Int32,
        stdout: PipePair,
        stderr: PipePair,
        stdoutReader: PipeCaptureReader,
        stderrReader: PipeCaptureReader
    ) throws -> pid_t {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !cancellationRequested, !Task.isCancelled else { throw CancellationError() }
        self.stdoutReader = stdoutReader
        self.stderrReader = stderrReader
        let processID = try spawn(stdin: stdin, stdout: stdout, stderr: stderr)
        processGroupID = processID
        return processID
    }

    private func spawn(stdin: Int32, stdout: PipePair, stderr: PipePair) throws -> pid_t {
        var actions: posix_spawn_file_actions_t? = nil
        let actionsStatus = posix_spawn_file_actions_init(&actions)
        guard actionsStatus == 0 else { throw spawnError(actionsStatus) }
        defer { posix_spawn_file_actions_destroy(&actions) }

        var attributes: posix_spawnattr_t? = nil
        let attributesStatus = posix_spawnattr_init(&attributes)
        guard attributesStatus == 0 else { throw spawnError(attributesStatus) }
        defer { posix_spawnattr_destroy(&attributes) }

        try checkSpawnStatus(posix_spawn_file_actions_adddup2(&actions, stdin, STDIN_FILENO))
        try checkSpawnStatus(posix_spawn_file_actions_adddup2(&actions, stdout.writeDescriptor, STDOUT_FILENO))
        try checkSpawnStatus(posix_spawn_file_actions_adddup2(&actions, stderr.writeDescriptor, STDERR_FILENO))
        try checkSpawnStatus(posix_spawn_file_actions_addclose(&actions, stdin))
        try checkSpawnStatus(posix_spawn_file_actions_addclose(&actions, stdout.readDescriptor))
        try checkSpawnStatus(posix_spawn_file_actions_addclose(&actions, stdout.writeDescriptor))
        try checkSpawnStatus(posix_spawn_file_actions_addclose(&actions, stderr.readDescriptor))
        try checkSpawnStatus(posix_spawn_file_actions_addclose(&actions, stderr.writeDescriptor))
        let directoryStatus = workingDirectory.path.withCString { path in
            posix_spawn_file_actions_addchdir_np(&actions, path)
        }
        try checkSpawnStatus(directoryStatus)
        try checkSpawnStatus(posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP)))
        try checkSpawnStatus(posix_spawnattr_setpgroup(&attributes, 0))

        let arguments = ["/bin/zsh", "-lc", command]
        let environment = ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" }
        let argumentPointers = arguments.map { strdup($0)! }
        let environmentPointers = environment.map { strdup($0)! }
        defer {
            for pointer in argumentPointers { free(pointer) }
            for pointer in environmentPointers { free(pointer) }
        }
        var argumentVector = argumentPointers.map(Optional.some)
        var environmentVector = environmentPointers.map(Optional.some)
        argumentVector.append(nil)
        environmentVector.append(nil)

        var processID: pid_t = 0
        let spawnStatus = "/bin/zsh".withCString { executable in
            argumentVector.withUnsafeMutableBufferPointer { arguments in
                environmentVector.withUnsafeMutableBufferPointer { environment in
                    posix_spawn(
                        &processID,
                        executable,
                        &actions,
                        &attributes,
                        arguments.baseAddress!,
                        environment.baseAddress!
                    )
                }
            }
        }
        try checkSpawnStatus(spawnStatus)
        return processID
    }

    private func makePipe() throws -> PipePair {
        var descriptors: [Int32] = [0, 0]
        guard Darwin.pipe(&descriptors) == 0 else {
            throw CommandLineExecutionError.launchFailed(String(cString: strerror(errno)))
        }
        setCloseOnExec(descriptors[0])
        setCloseOnExec(descriptors[1])
        return PipePair(readDescriptor: descriptors[0], writeDescriptor: descriptors[1])
    }

    private func setCloseOnExec(_ descriptor: Int32) {
        let flags = fcntl(descriptor, F_GETFD, 0)
        if flags >= 0 { _ = fcntl(descriptor, F_SETFD, flags | FD_CLOEXEC) }
    }

    private func closePipe(_ pipe: PipePair) {
        close(pipe.readDescriptor)
        close(pipe.writeDescriptor)
    }

    private func waitForProcess(_ processID: pid_t) async -> Int32 {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                var status: Int32 = 0
                while waitpid(processID, &status, 0) < 0 {
                    if errno == EINTR { continue }
                    continuation.resume(returning: -1)
                    return
                }
                continuation.resume(returning: status)
            }
        }
    }

    private func waitForReaders(_ readers: DispatchGroup) async {
        await withCheckedContinuation { continuation in
            readers.notify(queue: DispatchQueue.global()) { continuation.resume() }
        }
    }

    private func processGroupExists(_ processGroupID: pid_t) -> Bool {
        if Darwin.kill(-processGroupID, 0) == 0 { return true }
        return errno == EPERM
    }

    private func decodeExitStatus(_ status: Int32) -> Int32 {
        guard status >= 0 else { return status }
        let signal = status & 0x7f
        if signal == 0 { return (status >> 8) & 0xff }
        return signal
    }

    private func checkSpawnStatus(_ status: Int32) throws {
        if status != 0 { throw spawnError(status) }
    }

    private func spawnError(_ code: Int32) -> CommandLineExecutionError {
        .launchFailed(String(cString: strerror(code)))
    }
}
