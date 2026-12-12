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

    /// Each nominal byte boundary belongs to the scalar containing it. Rounding
    /// both ends toward that scalar's start makes adjacent pages meet exactly,
    /// regardless of direction. Keep incomplete or malformed bytes at true EOF.
    public func readTextPage(at offset: UInt64, pageSize: Int = PagedFileReader.defaultPageSize,
                             encoding: InspectorTextEncoding? = nil) throws -> (offset: UInt64, data: Data) {
        guard pageSize >= 4, pageSize <= Int.max - 6 else { throw FileInspectionError.invalidPrefixLimit }
        guard offset < fileSize else { return (fileSize, Data()) }
        let behind = Int(min(offset, 3))
        let windowStart = offset - UInt64(behind)
        let bytes = try read(offset: windowStart, count: behind + pageSize + 3)
        let selected: InspectorTextEncoding
        if let encoding {
            selected = encoding
        } else {
            // The lookbehind can start on an odd byte. Detect byte order only
            // from the file's actual beginning, even for direct offset jumps.
            let sample = windowStart == 0 && (bytes.count >= 128 || bytes.count == fileSize)
                ? bytes : try read(offset: 0, count: 128)
            selected = Self.utf16Encoding(in: sample) ?? .utf8
        }

        func aligned(_ index: Int) -> Int {
            guard index > 0, index < bytes.count else { return index }
            switch selected {
            case .utf16LittleEndian, .utf16BigEndian:
                let unit = index - Int((windowStart + UInt64(index)) % 2)
                guard unit >= 2, unit + 1 < bytes.count else { return unit }
                let highByte = unit + (selected == .utf16LittleEndian ? 1 : 0)
                if (0xd8...0xdb).contains(bytes[highByte - 2]), (0xdc...0xdf).contains(bytes[highByte]) {
                    return unit - 2
                }
                return unit
            case .utf8:
                guard bytes[index] & 0xc0 == 0x80 else { return index }
                var lead = index
                while lead > 0, index - lead < 3, bytes[lead] & 0xc0 == 0x80 { lead -= 1 }
                let length: Int
                switch bytes[lead] {
                case 0xc2...0xdf: length = 2
                case 0xe0...0xef: length = 3
                case 0xf0...0xf4: length = 4
                default: return index
                }
                guard lead + length > index, lead + length <= bytes.count,
                      String(data: bytes[lead..<(lead + length)], encoding: .utf8) != nil else { return index }
                return lead
            default: return index
            }
        }

        let start = aligned(min(behind, bytes.count))
        let boundary = min(behind + pageSize, bytes.count)
        var end = aligned(boundary)
        // A legacy single-byte file can coincidentally have a valid UTF-8 pair
        // at the boundary. Keep all its bytes when the prefix disproves UTF-8.
        if offset == 0, encoding == nil, selected == .utf8, end < boundary,
           String(data: bytes.prefix(end), encoding: .utf8) == nil {
            end = boundary
        }
        return (windowStart + UInt64(start), bytes.subdata(in: start..<end))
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
        if options.mode == .text, !options.regularExpression, let encoding, let foundationEncoding {
            let asciiQuery = query.utf8.allSatisfy { $0 < 0x80 }
            let asciiCompatible: Bool
            switch encoding {
            case .utf8, .windowsCP1252, .isoLatin1, .windowsCP1250, .macRoman: asciiCompatible = true
            case .utf16LittleEndian, .utf16BigEndian: asciiCompatible = false
            }
            let eligible = options.wholeWords
                ? asciiCompatible && (options.caseSensitive || asciiQuery)
                : options.caseSensitive || (asciiQuery && asciiCompatible)
            if eligible {
                let folded = !options.caseSensitive
                let needle = byteNeedle
                guard !needle.isEmpty else { return nil }
                let wordBoundary = options.wholeWords ? WordBoundaryEncoding(foundationEncoding, isUTF8: encoding == .utf8) : nil
                return try searchRawBytes(needle, from: startOffset, backwards: backwards,
                                          caseInsensitiveASCII: folded, wordBoundary: wordBoundary,
                                          chunkSize: options.chunkSize, progress: progress)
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
            var selectedRange: NSRange?
            regex.enumerateMatches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)) { match, _, stop in
                guard let match, match.range.length > 0 else { return }
                selectedRange = match.range
                if !backwards { stop.pointee = true }
            }
            guard let matchRange = selectedRange else { return [] }
            let startIndex = String.Index(utf16Offset: matchRange.location, in: text)
            let endIndex = String.Index(utf16Offset: NSMaxRange(matchRange), in: text)
            let prefix = text[..<startIndex]
            let matched = text[startIndex..<endIndex]
            guard let prefixData = prefix.data(using: foundationEncoding), let matchData = matched.data(using: foundationEncoding) else { return [] }
            let matchStart = base + UInt64(prefixData.count)
            let matchEnd = matchStart + UInt64(matchData.count)
            return [InspectorSearchMatch(byteRange: matchStart..<matchEnd)]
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

    private func searchRawBytes(_ needle: [UInt8], from startOffset: UInt64, backwards: Bool,
                                caseInsensitiveASCII: Bool, wordBoundary: WordBoundaryEncoding?, chunkSize: Int,
                                progress: (@Sendable (Double) -> Void)?) throws -> InspectorSearchMatch? {
        guard !needle.isEmpty else { return nil }
        let overlap = needle.count - 1
        let capacity = max(chunkSize, needle.count) + overlap
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 16)
        defer { buffer.deallocate() }
        let bytes = buffer.assumingMemoryBound(to: UInt8.self)
        var lastReportedProgress = 0.0
        var baseOffset: UInt64 = 0
        var skip = [Int](repeating: needle.count, count: 256)
        if needle.count > 1 {
            for index in 0..<(needle.count - 1) { skip[Int(needle[index])] = needle.count - index - 1 }
        }
        let total = max(UInt64(1), fileSize)

        /// Copies `length` file bytes starting at `absolute` from the current window, or preads them when they lie outside it.
        func contextBytes(at absolute: UInt64, length: Int, validCount: Int) throws -> [UInt8] {
            let windowEnd = baseOffset + UInt64(validCount)
            if absolute >= baseOffset, absolute + UInt64(length) <= windowEnd {
                let start = Int(absolute - baseOffset)
                return Array(UnsafeBufferPointer(start: bytes.advanced(by: start), count: length))
            }
            return try [UInt8](unsafeUninitializedCapacity: length) { storage, initialized in
                initialized = try preadIntoBuffer(storage.baseAddress!, count: length, offset: absolute)
            }
        }

        /// Mirrors ICU `[\p{L}\p{M}\p{N}_]` for the scalar ending at (`preceding`) or starting at `absolute`.
        func isWordCharacter(adjacentTo absolute: UInt64, preceding: Bool, validCount: Int,
                             encoding wordBoundary: WordBoundaryEncoding) throws -> Bool {
            let byteOffset = preceding ? absolute - 1 : absolute
            let byte: UInt8
            if byteOffset >= baseOffset, byteOffset < baseOffset + UInt64(validCount) {
                byte = bytes[Int(byteOffset - baseOffset)]
            } else {
                var single: UInt8 = 0
                let read = try withUnsafeMutablePointer(to: &single) { try preadIntoBuffer($0, count: 1, offset: byteOffset) }
                guard read == 1 else { return false }
                byte = single
            }
            if byte < 0x80 { return Self.asciiWordTable[Int(byte)] }
            let scalarBytes: [UInt8]
            if !wordBoundary.isUTF8 {
                scalarBytes = [byte]
            } else if preceding {
                let window = try contextBytes(at: absolute - min(4, absolute), length: Int(min(4, absolute)), validCount: validCount)
                var lead = window.count - 1
                while lead > 0, window.count - lead < 4, window[lead] & 0xc0 == 0x80 { lead -= 1 }
                scalarBytes = Array(window[lead...])
            } else {
                let length = byte >= 0xf0 ? 4 : byte >= 0xe0 ? 3 : byte >= 0xc0 ? 2 : 1
                scalarBytes = try contextBytes(at: absolute, length: Int(min(UInt64(length), fileSize - absolute)), validCount: validCount)
            }
            guard let decoded = String(data: Data(scalarBytes), encoding: wordBoundary.encoding)?.unicodeScalars,
                  let scalar = preceding ? decoded.last : decoded.first else { return false }
            return Self.isUnicodeWordScalar(scalar)
        }

        func accept(_ start: Int, _ validCount: Int) throws -> Bool {
            guard let wordBoundary else { return true }
            let absStart = baseOffset + UInt64(start)
            let absEnd = absStart + UInt64(needle.count)
            if absStart > 0, try isWordCharacter(adjacentTo: absStart, preceding: true, validCount: validCount, encoding: wordBoundary) { return false }
            if absEnd < fileSize, try isWordCharacter(adjacentTo: absEnd, preceding: false, validCount: validCount, encoding: wordBoundary) { return false }
            return true
        }

        func foundRange(_ count: Int, _ eligible: (Int) -> Bool) throws -> InspectorSearchMatch? {
            guard count >= needle.count else { return nil }
            let limit = count - needle.count
            if caseInsensitiveASCII {
                if backwards {
                    for start in stride(from: limit, through: 0, by: -1) where eligible(start) {
                        var i = needle.count - 1
                        while i >= 0 && Self.asciiFoldTable[Int(bytes[start + i])] == needle[i] { i -= 1 }
                        if i < 0, try accept(start, count) { let offset = baseOffset + UInt64(start); return InspectorSearchMatch(byteRange: offset..<(offset + UInt64(needle.count))) }
                    }
                } else {
                    var start = 0
                    while start <= limit {
                        if eligible(start) {
                            let last = Self.asciiFoldTable[Int(bytes[start + needle.count - 1])]
                            if last == needle[needle.count - 1] {
                                var i = needle.count - 2
                                while i >= 0 && Self.asciiFoldTable[Int(bytes[start + i])] == needle[i] { i -= 1 }
                                if i < 0, try accept(start, count) { let offset = baseOffset + UInt64(start); return InspectorSearchMatch(byteRange: offset..<(offset + UInt64(needle.count))) }
                            }
                            start += skip[Int(last)]
                        } else { start += 1 }
                    }
                }
            } else if backwards {
                for start in stride(from: limit, through: 0, by: -1) where eligible(start) {
                    var i = needle.count - 1
                    while i >= 0 && bytes[start + i] == needle[i] { i -= 1 }
                    if i < 0, try accept(start, count) { let offset = baseOffset + UInt64(start); return InspectorSearchMatch(byteRange: offset..<(offset + UInt64(needle.count))) }
                }
            } else {
                var start = 0
                while start <= limit {
                    if eligible(start) {
                        let last = bytes[start + needle.count - 1]
                        if last == needle[needle.count - 1] {
                            var i = needle.count - 2
                            while i >= 0 && bytes[start + i] == needle[i] { i -= 1 }
                            if i < 0, try accept(start, count) { let offset = baseOffset + UInt64(start); return InspectorSearchMatch(byteRange: offset..<(offset + UInt64(needle.count))) }
                        }
                        start += skip[Int(last)]
                    } else { start += 1 }
                }
            }
            return nil
        }

        if backwards {
            var cursor = min(startOffset, fileSize)
            var carryCount = 0
            while cursor > 0 {
                try Task.checkCancellation()
                let begin = cursor > UInt64(chunkSize) ? cursor - UInt64(chunkSize) : 0
                let requested = Int(cursor - begin)
                let count = try preadIntoBuffer(bytes, count: requested, offset: begin)
                guard count > 0 else { break }
                if carryCount > 0 { memmove(bytes.advanced(by: count), bytes.advanced(by: chunkSize), carryCount) }
                baseOffset = begin
                if let result = try foundRange(count + carryCount, { start in UInt64(start) + begin < startOffset }) { progress?(1); return result }
                let newCarryCount = min(overlap, count + carryCount)
                if newCarryCount > 0 { memmove(bytes.advanced(by: chunkSize), bytes, newCarryCount) }
                carryCount = newCarryCount
                cursor = begin
                let fraction = 1 - Double(cursor) / Double(total)
                if let progress, fraction - lastReportedProgress >= 0.01 { progress(fraction); lastReportedProgress = fraction }
            }
        } else {
            var cursor = min(startOffset, fileSize)
            var carryCount = 0
            while cursor < fileSize {
                try Task.checkCancellation()
                if carryCount > 0 { memmove(bytes, bytes.advanced(by: chunkSize), carryCount) }
                let amount = min(chunkSize, Int(min(UInt64(Int.max), fileSize - cursor)))
                let count = try preadIntoBuffer(bytes.advanced(by: carryCount), count: amount, offset: cursor)
                guard count > 0 else { break }
                baseOffset = cursor - UInt64(carryCount)
                if let result = try foundRange(carryCount + count, { baseOffset + UInt64($0) >= startOffset }) { progress?(1); return result }
                let newCarryCount = min(overlap, carryCount + count)
                if newCarryCount > 0 { memmove(bytes.advanced(by: chunkSize), bytes.advanced(by: carryCount + count - newCarryCount), newCarryCount) }
                carryCount = newCarryCount
                cursor += UInt64(count)
                let fraction = min(1, Double(cursor) / Double(total))
                if let progress, fraction - lastReportedProgress >= 0.01 { progress(fraction); lastReportedProgress = fraction }
            }
        }
        progress?(1)
        return nil
    }

    private func preadIntoBuffer(_ buffer: UnsafeMutablePointer<UInt8>, count: Int, offset: UInt64) throws -> Int {
        guard count > 0 else { return 0 }
        let result = Darwin.pread(descriptor, buffer, count, off_t(offset))
        if result < 0 { if errno == EINTR { return try preadIntoBuffer(buffer, count: count, offset: offset) }; throw FileInspectionError.ioFailure(errno) }
        return result
    }

    private struct WordBoundaryEncoding {
        let encoding: String.Encoding
        let isUTF8: Bool
        init(_ encoding: String.Encoding, isUTF8: Bool) { self.encoding = encoding; self.isUTF8 = isUTF8 }
    }

    private static let asciiWordTable: [Bool] = (0...255).map { value in
        (65...90).contains(value) || (97...122).contains(value) || (48...57).contains(value) || value == 95
    }

    /// Exact ICU `[\p{L}\p{M}\p{N}_]` membership via the scalar's general category.
    private static func isUnicodeWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        if scalar == "_" { return true }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .nonspacingMark, .spacingMark, .enclosingMark,
             .decimalNumber, .letterNumber, .otherNumber:
            return true
        default:
            return false
        }
    }

    private static let asciiFoldTable: [UInt8] = (0...255).map { value in
        let byte = UInt8(value)
        return byte >= 65 && byte <= 90 ? byte + 32 : byte
    }

    public func find(_ query: String, from startOffset: UInt64 = 0, backwards: Bool = false,
                     caseSensitive: Bool = false, mode: InspectorSearchMode = .text,
                     encoding: InspectorTextEncoding? = nil, chunkSize: Int = 256 * 1024) throws -> UInt64? {
        try search(query, from: startOffset, backwards: backwards,
                   options: InspectorSearchOptions(mode: mode, encoding: encoding,
                                                  caseSensitive: caseSensitive, chunkSize: chunkSize))?.byteRange.lowerBound
    }

    public func offset(forLine line: UInt64, chunkSize: Int = 256 * 1024,
                       encoding: InspectorTextEncoding? = nil) throws -> UInt64 {
        guard line > 1 else { return 0 }
        let utf16 = encoding == .utf16LittleEndian || encoding == .utf16BigEndian
        let capacity = utf16 ? max(2, chunkSize / 2 * 2) : max(1, chunkSize)
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        defer { buffer.deallocate() }
        var offset: UInt64 = 0
        var current: UInt64 = 1
        while offset < fileSize {
            try Task.checkCancellation()
            let amount = min(capacity, Int(min(UInt64(Int.max), fileSize - offset)))
            let count = try preadIntoBuffer(buffer, count: amount, offset: offset)
            if count <= 0 { break }
            if utf16 {
                let wholeBytes = count / 2 * 2
                guard wholeBytes > 0 else { break }
                let low = encoding == .utf16LittleEndian ? 0 : 1
                for index in stride(from: 0, to: wholeBytes, by: 2)
                    where buffer[index + low] == 0x0a && buffer[index + 1 - low] == 0 {
                    current += 1
                    if current == line { return offset + UInt64(index + 2) }
                }
                offset += UInt64(wholeBytes)
                continue
            }
            var scan = UnsafeMutableRawPointer(buffer)
            let end = UnsafeMutableRawPointer(buffer.advanced(by: count))
            while scan < end, let hit = Darwin.memchr(scan, 0x0a, end - scan) {
                current += 1
                if current == line { return offset + UInt64(hit - UnsafeMutableRawPointer(buffer)) + 1 }
                scan = hit + 1
            }
            offset += UInt64(count)
        }
        return fileSize
    }

    /// Without a BOM, require repeated, consistently aligned zero high bytes.
    /// A single embedded NUL or a run of zeros is not evidence of UTF-16.
    public static func utf16Encoding(in data: Data) -> InspectorTextEncoding? {
        if data.starts(with: [0xff, 0xfe]) { return .utf16LittleEndian }
        if data.starts(with: [0xfe, 0xff]) { return .utf16BigEndian }
        let sample = data.prefix(128)
        guard sample.count >= 4, sample.count.isMultiple(of: 2) else { return nil }
        var even = 0, odd = 0
        for (index, byte) in sample.enumerated() where byte == 0 {
            if index.isMultiple(of: 2) { even += 1 } else { odd += 1 }
        }
        // Allow an occasional zero low byte in a non-ASCII character such as Ā.
        let minimum = max(2, sample.count / 4 + 1)
        if even >= minimum && even >= 3 * odd { return .utf16BigEndian }
        if odd >= minimum && odd >= 3 * even { return .utf16LittleEndian }
        // A surrogate pair contributes no zero high bytes, and may add zeros
        // on the opposite side. Apply the same test to the remaining units so
        // short assignments such as "A=😀" don't depend on a trailing newline.
        guard max(even, odd) >= 2 else { return nil }
        let bytes = Array(sample)
        func matches(high: Int) -> Bool {
            var aligned = 0, opposite = 0, units = 0
            var i = 0
            while i < bytes.count {
                if i + 3 < bytes.count, (0xd8...0xdb).contains(bytes[i + high]),
                   (0xdc...0xdf).contains(bytes[i + high + 2]) {
                    i += 4
                    continue
                }
                if bytes[i + high] == 0 { aligned += 1 }
                if bytes[i + 1 - high] == 0 { opposite += 1 }
                units += 1
                i += 2
            }
            return aligned >= max(2, units / 2 + 1) && aligned >= 3 * opposite
        }
        let big = even >= 2 && matches(high: 0)
        let little = odd >= 2 && matches(high: 1)
        if big != little { return big ? .utf16BigEndian : .utf16LittleEndian }
        return nil
    }

    public static func decode(_ data: Data, encoding: InspectorTextEncoding? = nil,
                              atFileStart: Bool = true) -> (text: String, encoding: InspectorTextEncoding) {
        let detected: InspectorTextEncoding
        if let encoding { detected = encoding }
        else if data.starts(with: [0xef, 0xbb, 0xbf]) { detected = .utf8 }
        else if let utf16 = utf16Encoding(in: data) { detected = utf16 }
        else if String(data: data, encoding: .utf8) != nil { detected = .utf8 }
        else { detected = .windowsCP1252 }
        // Foundation can drop a leading U+FEFF even with an explicit byte
        // order. Only the very first marker in the file is a BOM.
        let mark = TextDocumentFormat.byteOrderMark(for: detected)
        var payload = data[...]
        var markers = 0
        if !mark.isEmpty {
            while payload.starts(with: mark) {
                markers += 1
                payload = payload.dropFirst(mark.count)
            }
        }
        let text = String(data: payload, encoding: detected.foundationEncoding) ?? String(decoding: payload, as: UTF8.self)
        let retained = atFileStart ? max(0, markers - 1) : markers
        return (retained == 0 ? text : String(repeating: "\u{feff}", count: retained) + text, detected)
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
