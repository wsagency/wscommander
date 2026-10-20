import Darwin
import Foundation

public enum InspectorSearchMode: Equatable, Sendable {
    case text
    case hexadecimal
}

/// Bounded random-access reader for regular local files. Every operation reads at most its requested range.
public final class PagedFileReader: @unchecked Sendable {
    public static let defaultPageSize = 64 * 1024
    public let url: URL
    public let fileSize: UInt64
    private let descriptor: Int32

    public init(url: URL) throws {
        guard url.isFileURL else { throw FileInspectionError.notRegularFile }
        var before = stat()
        let status = url.withUnsafeFileSystemRepresentation { $0.map { Darwin.lstat($0, &before) } ?? -1 }
        guard status == 0 else { throw FileInspectionError.ioFailure(errno) }
        guard (before.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else { throw FileInspectionError.notRegularFile }
        let fd = url.withUnsafeFileSystemRepresentation { $0.map { Darwin.open($0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC) } ?? -1 }
        guard fd >= 0 else { throw FileInspectionError.ioFailure(errno) }
        var opened = stat()
        guard Darwin.fstat(fd, &opened) == 0 else { let code = errno; _ = Darwin.close(fd); throw FileInspectionError.ioFailure(code) }
        guard (opened.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), opened.st_dev == before.st_dev, opened.st_ino == before.st_ino else {
            _ = Darwin.close(fd)
            throw FileInspectionError.fileChangedDuringOpen
        }
        self.url = url
        self.fileSize = UInt64(max(0, opened.st_size))
        self.descriptor = fd
    }

    deinit { _ = Darwin.close(descriptor) }

    public func read(offset: UInt64, count: Int) throws -> Data {
        guard count >= 0 else { throw FileInspectionError.invalidPrefixLimit }
        guard offset < fileSize, count > 0 else { return Data() }
        let bounded = min(count, Int(min(UInt64(Int.max), fileSize - offset)))
        var result = Data(count: bounded)
        let readCount = result.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return 0 }
            return Darwin.pread(descriptor, base, bounded, off_t(offset))
        }
        if readCount < 0 { if errno == EINTR { return try read(offset: offset, count: count) }; throw FileInspectionError.ioFailure(errno) }
        if readCount < bounded { result.removeSubrange(readCount..<bounded) }
        return result
    }

    public func readPage(at offset: UInt64, pageSize: Int = PagedFileReader.defaultPageSize) throws -> Data {
        try read(offset: offset, count: pageSize)
    }

    /// Searches in bounded chunks and retains enough overlap to match patterns crossing page boundaries.
    public func find(_ query: String, from startOffset: UInt64 = 0, backwards: Bool = false, caseSensitive: Bool = false, mode: InspectorSearchMode = .text, encoding: InspectorTextEncoding? = nil, chunkSize: Int = 256 * 1024) throws -> UInt64? {
        let textEncoding: InspectorTextEncoding?
        if mode == .text {
            if let encoding { textEncoding = encoding }
            else {
                let sample = try read(offset: 0, count: min(4096, Int(fileSize)))
                textEncoding = Self.decode(sample).encoding
            }
        } else { textEncoding = nil }
        let needle: [UInt8]
        if mode == .hexadecimal {
            let compact = query.filter { !$0.isWhitespace }
            guard compact.count.isMultiple(of: 2), let bytes = Self.decodeHex(compact) else { return nil }
            needle = bytes
        } else {
            guard !query.isEmpty, let textEncoding else { return nil }
            let normalized = caseSensitive ? query : query.lowercased()
            guard let bytes = normalized.data(using: Self.foundationEncoding(for: textEncoding)) else { return nil }
            needle = Array(bytes)
        }
        guard !needle.isEmpty, chunkSize > 0, fileSize > 0 else { return nil }
        let overlap = needle.count - 1
        if backwards {
            var cursor = min(startOffset, fileSize)
            while cursor > 0 {
                try Task.checkCancellation()
                let blockSize = max(64 * 1024, max(chunkSize, needle.count + 1))
                let begin = cursor > UInt64(blockSize) ? cursor - UInt64(blockSize) : 0
                let bytes = try read(offset: begin, count: Int(cursor - begin))
                let haystack = Self.searchBytes(bytes, encoding: textEncoding, caseSensitive: caseSensitive, mode: mode)
                if let index = haystack.lastRange(of: needle)?.lowerBound { return begin + UInt64(index) }
                if begin == 0 { return nil }
                cursor = begin + UInt64(overlap)
            }
            return nil
        }
        var cursor = min(startOffset, fileSize)
        var carry = Data()
        while cursor < fileSize {
            try Task.checkCancellation()
            let bytes = try read(offset: cursor, count: chunkSize)
            if bytes.isEmpty { return nil }
            var combined = carry
            combined.append(bytes)
            let haystack = Self.searchBytes(combined, encoding: textEncoding, caseSensitive: caseSensitive, mode: mode)
            if let index = haystack.firstRange(of: needle)?.lowerBound {
                return cursor - UInt64(carry.count) + UInt64(index)
            }
            carry = Data(combined.suffix(overlap))
            cursor += UInt64(bytes.count)
        }
        return nil
    }

    public func offset(forLine line: UInt64, chunkSize: Int = 256 * 1024) throws -> UInt64 {
        guard line > 1 else { return 0 }
        var offset: UInt64 = 0
        var current: UInt64 = 1
        while offset < fileSize {
            try Task.checkCancellation()
            let data = try read(offset: offset, count: chunkSize)
            if data.isEmpty { break }
            for (index, byte) in data.enumerated() where byte == 0x0a {
                current += 1
                if current == line { return offset + UInt64(index) + 1 }
            }
            offset += UInt64(data.count)
        }
        return fileSize
    }

    public static func decode(_ data: Data, encoding: InspectorTextEncoding? = nil) -> (text: String, encoding: InspectorTextEncoding) {
        let detected: InspectorTextEncoding
        if let encoding { detected = encoding }
        else if data.starts(with: [0xef, 0xbb, 0xbf]) { detected = .utf8 }
        else if data.starts(with: [0xff, 0xfe]) { detected = .utf16LittleEndian }
        else if data.starts(with: [0xfe, 0xff]) { detected = .utf16BigEndian }
        else if data.count > 1 && data.prefix(128).filter({ $0 == 0 }).count > data.prefix(128).count / 4 {
            let zeroEven = data.enumerated().filter { $0.offset.isMultiple(of: 2) && $0.element == 0 }.count
            detected = zeroEven > data.count / 8 ? .utf16BigEndian : .utf16LittleEndian
        } else if String(data: data, encoding: .utf8) != nil { detected = .utf8 }
        else { detected = .windowsCP1252 }
        let bomLength: Int
        if detected == .utf8 && data.starts(with: [0xef, 0xbb, 0xbf]) { bomLength = 3 }
        else if (detected == .utf16LittleEndian && data.starts(with: [0xff, 0xfe])) || (detected == .utf16BigEndian && data.starts(with: [0xfe, 0xff])) { bomLength = 2 }
        else { bomLength = 0 }
        let payload = bomLength > 0 ? data.dropFirst(bomLength) : data[...]
        let enc: String.Encoding
        switch detected {
        case .utf8: enc = .utf8
        case .windowsCP1252: enc = .windowsCP1252
        case .isoLatin1: enc = .isoLatin1
        case .utf16LittleEndian: enc = .utf16LittleEndian
        case .utf16BigEndian: enc = .utf16BigEndian
        case .windowsCP1250: enc = .windowsCP1250
        case .macRoman: enc = .macOSRoman
        }
        return (String(data: Data(payload), encoding: enc) ?? String(decoding: payload, as: UTF8.self), detected)
    }

    public static func formatHexRow(_ data: Data, offset: UInt64) -> String {
        let hex = data.map { String(format: "%02X", $0) }.joined(separator: " ")
        let padding = max(0, 16 - data.count)
        let ascii = String(data.map { (0x20...0x7e).contains($0) ? Character(UnicodeScalar($0)) : "." })
        return String(format: "%08llX  ", offset) + hex + String(repeating: "   ", count: padding) + "  |" + ascii + "|"
    }
    public static func formatHexPage(_ data: Data, offset: UInt64) -> String {
        guard !data.isEmpty else { return "" }
        var rows: [String] = []
        rows.reserveCapacity((data.count + 15) / 16)
        for start in stride(from: 0, to: data.count, by: 16) {
            let end = min(start + 16, data.count)
            rows.append(formatHexRow(data.subdata(in: start..<end), offset: offset + UInt64(start)))
        }
        return rows.joined(separator: "\n")
    }

    private static func searchBytes(_ data: Data, encoding: InspectorTextEncoding?, caseSensitive: Bool, mode: InspectorSearchMode) -> [UInt8] {
        guard mode == .text, !caseSensitive, let encoding,
              let text = String(data: data, encoding: foundationEncoding(for: encoding)),
              let normalized = text.lowercased().data(using: foundationEncoding(for: encoding)) else { return Array(data) }
        return Array(normalized)
    }

    private static func foundationEncoding(for encoding: InspectorTextEncoding) -> String.Encoding {
        switch encoding {
        case .utf8: return .utf8
        case .windowsCP1252: return .windowsCP1252
        case .isoLatin1: return .isoLatin1
        case .utf16LittleEndian: return .utf16LittleEndian
        case .utf16BigEndian: return .utf16BigEndian
        case .windowsCP1250: return .windowsCP1250
        case .macRoman: return .macOSRoman
        }
    }

    private static func decodeHex(_ string: String) -> [UInt8]? {
        var result: [UInt8] = []
        var index = string.startIndex
        while index < string.endIndex {
            let end = string.index(index, offsetBy: 2)
            guard end <= string.endIndex, let byte = UInt8(string[index..<end], radix: 16) else { return nil }
            result.append(byte)
            index = end
        }
        return result
    }
}

private extension Array where Element == UInt8 {
    func firstRange(of needle: [UInt8]) -> Range<Int>? {
        guard needle.count <= count else { return nil }
        for start in 0...(count - needle.count) where self[start..<(start + needle.count)].elementsEqual(needle) { return start..<(start + needle.count) }
        return nil
    }
    func lastRange(of needle: [UInt8]) -> Range<Int>? {
        guard needle.count <= count else { return nil }
        for start in stride(from: count - needle.count, through: 0, by: -1) where self[start..<(start + needle.count)].elementsEqual(needle) { return start..<(start + needle.count) }
        return nil
    }
}
