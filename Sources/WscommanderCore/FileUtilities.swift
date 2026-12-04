import CryptoKit
import Darwin
import Foundation

/// Errors returned by split, combine, and checksum operations.
public enum FileUtilitiesError: Error, LocalizedError, Sendable {
    case invalidRequest
    case notRegularFile(String)
    case outputExists(String)
    case missingPart(String)
    case verificationMismatch
    case malformedManifest
    case unsupportedChecksumExtension(String)

    public var errorDescription: String? {
        switch self {
        case .invalidRequest:
            return String(localized: "The file utility request is invalid.", bundle: .main, comment: "File utility error for an incomplete request.")
        case .notRegularFile(let path):
            return String(localized: "Not a regular file: \(path)", bundle: .main, comment: "File utility error when an input is not a regular file.")
        case .outputExists(let path):
            return String(localized: "Output already exists: \(path)", bundle: .main, comment: "File utility error when the output path already exists.")
        case .missingPart(let path):
            return String(localized: "Missing split part: \(path)", bundle: .main, comment: "File utility error when a split-file part is missing.")
        case .verificationMismatch:
            return String(localized: "The combined file does not match its manifest.", bundle: .main, comment: "File utility error when a combined file fails manifest verification.")
        case .malformedManifest:
            return String(localized: "The split manifest is malformed.", bundle: .main, comment: "File utility error for a malformed split-file manifest.")
        case .unsupportedChecksumExtension(let ext):
            return String(localized: "Unsupported checksum file extension: .\(ext)", bundle: .main, comment: "File utility error for an unsupported checksum extension.")
        }
    }
}

/// Information about the files created by a split operation.
public struct SplitResult: Sendable, Equatable {
    public let parts: [URL]
    public let manifest: URL
    public let size: UInt64
    public let sha256: String
}

private let utilityBufferSize = 64 * 1024


private func writeAll(_ descriptor: Int32, buffer: UnsafeRawPointer, count: Int) throws {
    var offset = 0
    while offset < count {
        let written = Darwin.write(descriptor, buffer.advanced(by: offset), count - offset)
        if written < 0 {
            if errno == EINTR { continue }
            throw CorePOSIXError(errno)
        }
        guard written > 0 else { throw CorePOSIXError(EIO) }
        offset += written
    }
}

private func regularFileStat(_ url: URL) throws -> stat {
    var info = stat()
    guard lstat(url.path, &info) == 0 else { throw CorePOSIXError(errno) }
    guard (info.st_mode & S_IFMT) == S_IFREG else {
        throw FileUtilitiesError.notRegularFile(url.path)
    }
    return info
}

private func openUtilityFile(_ url: URL) throws -> Int32 {
    let original = try regularFileStat(url)
    let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW)
    guard descriptor >= 0 else { throw CorePOSIXError(errno) }

    var opened = stat()
    guard fstat(descriptor, &opened) == 0 else {
        let error = errno
        _ = close(descriptor)
        throw CorePOSIXError(error)
    }
    guard original.st_dev == opened.st_dev,
          original.st_ino == opened.st_ino,
          (opened.st_mode & S_IFMT) == S_IFREG else {
        _ = close(descriptor)
        throw CorePOSIXError(ESTALE)
    }
    return descriptor
}

/// Split and combine regular files using bounded streaming buffers.
public struct FileUtilities {
    /// Splits `source` into fixed-size numbered parts and writes a SHA-256 manifest.
    /// Existing part or manifest outputs cause an error before any output is written.
    public static func split(
        _ source: URL,
        partSize: UInt64,
        to directory: URL,
        progress: (@Sendable (UInt64) -> Void)? = nil
    ) throws -> SplitResult {
        guard partSize > 0 else { throw FileUtilitiesError.invalidRequest }

        let sourceDescriptor = try openUtilityFile(source)
        defer { _ = close(sourceDescriptor) }

        var initialInfo = stat()
        guard fstat(sourceDescriptor, &initialInfo) == 0 else {
            throw CorePOSIXError(errno)
        }
        let sourceSize = UInt64(initialInfo.st_size)
        let partCount = max(UInt64(1), (sourceSize + partSize - 1) / partSize)
        guard partCount <= UInt64(Int.max) else { throw FileUtilitiesError.invalidRequest }

        let stem = source.lastPathComponent
        let parts = (1...partCount).map { index in
            directory.appendingPathComponent(String(format: "%@.%03llu", stem, index))
        }
        let manifest = directory.appendingPathComponent(stem + ".crc")
        for output in parts + [manifest] {
            var existing = stat()
            if lstat(output.path, &existing) == 0 {
                throw FileUtilitiesError.outputExists(output.path)
            }
            if errno != ENOENT { throw CorePOSIXError(errno) }
        }

        var createdOutputs: [URL] = []
        var committed = false
        defer {
            if !committed {
                for url in createdOutputs { _ = unlink(url.path) }
            }
        }

        let buffer = UnsafeMutableRawPointer.allocate(byteCount: utilityBufferSize, alignment: 1)
        defer { buffer.deallocate() }
        var hasher = SHA256()
        var bytesRead: UInt64 = 0

        for part in parts {
            try Task.checkCancellation()
            let outputDescriptor = open(part.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
            guard outputDescriptor >= 0 else { throw CorePOSIXError(errno) }
            createdOutputs.append(part)

            let result: Result<Void, Error>
            do {
                var remaining = min(partSize, sourceSize - bytesRead)
                while remaining > 0 {
                    try Task.checkCancellation()
                    let requested = Int(min(UInt64(utilityBufferSize), remaining))
                    let count = read(sourceDescriptor, buffer, requested)
                    if count == 0 { throw CorePOSIXError(EIO) }
                    if count < 0 {
                        if errno == EINTR { continue }
                        throw CorePOSIXError(errno)
                    }
                    buffer.withMemoryRebound(to: UInt8.self, capacity: count) { bytes in
                        hasher.update(bufferPointer: UnsafeRawBufferPointer(start: bytes, count: count))
                    }
                    try writeAll(outputDescriptor, buffer: buffer, count: count)
                    bytesRead += UInt64(count)
                    remaining -= UInt64(count)
                    progress?(bytesRead)
                }
                try Task.checkCancellation()
                result = .success(())
            } catch {
                result = .failure(error)
            }

            let closeStatus = close(outputDescriptor)
            if case .failure(let error) = result { throw error }
            if closeStatus != 0 { throw CorePOSIXError(errno) }
        }

        var finalInfo = stat()
        guard fstat(sourceDescriptor, &finalInfo) == 0 else { throw CorePOSIXError(errno) }
        guard finalInfo.st_dev == initialInfo.st_dev,
              finalInfo.st_ino == initialInfo.st_ino,
              finalInfo.st_size == initialInfo.st_size,
              bytesRead == sourceSize else {
            throw CorePOSIXError(ESTALE)
        }

        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        let manifestText = "name=\(stem)\nsize=\(bytesRead)\nparts=\(parts.count)\nsha256=\(digest)\n"
        let manifestDescriptor = open(manifest.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard manifestDescriptor >= 0 else { throw CorePOSIXError(errno) }
        createdOutputs.append(manifest)
        let manifestBytes = Array(manifestText.utf8)
        do {
            try manifestBytes.withUnsafeBytes { bytes in
                try writeAll(manifestDescriptor, buffer: bytes.baseAddress!, count: manifestBytes.count)
            }
        } catch {
            _ = close(manifestDescriptor)
            throw error
        }
        guard close(manifestDescriptor) == 0 else { throw CorePOSIXError(errno) }

        committed = true
        return SplitResult(parts: parts, manifest: manifest, size: bytesRead, sha256: digest)
    }

    /// Combines consecutive numbered parts beginning at `.001` into a new file.
    /// If a manifest exists, the combined size and SHA-256 digest must match it.
    public static func combine(
        firstPart: URL,
        to destination: URL,
        progress: (@Sendable (UInt64) -> Void)? = nil
    ) throws -> URL {
        guard firstPart.lastPathComponent.hasSuffix(".001") else {
            throw FileUtilitiesError.invalidRequest
        }

        var destinationInfo = stat()
        if lstat(destination.path, &destinationInfo) == 0 {
            throw FileUtilitiesError.outputExists(destination.path)
        }
        if errno != ENOENT { throw CorePOSIXError(errno) }

        let prefix = String(firstPart.lastPathComponent.dropLast(4))
        let directory = firstPart.deletingLastPathComponent()
        let manifest = directory.appendingPathComponent(prefix + ".crc")
        var expectedSize: UInt64?
        var expectedHash: String?
        var partCount: Int?

        var manifestInfo = stat()
        if lstat(manifest.path, &manifestInfo) == 0 {
            guard let text = try? String(contentsOf: manifest, encoding: .utf8) else {
                throw FileUtilitiesError.malformedManifest
            }
            let fields = Dictionary(
                text.split(separator: "\n").compactMap { line -> (String, String)? in
                    let pair = line.split(separator: "=", maxSplits: 1)
                    guard pair.count == 2 else { return nil }
                    return (String(pair[0]), String(pair[1]))
                },
                uniquingKeysWith: { first, _ in first }
            )
            guard let size = UInt64(fields["size"] ?? ""),
                  let count = Int(fields["parts"] ?? ""), count > 0,
                  let hash = fields["sha256"], hash.count == 64 else {
                throw FileUtilitiesError.malformedManifest
            }
            expectedSize = size
            partCount = count
            expectedHash = hash.lowercased()
        } else if errno != ENOENT {
            throw CorePOSIXError(errno)
        }

        let outputDescriptor = open(destination.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard outputDescriptor >= 0 else { throw CorePOSIXError(errno) }
        var completed = false
        defer {
            _ = close(outputDescriptor)
            if !completed { _ = unlink(destination.path) }
        }

        let buffer = UnsafeMutableRawPointer.allocate(byteCount: utilityBufferSize, alignment: 1)
        defer { buffer.deallocate() }
        var hasher = SHA256()
        var bytesWritten: UInt64 = 0
        var index = 1

        while partCount == nil || index <= partCount! {
            try Task.checkCancellation()
            let part = directory.appendingPathComponent(String(format: "%@.%03d", prefix, index))
            let inputDescriptor: Int32
            do {
                inputDescriptor = try openUtilityFile(part)
            } catch {
                if let posixError = error as? CorePOSIXError, posixError.code == ENOENT {
                    throw FileUtilitiesError.missingPart(part.path)
                }
                throw error
            }

            do {
                while true {
                    try Task.checkCancellation()
                    let count = read(inputDescriptor, buffer, utilityBufferSize)
                    if count == 0 { break }
                    if count < 0 {
                        if errno == EINTR { continue }
                        throw CorePOSIXError(errno)
                    }
                    buffer.withMemoryRebound(to: UInt8.self, capacity: count) { bytes in
                        hasher.update(bufferPointer: UnsafeRawBufferPointer(start: bytes, count: count))
                    }
                    try writeAll(outputDescriptor, buffer: buffer, count: count)
                    bytesWritten += UInt64(count)
                    progress?(bytesWritten)
                }
            } catch {
                _ = close(inputDescriptor)
                throw error
            }
            guard close(inputDescriptor) == 0 else { throw CorePOSIXError(errno) }

            index += 1
            if partCount == nil {
                let nextPart = directory.appendingPathComponent(String(format: "%@.%03d", prefix, index))
                var nextInfo = stat()
                if lstat(nextPart.path, &nextInfo) != 0 {
                    if errno == ENOENT { break }
                    throw CorePOSIXError(errno)
                }
            }
        }

        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        if let expectedSize, expectedSize != bytesWritten {
            throw FileUtilitiesError.verificationMismatch
        }
        if let expectedHash, expectedHash != digest {
            throw FileUtilitiesError.verificationMismatch
        }
        completed = true
        return destination
    }
}

/// Supported algorithms for standard checksum files.
public enum ChecksumAlgorithm: String, CaseIterable, Sendable {
    case crc32 = "sfv"
    case md5
    case sha1
    case sha256
    case sha384
    case sha512
    case sha3_256 = "sha3-256"
    case sha3_512 = "sha3-512"
    case blake3
}

/// Result status for an entry in a checksum file.
public enum ChecksumEntryStatus: Sendable, Equatable {
    case ok
    case mismatch
    case missing
    case unreadable
}

/// Verification result for one checksum line; `name` is relative to the checksum file's directory.
public struct ChecksumEntryResult: Sendable, Equatable {
    public let name: String
    public let status: ChecksumEntryStatus

    public init(name: String, status: ChecksumEntryStatus) {
        self.name = name
        self.status = status
    }
}

/// Results and malformed-line numbers produced by checksum verification.
public struct ChecksumVerification: Sendable, Equatable {
    public let entries: [ChecksumEntryResult]
    public let malformedLines: [Int]

    public init(entries: [ChecksumEntryResult], malformedLines: [Int]) {
        self.entries = entries
        self.malformedLines = malformedLines
    }
}

/// Read size for `FileChecksums.digest`; larger than `utilityBufferSize` to cut syscalls while hashing.
private let checksumBufferSize = 256 * 1024

/// Streaming state for exactly one checksum algorithm.
private enum ActiveChecksum {
    case crc32(UInt32)
    case md5(Insecure.MD5)
    case sha1(Insecure.SHA1)
    case sha256(SHA256)
    case sha384(SHA384)
    case sha512(SHA512)
    case sha3(SHA3)
    case blake3(BLAKE3)

    init(_ algorithm: ChecksumAlgorithm) {
        switch algorithm {
        case .crc32: self = .crc32(0xffff_ffff)
        case .md5: self = .md5(Insecure.MD5())
        case .sha1: self = .sha1(Insecure.SHA1())
        case .sha256: self = .sha256(SHA256())
        case .sha384: self = .sha384(SHA384())
        case .sha512: self = .sha512(SHA512())
        case .sha3_256: self = .sha3(SHA3(bits: 256))
        case .sha3_512: self = .sha3(SHA3(bits: 512))
        case .blake3: self = .blake3(BLAKE3())
        }
    }

    mutating func update(_ input: UnsafeRawBufferPointer) {
        switch self {
        case .crc32(let crc): self = .crc32(CRC32.update(crc, input))
        case .md5(var state): state.update(bufferPointer: input); self = .md5(state)
        case .sha1(var state): state.update(bufferPointer: input); self = .sha1(state)
        case .sha256(var state): state.update(bufferPointer: input); self = .sha256(state)
        case .sha384(var state): state.update(bufferPointer: input); self = .sha384(state)
        case .sha512(var state): state.update(bufferPointer: input); self = .sha512(state)
        case .sha3(var state): state.update(input); self = .sha3(state)
        case .blake3(var state): state.update(input); self = .blake3(state)
        }
    }

    mutating func finalize() -> [UInt8] {
        switch self {
        case .crc32(let crc): return withUnsafeBytes(of: crc ^ 0xffff_ffff) { Array($0.reversed()) }
        case .md5(let state): return Array(state.finalize())
        case .sha1(let state): return Array(state.finalize())
        case .sha256(let state): return Array(state.finalize())
        case .sha384(let state): return Array(state.finalize())
        case .sha512(let state): return Array(state.finalize())
        case .sha3(var state): return state.finalize()
        case .blake3(var state): return state.finalize()
        }
    }
}

/// Computes, writes, and verifies standard checksum files.
public enum FileChecksums {
    /// Computes a file digest using a single bounded reusable buffer. With `length`, the digest
    /// is of the file's first `length` bytes, and the file must have that many.
    public static func digest(_ url: URL, algorithm: ChecksumAlgorithm, first length: UInt64? = nil) throws -> String {
        var remaining = length
        let descriptor = try openUtilityFile(url)
        defer { _ = close(descriptor) }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: checksumBufferSize, alignment: 1)
        defer { buffer.deallocate() }

        // Only the selected algorithm's state is constructed.
        var hasher = ActiveChecksum(algorithm)
        while true {
            try Task.checkCancellation()
            if remaining == 0 { break }
            let count = read(descriptor, buffer, Int(min(UInt64(checksumBufferSize), remaining ?? .max)))
            if count == 0 {
                guard remaining == nil else { throw CorePOSIXError(code: EIO, path: url.path) }
                break
            }
            if count < 0 {
                if errno == EINTR { continue }
                throw CorePOSIXError(errno)
            }
            remaining = remaining.map { $0 - UInt64(count) }
            hasher.update(UnsafeRawBufferPointer(start: buffer, count: count))
        }

        let digestBytes = hasher.finalize()
        return digestBytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Writes standard lowercase-hex checksum lines atomically without overwriting.
    public static func write(
        _ urls: [URL],
        algorithm: ChecksumAlgorithm,
        to output: URL,
        relativeTo base: URL
    ) throws {
        var existing = stat()
        if lstat(output.path, &existing) == 0 {
            throw FileUtilitiesError.outputExists(output.path)
        }
        if errno != ENOENT { throw CorePOSIXError(errno) }

        let temporary = output.deletingLastPathComponent().appendingPathComponent(
            ".\(output.lastPathComponent).\(UUID().uuidString).tmp"
        )
        var descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw CorePOSIXError(errno) }
        var committed = false
        defer {
            if descriptor >= 0 { _ = close(descriptor) }
            if !committed { _ = unlink(temporary.path) }
        }

        for url in urls {
            try Task.checkCancellation()
            let name: String
            if url.path.hasPrefix(base.path + "/") {
                name = String(url.path.dropFirst(base.path.count + 1))
            } else {
                name = url.lastPathComponent
            }
            let digestValue = try digest(url, algorithm: algorithm)
            let line = algorithm == .crc32
                ? "\(name) \(digestValue.uppercased())\n"
                : "\(digestValue)  \(name)\n"
            let bytes = Array(line.utf8)
            try bytes.withUnsafeBytes { input in
                try writeAll(descriptor, buffer: input.baseAddress!, count: bytes.count)
            }
        }

        try Task.checkCancellation()
        guard fsync(descriptor) == 0 else { throw CorePOSIXError(errno) }
        guard close(descriptor) == 0 else {
            descriptor = -1
            throw CorePOSIXError(errno)
        }
        descriptor = -1
        if Darwin.renamex_np(temporary.path, output.path, UInt32(RENAME_EXCL)) != 0 {
            if errno == EEXIST { throw FileUtilitiesError.outputExists(output.path) }
            throw CorePOSIXError(errno)
        }
        committed = true
    }

    /// Verifies a standard checksum file and reports each entry independently.
    /// Supports `.sfv`, `.md5`, `.sha1`, `.sha256`, `.sha384`, `.sha512`, `.sha3-256`, `.sha3-512`, and `.blake3`.
    public static func verify(_ checksumFile: URL) throws -> ChecksumVerification {
        guard let algorithm = ChecksumAlgorithm(rawValue: checksumFile.pathExtension.lowercased()) else {
            throw FileUtilitiesError.unsupportedChecksumExtension(checksumFile.pathExtension)
        }
        let text = try String(contentsOf: checksumFile, encoding: .utf8)
        var results: [ChecksumEntryResult] = []
        var malformedLines: [Int] = []
        let expectedLength: Int
        switch algorithm {
        case .crc32: expectedLength = 8
        case .md5: expectedLength = 32
        case .sha1: expectedLength = 40
        case .sha256: expectedLength = 64
        case .sha384: expectedLength = 96
        case .sha512: expectedLength = 128
        case .sha3_256, .blake3: expectedLength = 64
        case .sha3_512: expectedLength = 128
        }

        for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let value = String(line)
            if algorithm == .crc32 && value.trimmingCharacters(in: .whitespaces).hasPrefix(";") { continue }
            guard !value.isEmpty else { continue }
            let hex: String
            let name: String
            if algorithm == .crc32 {
                let tokens = value.split(whereSeparator: \.isWhitespace)
                guard tokens.count >= 2,
                      tokens[tokens.count - 1].count == expectedLength,
                      tokens[tokens.count - 1].utf8.allSatisfy({
                          (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
                      }) else {
                    malformedLines.append(index + 1)
                    continue
                }
                hex = String(tokens[tokens.count - 1])
                let hashStart = value.range(of: hex, options: .backwards)!.lowerBound
                name = String(value[..<hashStart]).trimmingCharacters(in: .whitespaces)
            } else {
                guard value.count > expectedLength + 2 else {
                    malformedLines.append(index + 1)
                    continue
                }
                let separator = value.index(value.startIndex, offsetBy: expectedLength)
                guard value[separator...].hasPrefix("  ") else {
                    malformedLines.append(index + 1)
                    continue
                }
                hex = String(value[..<separator])
                name = String(value[value.index(separator, offsetBy: 2)...])
            }
            guard !name.isEmpty,
                  hex.utf8.allSatisfy({
                      (48...57).contains($0) || (97...102).contains($0) || (65...70).contains($0)
                  }) else {
                malformedLines.append(index + 1)
                continue
            }

            let file = checksumFile.deletingLastPathComponent().appendingPathComponent(name)
            do {
                let status: ChecksumEntryStatus = try digest(file, algorithm: algorithm) == hex.lowercased()
                    ? .ok
                    : .mismatch
                results.append(ChecksumEntryResult(name: name, status: status))
            } catch {
                var fileInfo = stat()
                let isMissing = lstat(file.path, &fileInfo) != 0 && errno == ENOENT
                results.append(ChecksumEntryResult(name: name, status: isMissing ? .missing : .unreadable))
            }
        }
        return ChecksumVerification(entries: results, malformedLines: malformedLines)
    }
}
