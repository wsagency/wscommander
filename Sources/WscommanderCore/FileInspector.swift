import Darwin
import Foundation

public enum InspectorTextEncoding: String, CaseIterable, Sendable {
    case utf8
    case windowsCP1252
    case isoLatin1
    case utf16LittleEndian
    case utf16BigEndian
    case windowsCP1250
    case macRoman

    public var displayName: String {
        switch self {
        case .utf8: return "UTF-8"
        case .windowsCP1252: return "Windows-1252"
        case .isoLatin1: return "ISO Latin-1"
        case .utf16LittleEndian: return "UTF-16 LE"
        case .utf16BigEndian: return "UTF-16 BE"
        case .windowsCP1250: return "Windows-1250"
        case .macRoman: return "MacRoman"
        }
    }

    fileprivate var foundationEncoding: String.Encoding {
        switch self {
        case .utf8: return .utf8
        case .windowsCP1252: return .windowsCP1252
        case .isoLatin1: return .isoLatin1
        case .utf16LittleEndian: return .utf16LittleEndian
        case .utf16BigEndian: return .utf16BigEndian
        case .windowsCP1250: return .windowsCP1250
        case .macRoman: return .macOSRoman
        }
    }
}

public struct FileInspectionRequest: Equatable, Sendable {
    public let url: URL
    public let prefixLimit: Int
    public let fallbackEncoding: InspectorTextEncoding?

    public init(url: URL, prefixLimit: Int = LocalFileInspector.defaultPrefixLimit, fallbackEncoding: InspectorTextEncoding? = nil) {
        self.url = url
        self.prefixLimit = prefixLimit
        self.fallbackEncoding = fallbackEncoding
    }
}

public enum FileInspectionError: Error, Equatable, LocalizedError, Sendable {
    case notRegularFile
    case invalidPrefixLimit
    case fileChangedDuringOpen
    case ioFailure(Int32)

    public var errorDescription: String? {
        switch self {
        case .notRegularFile: return String(localized: "Inspection is available for regular files only; directories and symbolic links are not followed.", bundle: .main, comment: "Inspection error for a non-regular file.")
        case .invalidPrefixLimit: return String(localized: "The inspection prefix must be between 0 and the configured maximum.", bundle: .main, comment: "Inspection error for an invalid prefix size.")
        case .fileChangedDuringOpen: return String(localized: "The file changed while the inspection was opening it.", bundle: .main, comment: "Inspection error when the file changes during opening.")
        case .ioFailure(let code): return String(cString: strerror(code))
        }
    }
}

public struct FileInspection: Equatable, Sendable {
    public let fileSize: UInt64
    public let bytesRead: UInt64
    public let isTruncated: Bool
    public let text: String?
    public let textEncodingUsed: InspectorTextEncoding?
    public let hexDump: String

    public init(fileSize: UInt64, bytesRead: UInt64, isTruncated: Bool, text: String?, textEncodingUsed: InspectorTextEncoding?, hexDump: String) {
        self.fileSize = fileSize
        self.bytesRead = bytesRead
        self.isTruncated = isTruncated
        self.text = text
        self.textEncodingUsed = textEncodingUsed
        self.hexDump = hexDump
    }
}

public struct LocalFileInspector: Sendable {
    public static let defaultPrefixLimit = 64 * 1024
    public static let maximumPrefixLimit = 16 * 1024 * 1024
    private let readChunkSize = 32 * 1024

    public init() {}

    public func inspect(_ request: FileInspectionRequest) async throws -> FileInspection {
        guard request.prefixLimit >= 0, request.prefixLimit <= Self.maximumPrefixLimit else {
            throw FileInspectionError.invalidPrefixLimit
        }
        guard request.url.isFileURL else { throw FileInspectionError.notRegularFile }
        let worker = Task.detached(priority: .userInitiated) {
            try Self.readPrefix(request, chunkSize: readChunkSize)
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private static func readPrefix(_ request: FileInspectionRequest, chunkSize: Int) throws -> FileInspection {
        try Task.checkCancellation()
        var beforeOpen = stat()
        let statResult = request.url.withUnsafeFileSystemRepresentation { path in
            path.map { Darwin.lstat($0, &beforeOpen) } ?? -1
        }
        guard statResult == 0 else { throw FileInspectionError.ioFailure(errno) }
        guard (beforeOpen.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else { throw FileInspectionError.notRegularFile }

        let descriptor = request.url.withUnsafeFileSystemRepresentation { path in
            path.map { Darwin.open($0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC) } ?? -1
        }
        guard descriptor >= 0 else {
            if errno == ELOOP { throw FileInspectionError.notRegularFile }
            throw FileInspectionError.ioFailure(errno)
        }
        defer { _ = Darwin.close(descriptor) }

        var opened = stat()
        guard Darwin.fstat(descriptor, &opened) == 0 else { throw FileInspectionError.ioFailure(errno) }
        guard (opened.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else { throw FileInspectionError.notRegularFile }
        guard beforeOpen.st_dev == opened.st_dev, beforeOpen.st_ino == opened.st_ino else { throw FileInspectionError.fileChangedDuringOpen }

        let fileSize = UInt64(max(0, opened.st_size))
        var data = Data()
        data.reserveCapacity(request.prefixLimit)
        let bufferCapacity = min(request.prefixLimit, chunkSize)
        if bufferCapacity > 0 {
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferCapacity, alignment: 1)
            defer { buffer.deallocate() }
            while data.count < request.prefixLimit {
                try Task.checkCancellation()
                let requested = min(bufferCapacity, request.prefixLimit - data.count)
                let count = Darwin.read(descriptor, buffer, requested)
                if count == 0 { break }
                if count < 0 {
                    if errno == EINTR { continue }
                    throw FileInspectionError.ioFailure(errno)
                }
                data.append(buffer.assumingMemoryBound(to: UInt8.self), count: count)
            }
        }
        try Task.checkCancellation()

        let decoded = decodeText(data, fallback: request.fallbackEncoding)
        return FileInspection(
            fileSize: fileSize,
            bytesRead: UInt64(data.count),
            isTruncated: UInt64(data.count) < fileSize,
            text: decoded.text,
            textEncodingUsed: decoded.encoding,
            hexDump: makeHexDump(data)
        )
    }

    private static func decodeText(_ data: Data, fallback: InspectorTextEncoding?) -> (text: String?, encoding: InspectorTextEncoding?) {
        if let text = String(data: data, encoding: .utf8) { return (text, .utf8) }
        let detected: InspectorTextEncoding?
        if data.starts(with: [0xff, 0xfe]) { detected = .utf16LittleEndian }
        else if data.starts(with: [0xfe, 0xff]) { detected = .utf16BigEndian }
        else {
            let sample = data.prefix(128)
            let zeroEven = sample.enumerated().filter { $0.offset.isMultiple(of: 2) && $0.element == 0 }.count
            let zeroOdd = sample.enumerated().filter { !$0.offset.isMultiple(of: 2) && $0.element == 0 }.count
            if fallback == nil && zeroOdd > sample.count / 4 { detected = .utf16LittleEndian }
            else if fallback == nil && zeroEven > sample.count / 4 { detected = .utf16BigEndian }
            else if fallback == nil {
                let controls = sample.filter { $0 < 0x20 && ![0x09, 0x0a, 0x0d].contains($0) }.count
                detected = sample.isEmpty || controls * 10 > sample.count ? nil : .windowsCP1252
            } else { detected = fallback }
        }
        guard let encoding = detected, encoding != .utf8,
              let text = String(data: data.dropFirst((encoding == .utf16LittleEndian && data.starts(with: [0xff, 0xfe])) || (encoding == .utf16BigEndian && data.starts(with: [0xfe, 0xff])) ? 2 : 0), encoding: encoding.foundationEncoding) else { return (nil, nil) }
        return (text, encoding)
    }

    private static func makeHexDump(_ data: Data) -> String {
        guard !data.isEmpty else { return "" }
        let digits = Array("0123456789ABCDEF".utf8)
        let rowSize = 16
        let rowCount = (data.count + rowSize - 1) / rowSize
        var output: [UInt8] = []
        output.reserveCapacity(rowCount * 80)
        for row in 0..<rowCount {
            let offset = row * rowSize
            let count = min(rowSize, data.count - offset)
            for shift in stride(from: 28, through: 0, by: -4) {
                output.append(digits[(offset >> shift) & 0x0f])
            }
            output.append(contentsOf: [0x20, 0x20])
            for column in 0..<rowSize {
                if column < count {
                    let byte = data[offset + column]
                    output.append(digits[Int(byte >> 4)])
                    output.append(digits[Int(byte & 0x0f)])
                } else {
                    output.append(contentsOf: [0x20, 0x20])
                }
                if column != rowSize - 1 { output.append(0x20) }
            }
            output.append(contentsOf: [0x20, 0x20, 0x7c])
            for column in 0..<count {
                let byte = data[offset + column]
                output.append((0x20...0x7e).contains(byte) ? byte : 0x2e)
            }
            output.append(0x7c)
            if row != rowCount - 1 { output.append(0x0a) }
        }
        return String(decoding: output, as: UTF8.self)
    }
}
