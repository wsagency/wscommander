import Darwin
import Foundation

/// One-shot, same-user Unix-domain socket transport for OpenSSH askpass.
public final class SSHAskpassChannel: @unchecked Sendable {
    static let pathEnvironmentKey = "WSCOMMANDER_ASKPASS_SOCKET"
    static let nonceEnvironmentKey = "WSCOMMANDER_ASKPASS_NONCE"
    static let markerArgument = "--wscommander-ssh-askpass"

    let socketPath: String
    let nonce: String
    private let password: String
    private let directory: String
    private let listener: Int32
    private let timeout: TimeInterval
    private let lock = NSLock()
    private var consumed = false

    init(password: String, timeout: TimeInterval = 15) throws {
        self.password = password
        self.timeout = timeout
        var template = Array("\(NSTemporaryDirectory())wscommander-askpass.XXXXXX".utf8CString)
        let creation = template.withUnsafeMutableBufferPointer { buffer -> (String?, Int32) in
            guard let baseAddress = buffer.baseAddress else { return (nil, EINVAL) }
            guard let created = mkdtemp(baseAddress) else { return (nil, errno) }
            return (String(cString: created), 0)
        }
        guard let createdDirectory = creation.0 else {
            throw RemoteFileSystemError.io("Could not create a private askpass directory: \(String(cString: strerror(creation.1)))")
        }
        directory = createdDirectory
        guard chmod(directory, 0o700) == 0 else {
            let code = errno
            _ = rmdir(directory)
            throw RemoteFileSystemError.io("Could not secure the askpass directory: \(String(cString: strerror(code)))")
        }
        socketPath = directory + "/channel.sock"
        nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "") + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            _ = rmdir(directory)
            throw RemoteFileSystemError.io("Could not create the askpass socket: \(String(cString: strerror(errno)))")
        }
        let descriptorFlags = fcntl(descriptor, F_GETFD, 0)
        guard descriptorFlags >= 0, fcntl(descriptor, F_SETFD, descriptorFlags | FD_CLOEXEC) == 0 else {
            let code = errno
            _ = close(descriptor)
            _ = rmdir(directory)
            throw RemoteFileSystemError.io("Could not secure the askpass socket descriptor: \(String(cString: strerror(code)))")
        }
        listener = descriptor
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let encodedPath = Array(socketPath.utf8CString)
        let addressCapacity = MemoryLayout.size(ofValue: address.sun_path)
        guard encodedPath.count <= addressCapacity else {
            _ = close(descriptor)
            _ = rmdir(directory)
            throw RemoteFileSystemError.io("The askpass socket path is too long.")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { target in
            target.initializeMemory(as: CChar.self, repeating: 0)
            target.copyBytes(from: encodedPath.map { UInt8(bitPattern: $0) })
        }
        let bindStatus = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindStatus == 0, chmod(socketPath, 0o600) == 0, listen(descriptor, 1) == 0 else {
            let code = errno
            _ = close(descriptor)
            _ = unlink(socketPath)
            _ = rmdir(directory)
            throw RemoteFileSystemError.io("Could not prepare the askpass socket: \(String(cString: strerror(code)))")
        }
    }

    deinit {
        _ = close(listener)
        _ = unlink(socketPath)
        _ = rmdir(directory)
    }

    var environment: [String: String] {
        [Self.pathEnvironmentKey: socketPath, Self.nonceEnvironmentKey: nonce]
    }

    /// Blocks until the helper connects once, validates the peer and nonce, then sends the password.
    func serveOnce() throws {
        lock.lock()
        guard !consumed else {
            lock.unlock()
            throw RemoteFileSystemError.authenticationFailed
        }
        consumed = true
        lock.unlock()
        var descriptor = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        let ready = poll(&descriptor, 1, Int32(min(Double(Int32.max), max(1, timeout * 1000))))
        guard ready > 0 else { throw RemoteFileSystemError.connectionLost(String(localized: "SSH password request timed out.", bundle: .main, comment: "SSH password prompt error.")) }
        let peer = accept(listener, nil, nil)
        guard peer >= 0 else { throw RemoteFileSystemError.connectionLost(String(localized: "Could not accept the SSH password request.", bundle: .main, comment: "SSH password prompt error.")) }
        defer { _ = close(peer) }
        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        guard getpeereid(peer, &peerUID, &peerGID) == 0, peerUID == getuid() else {
            throw RemoteFileSystemError.authenticationFailed
        }
        let received = try Self.readExactly(peer, count: nonce.utf8.count, timeout: timeout)
        guard Self.constantTimeEqual(received, Data(nonce.utf8)) else {
            throw RemoteFileSystemError.authenticationFailed
        }
        var response = Data(password.utf8)
        response.append(0x0a)
        try Self.writeAll(peer, data: response)
        response.resetBytes(in: 0..<response.count)
    }

    public static func runHelperIfRequested(arguments: [String] = CommandLine.arguments,
                                            environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        do {
            guard var response = try helperPassword(arguments: arguments, environment: environment) else { return false }
            response.append(0x0a)
            try writeAll(STDOUT_FILENO, data: response)
            response.resetBytes(in: 0..<response.count)
            _exit(0)
        } catch {
            _exit(2)
        }
    }

    /// Reads one password for tests and for the app's pre-NSApplication helper mode.
    public static func helperPassword(arguments: [String], environment: [String: String],
                                      timeout: TimeInterval = 15) throws -> Data? {
        let markerWasPassed = arguments.dropFirst().first == markerArgument
        let launchedByOpenSSH = environment["SSH_ASKPASS_REQUIRE"] == "force"
            && environment[pathEnvironmentKey] != nil && environment[nonceEnvironmentKey] != nil
        guard markerWasPassed || launchedByOpenSSH else { return nil }
        guard let path = environment[pathEnvironmentKey], let nonce = environment[nonceEnvironmentKey],
              !path.isEmpty, !nonce.isEmpty else { throw RemoteFileSystemError.authenticationFailed }
        return try requestPassword(socketPath: path, nonce: nonce, timeout: timeout)
    }

    static func requestPassword(socketPath: String, nonce: String, timeout: TimeInterval = 15) throws -> Data {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw RemoteFileSystemError.authenticationFailed }
        let descriptorFlags = fcntl(descriptor, F_GETFD, 0)
        guard descriptorFlags >= 0, fcntl(descriptor, F_SETFD, descriptorFlags | FD_CLOEXEC) == 0 else {
            _ = close(descriptor)
            throw RemoteFileSystemError.authenticationFailed
        }
        defer { _ = close(descriptor) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let encodedPath = Array(socketPath.utf8CString)
        guard encodedPath.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            throw RemoteFileSystemError.authenticationFailed
        }
        withUnsafeMutableBytes(of: &address.sun_path) { target in
            target.initializeMemory(as: CChar.self, repeating: 0)
            target.copyBytes(from: encodedPath.map { UInt8(bitPattern: $0) })
        }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else { throw RemoteFileSystemError.authenticationFailed }
        try writeAll(descriptor, data: Data(nonce.utf8))
        var pollDescriptor = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        guard poll(&pollDescriptor, 1, Int32(min(Double(Int32.max), max(1, timeout * 1000)))) > 0 else {
            throw RemoteFileSystemError.connectionLost(String(localized: "SSH password request timed out.", bundle: .main, comment: "SSH password prompt error."))
        }
        return try readUntilNewline(descriptor, timeout: timeout)
    }

    private static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        return zip(lhs, rhs).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private static func readExactly(_ descriptor: Int32, count: Int, timeout: TimeInterval) throws -> Data {
        var result = Data()
        result.reserveCapacity(count)
        var byte: UInt8 = 0
        while result.count < count {
            var pollDescriptor = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            guard poll(&pollDescriptor, 1, Int32(min(Double(Int32.max), max(1, timeout * 1000)))) > 0 else {
                throw RemoteFileSystemError.connectionLost(String(localized: "SSH password request timed out.", bundle: .main, comment: "SSH password prompt error."))
            }
            let received = Darwin.read(descriptor, &byte, 1)
            if received == 1 { result.append(byte) }
            else if received < 0 && errno == EINTR { continue }
            else { throw RemoteFileSystemError.authenticationFailed }
        }
        return result
    }

    private static func readUntilNewline(_ descriptor: Int32, timeout: TimeInterval) throws -> Data {
        var result = Data()
        var byte: UInt8 = 0
        while result.count < 64 * 1024 {
            var pollDescriptor = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            guard poll(&pollDescriptor, 1, Int32(min(Double(Int32.max), max(1, timeout * 1000)))) > 0 else {
                throw RemoteFileSystemError.connectionLost(String(localized: "SSH password request timed out.", bundle: .main, comment: "SSH password prompt error."))
            }
            let count = Darwin.read(descriptor, &byte, 1)
            guard count == 1 else { throw RemoteFileSystemError.authenticationFailed }
            if byte == 0x0a { return result }
            result.append(byte)
        }
        throw RemoteFileSystemError.authenticationFailed
    }

    private static func writeAll(_ descriptor: Int32, data: Data) throws {
        try data.withUnsafeBytes { buffer in
            guard let baseAddress = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(descriptor, baseAddress.advanced(by: offset), buffer.count - offset)
                if count > 0 { offset += count }
                else if count < 0 && errno == EINTR { continue }
                else { throw RemoteFileSystemError.authenticationFailed }
            }
        }
    }
}
