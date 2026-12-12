import CryptoKit
import Darwin
import Foundation

public struct ChecksumResult: Sendable, Equatable {
    public let sha256: String
    public let bytesRead: UInt64

    public init(sha256: String, bytesRead: UInt64) {
        self.sha256 = sha256
        self.bytesRead = bytesRead
    }
}

public enum ChecksumError: Error, Equatable, LocalizedError, Sendable {
    case invalidExpectedHex
    case notRegularFile

    public var errorDescription: String? {
        switch self {
        case .invalidExpectedHex:
            return String(localized: "Expected SHA-256 must be exactly 64 hexadecimal characters.", bundle: .main, comment: "Checksum validation error for an incorrectly formatted expected SHA-256 digest.")
        case .notRegularFile:
            return String(localized: "The checksum input is not a regular file.", bundle: .main, comment: "Checksum error when the input is not a regular file.")
        }
    }
}

public enum Checksums {
    public static func sha256(of url: URL, bufferSize: Int = 64 * 1024) throws -> ChecksumResult {
        guard bufferSize > 0 else { throw CorePOSIXError(EINVAL) }
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw CorePOSIXError(errno) }
        guard (info.st_mode & S_IFMT) == S_IFREG else { throw ChecksumError.notRegularFile }

        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw CorePOSIXError(errno) }
        defer { _ = close(descriptor) }

        var openedInfo = stat()
        guard fstat(descriptor, &openedInfo) == 0 else { throw CorePOSIXError(errno) }
        guard (openedInfo.st_mode & S_IFMT) == S_IFREG else { throw ChecksumError.notRegularFile }
        guard info.st_dev == openedInfo.st_dev, info.st_ino == openedInfo.st_ino else {
            throw CorePOSIXError(ESTALE)
        }

        return try sha256(descriptor: descriptor, bufferSize: bufferSize)
    }

    /// Hash from the current offset of a held, readable regular file.
    static func sha256(descriptor: Int32, bufferSize: Int = 256 * 1024,
                       cancellable: Bool = true, checkpoint: () -> Void = {}) throws -> ChecksumResult {
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 1)
        defer { buffer.deallocate() }
        var hasher = SHA256()
        var total: UInt64 = 0
        while true {
            checkpoint()
            if cancellable { try Task.checkCancellation() }
            let count = read(descriptor, buffer, bufferSize)
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                throw CorePOSIXError(errno)
            }
            buffer.withMemoryRebound(to: UInt8.self, capacity: count) { bytes in
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: bytes, count: count))
            }
            total += UInt64(count)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return ChecksumResult(sha256: digest, bytesRead: total)
    }

    public static func verify(_ url: URL, expectedSHA256: String, bufferSize: Int = 64 * 1024) throws -> Bool {
        guard expectedSHA256.utf8.count == 64,
              expectedSHA256.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
            throw ChecksumError.invalidExpectedHex
        }
        let result = try sha256(of: url, bufferSize: bufferSize)
        return result.sha256 == expectedSHA256.lowercased()
    }
}

