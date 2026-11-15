import Darwin
import Foundation

public enum SSHHostKeyError: Error, LocalizedError, Sendable, Equatable {
    case changed(String)
    case scanFailed(String)

    public var errorDescription: String? {
        switch self {
        case .changed(let detail): String(localized: "The SSH host key changed. For your protection, the connection was refused and the saved key was not replaced.\n\(detail)", bundle: .main, comment: "SSH host key error.")
        case .scanFailed(let detail): String(localized: "Could not verify the SSH host key: \(detail)", bundle: .main, comment: "SSH host key error.")
        }
    }
}

public struct SSHScannedHostKey: Sendable, Equatable {
    public let host: String
    public let port: UInt16
    public let line: String
    public let fingerprint: String

    public init(host: String, port: UInt16, line: String, fingerprint: String) {
        self.host = host
        self.port = port
        self.line = line
        self.fingerprint = fingerprint
    }

}
public enum SSHHostKeySupport {
    public static func scan(host: String, port: UInt16) throws -> SSHScannedHostKey {
        guard !host.isEmpty, !host.hasPrefix("-"), !host.contains(where: \.isWhitespace),
              !host.contains("\0"), port > 0 else {
            throw SSHHostKeyError.scanFailed(String(localized: "The SSH host or port is invalid.", bundle: .main, comment: "SSH host key error."))
        }
        var lastError = String(localized: "No host key was returned by ssh-keyscan.", bundle: .main, comment: "SSH host key error.")
        for keyType in ["ed25519", "ecdsa", "rsa"] {
            let result = try ProcessGroupRunner.runCaptured(
                executable: "/usr/bin/ssh-keyscan",
                arguments: ["-T", "5", "-p", String(port), "-t", keyType, host],
                timeout: 7,
                outputLimit: 256 * 1024,
                errorLimit: 16 * 1024
            )
            guard !result.timedOut else {
                lastError = String(localized: "ssh-keyscan timed out while requesting \(keyType).", bundle: .main, comment: "SSH host key error.")
                continue
            }
            let candidates = String(decoding: result.standardOutput, as: UTF8.self)
                .split(whereSeparator: \.isNewline)
                .map(String.init)
                .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            if let line = candidates.first {
                let fingerprint = try fingerprint(forKeyLine: line)
                return SSHScannedHostKey(host: host, port: port, line: line, fingerprint: fingerprint)
            }
            let diagnostic = String(decoding: result.standardError, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !diagnostic.isEmpty { lastError = diagnostic }
        }
        throw SSHHostKeyError.scanFailed(lastError)
    }

    public static func fingerprint(forKeyLine line: String) throws -> String {
        let fingerprintProcess = Process()
        fingerprintProcess.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        fingerprintProcess.arguments = ["-lf", "-"]
        let input = Pipe()
        let output = Pipe()
        let errors = Pipe()
        fingerprintProcess.standardInput = input
        fingerprintProcess.standardOutput = output
        fingerprintProcess.standardError = errors
        do { try fingerprintProcess.run() }
        catch { throw SSHHostKeyError.scanFailed(error.localizedDescription) }
        input.fileHandleForWriting.write(Data((line.trimmingCharacters(in: .whitespacesAndNewlines) + "\n").utf8))
        try? input.fileHandleForWriting.close()
        let fingerprintData = output.fileHandleForReading.readDataToEndOfFile()
        let errorData = errors.fileHandleForReading.readDataToEndOfFile()
        fingerprintProcess.waitUntilExit()
        guard fingerprintProcess.terminationStatus == 0,
              let fingerprintLine = String(data: fingerprintData, encoding: .utf8)?.split(whereSeparator: \.isNewline).first,
              let fingerprint = fingerprintLine.split(whereSeparator: \.isWhitespace).dropFirst().first else {
            let message = String(decoding: errorData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw SSHHostKeyError.scanFailed(message.isEmpty ? String(localized: "ssh-keygen could not parse the scanned key.", bundle: .main, comment: "SSH host key error.") : message)
        }
        return String(fingerprint)
    }

    /// Appends a scanned key with an O_APPEND write while holding an advisory lock.
    /// Existing records are never overwritten; exact duplicate lines are ignored.
    public static func trust(_ scannedKey: SSHScannedHostKey, homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        let sshDirectory = homeDirectory.appendingPathComponent(".ssh", isDirectory: true)
        var isDirectory: ObjCBool = false
        if !FileManager.default.fileExists(atPath: sshDirectory.path, isDirectory: &isDirectory) {
            try FileManager.default.createDirectory(at: sshDirectory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        }
        let knownHosts = sshDirectory.appendingPathComponent("known_hosts")
        let descriptor = open(knownHosts.path, O_RDWR | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw RemoteFileSystemError.io(String(localized: "Could not open known_hosts: \(String(cString: strerror(errno)))", bundle: .main, comment: "SSH host key error.")) }
        defer { _ = close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw RemoteFileSystemError.io(String(localized: "Could not lock known_hosts.", bundle: .main, comment: "SSH host key error.")) }
        defer { _ = flock(descriptor, LOCK_UN) }
        let existing = try Data(contentsOf: knownHosts)
        let line = scannedKey.line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { throw SSHHostKeyError.scanFailed(String(localized: "The scanned host key is empty.", bundle: .main, comment: "SSH host key error.")) }
        let existingLines = String(decoding: existing, as: UTF8.self).split(whereSeparator: \.isNewline)
        guard !existingLines.contains(where: { String($0) == line }) else { return }
        var append = Data()
        if !existing.isEmpty && existing.last != 0x0a { append.append(0x0a) }
        append.append(contentsOf: line.utf8)
        append.append(0x0a)
        try append.withUnsafeBytes { buffer in
            guard let baseAddress = buffer.baseAddress else { return }
            let written = Darwin.write(descriptor, baseAddress, buffer.count)
            guard written == buffer.count else { throw RemoteFileSystemError.io(String(localized: "Could not append to known_hosts: \(String(cString: strerror(errno)))", bundle: .main, comment: "SSH host key error.")) }
        }
    }

    public static func mapSSHFailure(_ stderr: String, host: String, port: UInt16) -> RemoteFileSystemError? {
        let lower = stderr.lowercased()
        if lower.contains("remote host identification has changed") || lower.contains("host key for ") && lower.contains("has changed") {
            return .hostKeyChanged(stderr)
        }
        if lower.contains("host key verification failed") || lower.contains("no ed25519 host key is known")
            || lower.contains("no ecdsa host key is known") || lower.contains("no rsa host key is known") {
            return .hostKeyConfirmationRequired(host: host, port: port)
        }
        if lower.contains("permission denied") || lower.contains("authentication failed") {
            return .authenticationFailed
        }
        return nil
    }
}
