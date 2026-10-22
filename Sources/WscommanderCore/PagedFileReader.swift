import Darwin
import Foundation

public enum InspectorSearchMode: Equatable, Sendable {
    case text
    case hexadecimal
}

public struct InspectorSearchOptions: Sendable {
    public var mode: InspectorSearchMode
    public var encoding: InspectorTextEncoding?
    public var caseSensitive: Bool
    public var wholeWords: Bool
    public var regularExpression: Bool
    public var chunkSize: Int

    public init(mode: InspectorSearchMode = .text, encoding: InspectorTextEncoding? = nil,
                caseSensitive: Bool = false, wholeWords: Bool = false,
                regularExpression: Bool = false, chunkSize: Int = 256 * 1024) {
        self.mode = mode
        self.encoding = encoding
        self.caseSensitive = caseSensitive
        self.wholeWords = wholeWords
        self.regularExpression = regularExpression
        self.chunkSize = chunkSize
    }
}

public struct InspectorSearchMatch: Equatable, Sendable {
    public let byteRange: Range<UInt64>
    public init(byteRange: Range<UInt64>) { self.byteRange = byteRange }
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

    /// Streams a file in bounded chunks and returns the byte range of the first matching text or byte pattern.
    public func search(_ query: String, from startOffset: UInt64 = 0, backwards: Bool = false,
                       options: InspectorSearchOptions = .init(),
                       progress: (@Sendable (Double) -> Void)? = nil) throws -> InspectorSearchMatch? {
        guard !query.isEmpty, options.chunkSize > 0 else { return nil }
        let encoding: InspectorTextEncoding?
        if options.mode == .text {
            if let selected = options.encoding { encoding = selected }
            else {
                let sample = try read(offset: 0, count: min(4096, Int(fileSize)))
                encoding = Self.decode(sample).encoding
            }
        } else { encoding = nil }
        let foundationEncoding = encoding.map(Self.foundationEncoding(for:))
        let byteNeedle: [UInt8]
        if options.mode == .hexadecimal {
            let compact = query.filter { !$0.isWhitespace }
            guard !compact.isEmpty, compact.count.isMultiple(of: 2), let decoded = Self.decodeHex(compact) else { return nil }
            byteNeedle = decoded
        } else {
            guard let foundationEncoding else { return nil }
            if options.regularExpression {
                byteNeedle = []
            } else {
                let needleText = options.caseSensitive ? query : query.lowercased()
                guard let data = needleText.data(using: foundationEncoding) else { return nil }
                byteNeedle = Array(data)
            }
        }
        let regex: NSRegularExpression?
        if options.mode == .text {
            var pattern = options.regularExpression ? query : NSRegularExpression.escapedPattern(for: query)
            if options.wholeWords { pattern = "(?<![\\p{L}\\p{M}\\p{N}_])(?:\(pattern))(?![\\p{L}\\p{M}\\p{N}_])" }
            regex = try NSRegularExpression(pattern: pattern, options: options.caseSensitive ? [] : [.caseInsensitive])
        } else { regex = nil }
        let overlap = max(byteNeedle.count, options.regularExpression ? max(64 * 1024, query.utf8.count) : 0)
        let total = max(UInt64(1), fileSize)
        var lastReportedProgress = 0.0

        func matches(in data: Data, base: UInt64) -> [InspectorSearchMatch] {
            if options.mode == .hexadecimal {
                let bytes = Array(data)
                guard let range = (backwards ? bytes.lastRange(of: byteNeedle) : bytes.firstRange(of: byteNeedle)) else { return [] }
                let start = base + UInt64(range.lowerBound)
                return [InspectorSearchMatch(byteRange: start..<(start + UInt64(range.count)))]
            }
            guard let foundationEncoding, let text = String(data: data, encoding: foundationEncoding), let regex else { return [] }
            let nsText = text as NSString
            let found = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
            let ordered = backwards ? Array(found.reversed()) : found
            var result: [InspectorSearchMatch] = []
            for match in ordered where match.range.length > 0 {
                let startIndex = String.Index(utf16Offset: match.range.location, in: text)
                let endIndex = String.Index(utf16Offset: NSMaxRange(match.range), in: text)
                let prefix = text[..<startIndex]
                let matched = text[startIndex..<endIndex]
                guard let prefixData = prefix.data(using: foundationEncoding), let matchData = matched.data(using: foundationEncoding) else { continue }
                let matchStart = base + UInt64(prefixData.count)
                let matchEnd = matchStart + UInt64(matchData.count)
                result.append(InspectorSearchMatch(byteRange: matchStart..<matchEnd))
                if !backwards { break }
            }
            return result
        }

        if backwards {
            var cursor = min(startOffset, fileSize)
            var carry = Data()
            while cursor > 0 {
                try Task.checkCancellation()
                let begin = cursor > UInt64(options.chunkSize) ? cursor - UInt64(options.chunkSize) : 0
                let block = try read(offset: begin, count: Int(cursor - begin))
                if block.isEmpty { break }
                var combined = block
                combined.append(carry)
                if let match = matches(in: combined, base: begin).first(where: { $0.byteRange.lowerBound < startOffset }) {
                    progress?(1)
                    return match
                }
                carry = Data(block.prefix(overlap))
                cursor = begin
                let fraction = 1 - Double(cursor) / Double(total)
                if let progress, fraction - lastReportedProgress >= 0.01 {
                    progress(fraction)
                    lastReportedProgress = fraction
                }
            }
            progress?(1)
            return nil
        }

        var cursor = min(startOffset, fileSize)
        var carry = Data()
        while cursor < fileSize {
            try Task.checkCancellation()
            let block = try read(offset: cursor, count: options.chunkSize)
            if block.isEmpty { break }
            var combined = carry
            combined.append(block)
            let base = cursor - UInt64(carry.count)
            if let match = matches(in: combined, base: base).first(where: { $0.byteRange.lowerBound >= startOffset }) {
                progress?(1)
                return match
            }
            carry = Data(combined.suffix(overlap))
            cursor += UInt64(block.count)
            let fraction = min(1, Double(cursor) / Double(total))
            if let progress, fraction - lastReportedProgress >= 0.01 {
                progress(fraction)
                lastReportedProgress = fraction
            }
        }
        progress?(1)
        return nil
    }

    public func find(_ query: String, from startOffset: UInt64 = 0, backwards: Bool = false,
                     caseSensitive: Bool = false, mode: InspectorSearchMode = .text,
                     encoding: InspectorTextEncoding? = nil, chunkSize: Int = 256 * 1024) throws -> UInt64? {
        try search(query, from: startOffset, backwards: backwards,
                   options: InspectorSearchOptions(mode: mode, encoding: encoding,
                                                  caseSensitive: caseSensitive, chunkSize: chunkSize))?.byteRange.lowerBound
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
