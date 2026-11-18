import Darwin
import Foundation

public enum ProcessGroupRunnerError: Error, LocalizedError, Sendable {
    case launch(String)
    case failed(String)
    case outputTooLarge
    case timedOut(String)

    public var errorDescription: String? {
        switch self {
        case .launch(let message): String(localized: "Could not start system process: \(message)", bundle: .main, comment: "System process error.")
        case .failed(let message): message
        case .outputTooLarge: String(localized: "System process output exceeded the safety limit.", bundle: .main, comment: "System process error.")
        case .timedOut(let message): message
        }
    }
}
private func posixLaunchReason(_ code: Int32) -> String {
    "\(String(cString: strerror(code))) (errno \(code))"
}

struct ProcessGroupRunnerResult: Sendable {
    let standardOutput: Data
    let standardError: Data
    let exitStatus: Int32
    let outputTruncated: Bool
    let timedOut: Bool
}

/// Runs a system archive executable with an argument vector and a cancellable process group.
enum ProcessGroupRunner {
    static func run(
        executable: String,
        arguments: [String],
        workingDirectory: URL? = nil,
        timeout: TimeInterval? = nil,
        terminationGracePeriod: TimeInterval = 0.5,
        outputLimit: Int = 128 * 1024 * 1024,
        errorLimit: Int = 64 * 1024
    ) throws -> Data {
        let result = try runCaptured(executable: executable, arguments: arguments,
                                     workingDirectory: workingDirectory, timeout: timeout,
                                     progressResetTimeout: nil, terminationGracePeriod: terminationGracePeriod,
                                     outputLimit: outputLimit, errorLimit: errorLimit)
        if result.outputTruncated { throw ProcessGroupRunnerError.outputTooLarge }
        return result.standardOutput
    }

    static func runCaptured(
        executable: String,
        arguments: [String],
        workingDirectory: URL? = nil,
        timeout: TimeInterval? = nil,
        progressResetTimeout: TimeInterval? = nil,
        terminationGracePeriod: TimeInterval = 0.5,
        outputLimit: Int = 1024 * 1024,
        errorLimit: Int = 1024 * 1024
    ) throws -> ProcessGroupRunnerResult {
        try execute(executable: executable, arguments: arguments, workingDirectory: workingDirectory,
                    timeout: timeout, progressResetTimeout: progressResetTimeout,
                    terminationGracePeriod: terminationGracePeriod,
                    outputLimit: outputLimit, errorLimit: errorLimit, output: nil)
    }

    /// Runs the tool with its standard output in a new file at `outputURL`, which must be
    /// unused. The file is created here, so it is this process's by its descriptor, and it is
    /// recorded in the work folder the running task creates entries for (`StagedEntry`).
    /// `admit` is asked as in `runToDescriptor`, with the length of a piece and the file's descriptor.
    static func runToFile(
        executable: String,
        arguments: [String],
        outputURL: URL,
        errorLimit: Int = 64 * 1024,
        admitting admit: (@Sendable (Int, Int32) throws -> Void)? = nil
    ) throws {
        let output = try StagedEntry.createFile(at: outputURL).descriptor
        defer { _ = close(output) }
        try check(try runToDescriptor(executable: executable, arguments: arguments, output: output, errorLimit: errorLimit,
                                      admitting: admit.map { admit in { try admit($0, output) } }))
    }

    /// Runs the tool with its standard output in the file `output` holds open. The caller
    /// created that file and keeps the descriptor: what the tool wrote is in that file,
    /// whatever its name holds by now. Like `runCaptured`, this leaves the exit status to
    /// the caller.
    ///
    /// With `admit`, the tool is not given the file: its standard output is a pipe, and this
    /// process writes what arrives into the file, after `admit` was asked for every piece
    /// with its length. When `admit` throws, nothing more is written, the tool's process group
    /// is killed, and the error is thrown from here. That is how a decompressor's output is
    /// held to a budget (`ExpansionBudget`).
    static func runToDescriptor(
        executable: String,
        arguments: [String],
        output: Int32,
        errorLimit: Int = 64 * 1024,
        admitting admit: (@Sendable (Int) throws -> Void)? = nil
    ) throws -> ProcessGroupRunnerResult {
        try execute(executable: executable, arguments: arguments, workingDirectory: nil,
                    timeout: nil, progressResetTimeout: nil, terminationGracePeriod: 0.5,
                    outputLimit: 0, errorLimit: errorLimit, output: output, admitting: admit)
    }

    private static func execute(
        executable: String,
        arguments: [String],
        workingDirectory: URL?,
        timeout: TimeInterval?,
        progressResetTimeout: TimeInterval?,
        terminationGracePeriod: TimeInterval,
        outputLimit: Int,
        errorLimit: Int,
        output: Int32?,
        admitting admit: (@Sendable (Int) throws -> Void)? = nil
    ) throws -> ProcessGroupRunnerResult {
        try Task.checkCancellation()
        // Every descriptor opened here is closed on every way out of this function, from the
        // statement after the one that opened it. After the spawn the ends the tool reads and
        // writes are closed, and each end this process reads is handed to its reader, which
        // closes it.
        var owned: [Int32] = []
        defer { closeDescriptors(owned) }
        let stdin = open("/dev/null", O_RDONLY | O_CLOEXEC)
        guard stdin >= 0 else { throw ProcessGroupRunnerError.launch(posixLaunchReason(errno)) }
        owned.append(stdin)
        // The tool writes into the caller's file itself only when nothing counts its output.
        let stdout = output == nil || admit != nil ? try makePipe() : nil
        if let stdout { owned += [stdout.readDescriptor, stdout.writeDescriptor] }
        let stdoutFile: Int32
        if let output, stdout == nil {
            // A copy for the child; the caller keeps its own.
            stdoutFile = fcntl(output, F_DUPFD_CLOEXEC, 0)
            guard stdoutFile >= 0 else { throw ProcessGroupRunnerError.launch(posixLaunchReason(errno)) }
            owned.append(stdoutFile)
        } else {
            stdoutFile = -1
        }
        let stderr = try makePipe()
        owned += [stderr.readDescriptor, stderr.writeDescriptor]
        let stdoutWrite = stdout?.writeDescriptor ?? stdoutFile
        let processID = try spawnProcess(executable: executable, arguments: arguments,
                                         stdinDescriptor: stdin, stdoutDescriptor: stdoutWrite,
                                         stderrDescriptor: stderr.writeDescriptor,
                                         closeInChild: owned, workingDirectory: workingDirectory)
        closeDescriptors([stdin, stdoutWrite, stderr.writeDescriptor])
        owned = []

        var sink: (@Sendable (UnsafeRawBufferPointer) throws -> Void)?
        if let output, let admit {
            sink = { bytes in
                try admit(bytes.count)
                try writeAll(bytes, to: output)
            }
        }
        let stdoutCapture = stdout.map { BoundedPipeCapture(descriptor: $0.readDescriptor, limit: outputLimit, sink: sink) }
        let stderrCapture = BoundedPipeCapture(descriptor: stderr.readDescriptor, limit: errorLimit)
        if let stdoutCapture {
            DispatchQueue.global(qos: .utility).async { stdoutCapture.readToEnd() }
        }
        DispatchQueue.global(qos: .utility).async { stderrCapture.readToEnd() }

        var status: Int32 = 0
        var timedOut = false
        let startedAt = Date()
        let deadline = timeout.map { startedAt.addingTimeInterval($0) }
        while true {
            if Task.isCancelled {
                _ = terminateAndWait(processID, gracePeriod: terminationGracePeriod)
                // Nothing is written into the caller's file after this returns.
                if admit != nil { stdoutCapture?.waitUntilFinished() }
                throw CancellationError()
            }
            // The output was refused, or could not be written: the tool is not left running.
            if let refusal = stdoutCapture?.sinkFailure {
                _ = terminateAndWait(processID, gracePeriod: terminationGracePeriod)
                stdoutCapture?.waitUntilFinished()
                throw refusal
            }
            let now = Date()
            let mostRecentOutput = max(stdoutCapture?.lastActivity ?? startedAt, stderrCapture.lastActivity)
            let resetDeadlineReached = progressResetTimeout.map { now.timeIntervalSince(mostRecentOutput) >= $0 } ?? false
            if (deadline.map { now >= $0 } ?? false) || resetDeadlineReached {
                timedOut = true
                status = terminateAndWait(processID, gracePeriod: terminationGracePeriod)
                break
            }
            let result = waitpid(processID, &status, WNOHANG)
            if result == processID { break }
            if result < 0, errno != EINTR {
                let code = errno
                _ = terminateAndWait(processID, gracePeriod: terminationGracePeriod)
                if admit != nil { stdoutCapture?.waitUntilFinished() }
                throw ProcessGroupRunnerError.failed(String(cString: strerror(code)))
            }
            usleep(10_000)
        }

        stdoutCapture?.waitUntilFinished()
        stderrCapture.waitUntilFinished()
        // A tool that ended by itself in the same moment is reported like one that was killed.
        if let refusal = stdoutCapture?.sinkFailure { throw refusal }
        let truncated = stdoutCapture?.exceededLimit == true || stderrCapture.exceededLimit
        let result = ProcessGroupRunnerResult(
            standardOutput: stdoutCapture?.data ?? Data(),
            standardError: stderrCapture.data,
            exitStatus: decodeExitStatus(status),
            outputTruncated: truncated,
            timedOut: timedOut
        )
        try Task.checkCancellation()
        return result
    }

    static func spawnProcess(
        executable: String,
        arguments: [String],
        stdinDescriptor: Int32,
        stdoutDescriptor: Int32,
        stderrDescriptor: Int32,
        closeInChild: [Int32],
        workingDirectory: URL? = nil,
        environment: [String: String]? = nil
    ) throws -> pid_t {
        var actions: posix_spawn_file_actions_t? = nil
        let actionsStatus = posix_spawn_file_actions_init(&actions)
        guard actionsStatus == 0 else {
            throw ProcessGroupRunnerError.launch(posixLaunchReason(actionsStatus))
        }
        defer { posix_spawn_file_actions_destroy(&actions) }

        var attributes: posix_spawnattr_t? = nil
        let attributesStatus = posix_spawnattr_init(&attributes)
        guard attributesStatus == 0 else {
            throw ProcessGroupRunnerError.launch(posixLaunchReason(attributesStatus))
        }
        defer { posix_spawnattr_destroy(&attributes) }

        var setup = [
            posix_spawn_file_actions_adddup2(&actions, stdinDescriptor, STDIN_FILENO),
            posix_spawn_file_actions_adddup2(&actions, stdoutDescriptor, STDOUT_FILENO),
            posix_spawn_file_actions_adddup2(&actions, stderrDescriptor, STDERR_FILENO),
            posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP)),
            posix_spawnattr_setpgroup(&attributes, 0)
        ]
        for descriptor in Set(closeInChild) where descriptor > STDERR_FILENO {
            setup.append(posix_spawn_file_actions_addclose(&actions, descriptor))
        }
        if let workingDirectory {
            setup.append(workingDirectory.path.withCString { path in
                posix_spawn_file_actions_addchdir_np(&actions, path)
            })
        }
        if let status = setup.first(where: { $0 != 0 }) {
            throw ProcessGroupRunnerError.launch(posixLaunchReason(status))
        }

        let argumentPointers = ([executable] + arguments).map { strdup($0)! }
        var environmentValues = ProcessInfo.processInfo.environment
        if let environment {
            for (key, value) in environment { environmentValues[key] = value }
        }
        let environmentPointers = environmentValues.map { strdup("\($0.key)=\($0.value)")! }
        defer {
            for pointer in argumentPointers { free(pointer) }
            for pointer in environmentPointers { free(pointer) }
        }
        var argumentVector = argumentPointers.map(Optional.some)
        var environmentVector = environmentPointers.map(Optional.some)
        argumentVector.append(nil)
        environmentVector.append(nil)

        var processID: pid_t = 0
        let status = executable.withCString { path in
            argumentVector.withUnsafeMutableBufferPointer { argv in
                environmentVector.withUnsafeMutableBufferPointer { envp in
                    posix_spawn(&processID, path, &actions, &attributes, argv.baseAddress!, envp.baseAddress!)
                }
            }
        }
        guard status == 0 else {
            throw ProcessGroupRunnerError.launch(posixLaunchReason(status))
        }
        return processID
    }

    static func requestTermination(_ processGroupID: pid_t, gracePeriod: TimeInterval) {
        guard processGroupID > 0 else { return }
        _ = kill(-processGroupID, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + max(0, gracePeriod)) {
            if processGroupExists(processGroupID) { _ = kill(-processGroupID, SIGKILL) }
        }
    }

    @discardableResult
    static func terminateAndWait(_ processGroupID: pid_t, gracePeriod: TimeInterval = 0.5) -> Int32 {
        guard processGroupID > 0 else { return -1 }
        _ = kill(-processGroupID, SIGTERM)
        let deadline = Date().addingTimeInterval(max(0, gracePeriod))
        var status: Int32 = 0
        while Date() < deadline {
            let result = waitpid(processGroupID, &status, WNOHANG)
            if result == processGroupID {
                if processGroupExists(processGroupID) { _ = kill(-processGroupID, SIGKILL) }
                return status
            }
            if result < 0, errno != EINTR { break }
            usleep(10_000)
        }
        _ = kill(-processGroupID, SIGKILL)
        while waitpid(processGroupID, &status, 0) < 0, errno == EINTR {}
        return status
    }

    static func processGroupExists(_ processGroupID: pid_t) -> Bool {
        if kill(-processGroupID, 0) == 0 { return true }
        return errno == EPERM
    }

    private static func check(_ result: ProcessGroupRunnerResult) throws {
        if result.timedOut { throw ProcessGroupRunnerError.timedOut(String(decoding: result.standardError, as: UTF8.self)) }
        guard result.exitStatus == 0 else {
            let message = String(decoding: result.standardError, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw ProcessGroupRunnerError.failed(message.isEmpty ? String(localized: "System process failed.", bundle: .main, comment: "System process error.") : message)
        }
    }

    private static func makePipe() throws -> (readDescriptor: Int32, writeDescriptor: Int32) {
        var descriptors: [Int32] = [0, 0]
        guard Darwin.pipe(&descriptors) == 0 else {
            throw ProcessGroupRunnerError.launch(posixLaunchReason(errno))
        }
        for descriptor in descriptors {
            let flags = fcntl(descriptor, F_GETFD, 0)
            if flags >= 0 { _ = fcntl(descriptor, F_SETFD, flags | FD_CLOEXEC) }
        }
        return (descriptors[0], descriptors[1])
    }

    private static func closeDescriptors(_ descriptors: [Int32]) {
        for descriptor in descriptors where descriptor >= 0 { _ = close(descriptor) }
    }

    private static func writeAll(_ bytes: UnsafeRawBufferPointer, to descriptor: Int32) throws {
        var written = 0
        while written < bytes.count {
            let count = write(descriptor, bytes.baseAddress! + written, bytes.count - written)
            if count > 0 { written += count } else if count < 0, errno == EINTR { continue } else {
                throw ProcessGroupRunnerError.failed(String(cString: strerror(count < 0 ? errno : EIO)))
            }
        }
    }

    private static func decodeExitStatus(_ status: Int32) -> Int32 {
        guard status >= 0 else { return status }
        let signal = status & 0x7f
        return signal == 0 ? (status >> 8) & 0xff : signal
    }
}


private final class BoundedPipeCapture: @unchecked Sendable {
    private let descriptor: Int32
    private let limit: Int
    private let lock = NSLock()
    private let finished = DispatchSemaphore(value: 0)
    private var captured = Data()
    private var didExceed = false
    private var lastActivityAt = Date()
    /// Takes what arrives in place of the capture. Its first error ends the reading.
    private let sink: (@Sendable (UnsafeRawBufferPointer) throws -> Void)?
    private var failure: Error?
    init(descriptor: Int32, limit: Int, sink: (@Sendable (UnsafeRawBufferPointer) throws -> Void)? = nil) {
        self.descriptor = descriptor
        self.limit = max(0, limit)
        self.sink = sink
    }

    var sinkFailure: Error? {
        lock.lock()
        defer { lock.unlock() }
        return failure
    }

    var data: Data {
        lock.lock()
        defer { lock.unlock() }
        return captured
    }

    var exceededLimit: Bool {
        lock.lock()
        defer { lock.unlock() }
        return didExceed
    }
    var lastActivity: Date {
        lock.lock()
        defer { lock.unlock() }
        return lastActivityAt
    }

    func readToEnd() {
        defer {
            _ = close(descriptor)
            finished.signal()
        }
        var buffer = [UInt8](repeating: 0, count: 32 * 1024)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count == 0 { return }
            if count < 0 {
                if errno == EINTR { continue }
                return
            }
            if let sink {
                do {
                    try buffer.withUnsafeBytes { try sink(UnsafeRawBufferPointer(rebasing: $0[..<count])) }
                } catch {
                    // The pipe is closed on the way out, which also stops a tool that writes on.
                    lock.lock()
                    failure = error
                    lock.unlock()
                    return
                }
                lock.lock()
                lastActivityAt = Date()
                lock.unlock()
                continue
            }
            lock.lock()
            lastActivityAt = Date()
            let available = max(0, limit - captured.count)
            if count > available { didExceed = true }
            if available > 0 {
                captured.append(contentsOf: buffer.prefix(min(count, available)))
            }
            lock.unlock()
        }
    }

    func waitUntilFinished() {
        finished.wait()
    }
}
