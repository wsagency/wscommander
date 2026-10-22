import Darwin
import Foundation

/// File encoding formats supported by the encode/decode commands.
public enum FileEncodingFormat: Sendable {
    case base64
    case uuencode
    case xxencode
}

/// Errors raised while encoding or decoding files.
public enum FileEncodingError: Error, LocalizedError, Sendable {
    case notRegularFile(String)
    case outputExists(String)
    case malformedInput(String)
    case invalidFilename

    public var errorDescription: String? {
        switch self {
        case .notRegularFile(let path): return String(localized: "Encoding input is not a regular file: \(path)", bundle: .main, comment: "File encoding error when an input is not a regular file.")
        case .outputExists(let path): return String(localized: "Encoding output already exists: \(path)", bundle: .main, comment: "File encoding error when output would overwrite an existing file.")
        case .malformedInput(let path): return String(localized: "Malformed encoded input: \(path)", bundle: .main, comment: "File encoding error when encoded input is malformed.")
        case .invalidFilename: return String(localized: "An encoded filename cannot contain a newline.", bundle: .main, comment: "File encoding error for a filename containing a newline in a text format.")
        }
    }
}

/// Streaming Base64, traditional uuencode, and XXencode file conversions.
public enum FileEncoding {
    private static let ioBufferSize = 64 * 1024
    private static let base64Alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)

    /// Encodes a regular file as MIME Base64 with lines of at most 76 characters.
    public static func encodeBase64(from input: URL, to output: URL) throws {
        let source = try openRegularFile(input)
        defer { close(source.descriptor) }
        let destination = try OutputFile(url: output)
        let readBuffer = UnsafeMutableRawPointer.allocate(byteCount: ioBufferSize, alignment: 1)
        defer { readBuffer.deallocate() }
        let lineBuffer = UnsafeMutableRawPointer.allocate(byteCount: 77, alignment: 1)
        defer { lineBuffer.deallocate() }
        var carry: [UInt8] = []
        var lineLength = 0

        func writeCharacter(_ byte: UInt8) throws {
            lineBuffer.storeBytes(of: byte, toByteOffset: lineLength, as: UInt8.self)
            lineLength += 1
            if lineLength == 76 {
                lineBuffer.storeBytes(of: UInt8(10), toByteOffset: lineLength, as: UInt8.self)
                try writeAll(destination.descriptor, from: lineBuffer, count: 77)
                lineLength = 0
            }
        }

        while true {
            try Task.checkCancellation()
            let count = read(source.descriptor, readBuffer, ioBufferSize)
            if count < 0 {
                if errno == EINTR { continue }
                throw CorePOSIXError(errno)
            }
            if count == 0 { break }
            let inputBytes = readBuffer.assumingMemoryBound(to: UInt8.self)
            var index = 0
            while index < count {
                carry.append(inputBytes[index])
                index += 1
                if carry.count == 3 {
                    try encodeBase64Triple(carry[0], carry[1], carry[2], write: writeCharacter)
                    carry.removeAll(keepingCapacity: true)
                }
            }
        }
        if carry.count == 1 {
            try encodeBase64Triple(carry[0], 0, 0, padding: 2, write: writeCharacter)
        } else if carry.count == 2 {
            try encodeBase64Triple(carry[0], carry[1], 0, padding: 1, write: writeCharacter)
        }
        if lineLength > 0 {
            lineBuffer.storeBytes(of: UInt8(10), toByteOffset: lineLength, as: UInt8.self)
            try writeAll(destination.descriptor, from: lineBuffer, count: lineLength + 1)
        }
        try Task.checkCancellation()
        try destination.finish()
    }

    /// Decodes a MIME Base64 file while ignoring permitted ASCII whitespace.
    public static func decodeBase64(from input: URL, to output: URL) throws {
        let source = try openRegularFile(input)
        defer { close(source.descriptor) }
        let destination = try OutputFile(url: output)
        let inputBuffer = UnsafeMutableRawPointer.allocate(byteCount: ioBufferSize, alignment: 1)
        let outputBuffer = UnsafeMutableRawPointer.allocate(byteCount: ioBufferSize, alignment: 1)
        defer {
            inputBuffer.deallocate()
            outputBuffer.deallocate()
        }
        var quartet: [UInt8] = []
        quartet.reserveCapacity(4)
        var outputCount = 0
        var paddingSeen = false

        func appendDecoded(_ byte: UInt8) throws {
            outputBuffer.storeBytes(of: byte, toByteOffset: outputCount, as: UInt8.self)
            outputCount += 1
            if outputCount == ioBufferSize {
                try writeAll(destination.descriptor, from: outputBuffer, count: outputCount)
                outputCount = 0
            }
        }

        while true {
            try Task.checkCancellation()
            let count = read(source.descriptor, inputBuffer, ioBufferSize)
            if count < 0 {
                if errno == EINTR { continue }
                throw CorePOSIXError(errno)
            }
            if count == 0 { break }
            let bytes = inputBuffer.assumingMemoryBound(to: UInt8.self)
            for index in 0..<count {
                let byte = bytes[index]
                if isASCIIWhitespace(byte) { continue }
                guard !paddingSeen else { throw FileEncodingError.malformedInput(input.path) }
                quartet.append(byte)
                if quartet.count == 4 {
                    let decoded = try decodeBase64Quartet(quartet, input: input)
                    for value in decoded.bytes { try appendDecoded(value) }
                    paddingSeen = decoded.padded
                    quartet.removeAll(keepingCapacity: true)
                }
            }
        }
        guard quartet.isEmpty else { throw FileEncodingError.malformedInput(input.path) }
        if outputCount > 0 {
            try writeAll(destination.descriptor, from: outputBuffer, count: outputCount)
        }
        try Task.checkCancellation()
        try destination.finish()
    }

    /// UU-encodes a regular file, preserving its POSIX mode in the `begin` header.
    public static func encodeUU(from input: URL, to output: URL, filename: String? = nil) throws {
        let source = try openRegularFile(input)
        defer { close(source.descriptor) }
        let encodedName = filename ?? input.lastPathComponent
        guard !encodedName.contains("\n"), !encodedName.contains("\r") else {
            throw FileEncodingError.invalidFilename
        }
        let destination = try OutputFile(url: output)
        let mode = mode_t(source.info.st_mode & 0o777)
        let header = Array(String(format: "begin %03o %@\n", mode, encodedName).utf8)
        try writeAll(destination.descriptor, bytes: header)

        let buffer = UnsafeMutableRawPointer.allocate(byteCount: 45, alignment: 1)
        let line = UnsafeMutableRawPointer.allocate(byteCount: 62, alignment: 1)
        defer {
            buffer.deallocate()
            line.deallocate()
        }

        while true {
            try Task.checkCancellation()
            let count = try readUpTo(source.descriptor, into: buffer, capacity: 45)
            if count == 0 { break }
            let bytes = buffer.assumingMemoryBound(to: UInt8.self)
            var lineLength = 0
            line.storeBytes(of: encodeUUCharacter(UInt8(count)), toByteOffset: lineLength, as: UInt8.self)
            lineLength += 1
            var offset = 0
            while offset < count {
                let first = bytes[offset]
                let second = offset + 1 < count ? bytes[offset + 1] : 0
                let third = offset + 2 < count ? bytes[offset + 2] : 0
                let encoded: [UInt8] = [
                    (first >> 2) & 0x3f,
                    ((first << 4) | (second >> 4)) & 0x3f,
                    ((second << 2) | (third >> 6)) & 0x3f,
                    third & 0x3f
                ]
                for value in encoded {
                    line.storeBytes(of: encodeUUCharacter(value), toByteOffset: lineLength, as: UInt8.self)
                    lineLength += 1
                }
                offset += 3
            }
            line.storeBytes(of: UInt8(10), toByteOffset: lineLength, as: UInt8.self)
            try writeAll(destination.descriptor, from: line, count: lineLength + 1)
        }
        try Task.checkCancellation()
        try writeAll(destination.descriptor, bytes: Array("`\nend\n".utf8))
        try destination.finish()
    }

    /// Decodes a traditional `begin`/`end` uuencoded file and applies its recorded mode.
    public static func decodeUU(from input: URL, to output: URL) throws {
        let source = try openRegularFile(input)
        defer { close(source.descriptor) }
        let destination = try OutputFile(url: output)
        let reader = EncodedLineReader(descriptor: source.descriptor, path: input)
        guard let header = try reader.readLine(),
              let (mode, _) = parseUUHeader(header) else {
            throw FileEncodingError.malformedInput(input.path)
        }

        let outputBuffer = UnsafeMutableRawPointer.allocate(byteCount: ioBufferSize, alignment: 1)
        defer { outputBuffer.deallocate() }
        var outputCount = 0
        var sawEnd = false

        func appendDecoded(_ byte: UInt8) throws {
            outputBuffer.storeBytes(of: byte, toByteOffset: outputCount, as: UInt8.self)
            outputCount += 1
            if outputCount == ioBufferSize {
                try writeAll(destination.descriptor, from: outputBuffer, count: outputCount)
                outputCount = 0
            }
        }

        while let line = try reader.readLine() {
            try Task.checkCancellation()
            if line == Array("end".utf8) {
                sawEnd = true
                break
            }
            guard let first = line.first, (32...96).contains(first) else {
                throw FileEncodingError.malformedInput(input.path)
            }
            let decodedLength = Int(decodeUUCharacter(first))
            guard decodedLength <= 45 else { throw FileEncodingError.malformedInput(input.path) }
            if decodedLength == 0 {
                guard line.count == 1 else { throw FileEncodingError.malformedInput(input.path) }
                continue
            }
            let encodedLength = ((decodedLength + 2) / 3) * 4
            guard line.count == encodedLength + 1 else { throw FileEncodingError.malformedInput(input.path) }
            var lineIndex = 1
            var decodedCount = 0
            while decodedCount < decodedLength {
                let encodedValues = line[lineIndex..<(lineIndex + 4)]
                guard encodedValues.allSatisfy({ (32...96).contains($0) }) else {
                    throw FileEncodingError.malformedInput(input.path)
                }
                let a = decodeUUCharacter(line[lineIndex])
                let b = decodeUUCharacter(line[lineIndex + 1])
                let c = decodeUUCharacter(line[lineIndex + 2])
                let d = decodeUUCharacter(line[lineIndex + 3])
                lineIndex += 4
                let values = [
                    (a << 2) | (b >> 4),
                    (b << 4) | (c >> 2),
                    (c << 6) | d
                ]
                for value in values where decodedCount < decodedLength {
                    try appendDecoded(value)
                    decodedCount += 1
                }
            }
        }
        guard sawEnd else { throw FileEncodingError.malformedInput(input.path) }
        try Task.checkCancellation()
        if outputCount > 0 {
            try writeAll(destination.descriptor, from: outputBuffer, count: outputCount)
        }
        try destination.finish(mode: mode)
    }

    /// Encodes a regular file using the historical XXencode alphabet and begin/end framing.
    public static func encodeXX(from input: URL, to output: URL, filename: String? = nil) throws {
        let source = try openRegularFile(input)
        defer { close(source.descriptor) }
        let name = filename ?? input.lastPathComponent
        guard !name.contains("\n"), !name.contains("\r") else { throw FileEncodingError.invalidFilename }
        let destination = try OutputFile(url: output)
        let header = Array(String(format: "begin %03o %@\n", mode_t(source.info.st_mode & 0o777), name).utf8)
        try writeAll(destination.descriptor, bytes: header)
        let inputBuffer = UnsafeMutableRawPointer.allocate(byteCount: 45, alignment: 1)
        defer { inputBuffer.deallocate() }
        let alphabet = Array("+-0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz".utf8)
        while true {
            try Task.checkCancellation()
            let count = try readUpTo(source.descriptor, into: inputBuffer, capacity: 45)
            if count == 0 { break }
            var line = [UInt8](repeating: 0, count: 1 + ((count + 2) / 3) * 4 + 1)
            line[0] = alphabet[count]
            var offset = 0
            var out = 1
            let bytes = inputBuffer.assumingMemoryBound(to: UInt8.self)
            while offset < count {
                let a = bytes[offset]
                let b = offset + 1 < count ? bytes[offset + 1] : 0
                let c = offset + 2 < count ? bytes[offset + 2] : 0
                line[out] = alphabet[Int((a >> 2) & 0x3f)]
                line[out+1] = alphabet[Int(((a << 4) | (b >> 4)) & 0x3f)]
                line[out+2] = alphabet[Int(((b << 2) | (c >> 6)) & 0x3f)]
                line[out+3] = alphabet[Int(c & 0x3f)]
                offset += 3
                out += 4
            }
            line[out] = 10
            try writeAll(destination.descriptor, bytes: line)
        }
        try Task.checkCancellation()
        try writeAll(destination.descriptor, bytes: Array("+\nend\n".utf8))
        try destination.finish()
    }

    /// Decodes XXencoded input and applies the POSIX mode from its header.
    public static func decodeXX(from input: URL, to output: URL) throws {
        let source = try openRegularFile(input)
        defer { close(source.descriptor) }
        let destination = try OutputFile(url: output)
        let reader = EncodedLineReader(descriptor: source.descriptor, path: input)
        guard let header = try reader.readLine(), let (mode, _) = parseUUHeader(header) else {
            throw FileEncodingError.malformedInput(input.path)
        }
        let alphabet = Array("+-0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz".utf8)
        let values = Dictionary(uniqueKeysWithValues: alphabet.enumerated().map { ($1, UInt8($0)) })
        let outBuffer = UnsafeMutableRawPointer.allocate(byteCount: ioBufferSize, alignment: 1)
        defer { outBuffer.deallocate() }
        var outCount = 0
        var sawEnd = false
        func append(_ byte: UInt8) throws {
            outBuffer.storeBytes(of: byte, toByteOffset: outCount, as: UInt8.self)
            outCount += 1
            if outCount == ioBufferSize { try writeAll(destination.descriptor, from: outBuffer, count: outCount); outCount = 0 }
        }
        while let line = try reader.readLine() {
            try Task.checkCancellation()
            if line == Array("end".utf8) { sawEnd = true; break }
            guard let first = line.first, let lengthValue = values[first], lengthValue <= 45 else {
                throw FileEncodingError.malformedInput(input.path)
            }
            let length = Int(lengthValue)
            if length == 0 { guard line.count == 1 else { throw FileEncodingError.malformedInput(input.path) }; continue }
            let encodedCount = ((length + 2) / 3) * 4
            guard line.count == encodedCount + 1 else { throw FileEncodingError.malformedInput(input.path) }
            var decoded = 0
            var index = 1
            while decoded < length {
                guard let a=values[line[index]], let b=values[line[index+1]], let c=values[line[index+2]], let d=values[line[index+3]] else { throw FileEncodingError.malformedInput(input.path) }
                let group = [(a << 2) | (b >> 4), (b << 4) | (c >> 2), (c << 6) | d]
                for byte in group where decoded < length { try append(byte); decoded += 1 }
                index += 4
            }
        }
        guard sawEnd else { throw FileEncodingError.malformedInput(input.path) }
        try Task.checkCancellation()
        if outCount > 0 { try writeAll(destination.descriptor, from: outBuffer, count: outCount) }
        try destination.finish(mode: mode)
    }

    private static func encodeBase64Triple(
        _ first: UInt8,
        _ second: UInt8,
        _ third: UInt8,
        padding: Int = 0,
        write: (UInt8) throws -> Void
    ) throws {
        let values = [
            (first >> 2) & 0x3f,
            ((first << 4) | (second >> 4)) & 0x3f,
            ((second << 2) | (third >> 6)) & 0x3f,
            third & 0x3f
        ]
        let byteCount = 4 - padding
        for index in 0..<byteCount { try write(base64Alphabet[Int(values[index])]) }
        for _ in 0..<padding { try write(61) }
    }

    private static func decodeBase64Quartet(_ quartet: [UInt8], input: URL) throws -> (bytes: [UInt8], padded: Bool) {
        guard quartet.count == 4,
              let first = base64Value(quartet[0]),
              let second = base64Value(quartet[1]) else {
            throw FileEncodingError.malformedInput(input.path)
        }
        if quartet[2] == 61 {
            guard quartet[3] == 61, second & 0x0f == 0 else {
                throw FileEncodingError.malformedInput(input.path)
            }
            return ([first << 2 | second >> 4], true)
        }
        guard let third = base64Value(quartet[2]) else { throw FileEncodingError.malformedInput(input.path) }
        let byte1 = first << 2 | second >> 4
        let byte2 = second << 4 | third >> 2
        if quartet[3] == 61 {
            guard third & 0x03 == 0 else { throw FileEncodingError.malformedInput(input.path) }
            return ([byte1, byte2], true)
        }
        guard let fourth = base64Value(quartet[3]) else { throw FileEncodingError.malformedInput(input.path) }
        return ([byte1, byte2, third << 6 | fourth], false)
    }

    private static func base64Value(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 65...90: byte - 65
        case 97...122: byte - 97 + 26
        case 48...57: byte - 48 + 52
        case 43: 62
        case 47: 63
        default: nil
        }
    }

    private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 9 || byte == 10 || byte == 11 || byte == 12 || byte == 13 || byte == 32
    }

    private static func encodeUUCharacter(_ value: UInt8) -> UInt8 {
        let value = value & 0x3f
        return value == 0 ? 96 : value + 32
    }

    private static func decodeUUCharacter(_ value: UInt8) -> UInt8 {
        value == 96 || value == 32 ? 0 : (value - 32) & 0x3f
    }

    private static func parseUUHeader(_ line: [UInt8]) -> (mode_t, String)? {
        guard let text = String(bytes: line, encoding: .ascii), text.hasPrefix("begin ") else { return nil }
        let fields = text.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard fields.count == 3,
              let mode = UInt16(fields[1], radix: 8), mode <= 0o777 else { return nil }
        return (mode_t(mode), String(fields[2]))
    }

    private static func readUpTo(_ descriptor: Int32, into buffer: UnsafeMutableRawPointer, capacity: Int) throws -> Int {
        var total = 0
        while total < capacity {
            try Task.checkCancellation()
            let count = read(descriptor, buffer.advanced(by: total), capacity - total)
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                throw CorePOSIXError(errno)
            }
            total += count
        }
        return total
    }

    private static func openRegularFile(_ url: URL) throws -> (descriptor: Int32, info: stat) {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw CorePOSIXError(errno) }
        guard (info.st_mode & S_IFMT) == S_IFREG else { throw FileEncodingError.notRegularFile(url.path) }
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw CorePOSIXError(errno) }
        var opened = stat()
        guard fstat(descriptor, &opened) == 0 else {
            let error = errno
            close(descriptor)
            throw CorePOSIXError(error)
        }
        guard info.st_dev == opened.st_dev, info.st_ino == opened.st_ino else {
            close(descriptor)
            throw CorePOSIXError(ESTALE)
        }
        return (descriptor, opened)
    }

    private static func writeAll(_ descriptor: Int32, from buffer: UnsafeRawPointer, count: Int) throws {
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

    private static func writeAll(_ descriptor: Int32, bytes: [UInt8]) throws {
        try bytes.withUnsafeBytes { buffer in
            try writeAll(descriptor, from: buffer.baseAddress!, count: bytes.count)
        }
    }
}

private final class OutputFile {
    let url: URL
    let descriptor: Int32
    private var committed = false

    init(url: URL) throws {
        self.url = url
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else {
            if errno == EEXIST { throw FileEncodingError.outputExists(url.path) }
            throw CorePOSIXError(errno)
        }
        self.descriptor = descriptor
    }

    func finish(mode: mode_t? = nil) throws {
        if let mode, fchmod(descriptor, mode) != 0 { throw CorePOSIXError(errno) }
        guard fsync(descriptor) == 0 else { throw CorePOSIXError(errno) }
        guard close(descriptor) == 0 else { throw CorePOSIXError(errno) }
        committed = true
    }

    deinit {
        if !committed {
            close(descriptor)
            unlink(url.path)
        }
    }
}

private final class EncodedLineReader {
    private let descriptor: Int32
    private let path: URL
    private let bufferSize = 16 * 1024
    private var buffer = [UInt8](repeating: 0, count: 16 * 1024)
    private var offset = 0
    private var available = 0

    init(descriptor: Int32, path: URL) {
        self.descriptor = descriptor
        self.path = path
    }

    func readLine() throws -> [UInt8]? {
        var line: [UInt8] = []
        while true {
            try Task.checkCancellation()
            if offset == available {
                let count = read(descriptor, &buffer, bufferSize)
                if count == 0 { return line.isEmpty ? nil : line }
                if count < 0 {
                    if errno == EINTR { continue }
                    throw CorePOSIXError(errno)
                }
                offset = 0
                available = count
            }
            let byte = buffer[offset]
            offset += 1
            if byte == 10 { return line.last == 13 ? Array(line.dropLast()) : line }
            guard line.count < 4096 else { throw FileEncodingError.malformedInput(path.path) }
            line.append(byte)
        }
    }
}

