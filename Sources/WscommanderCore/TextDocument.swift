import Darwin
import Foundation

/// The line-break sequence a text document uses on disk. Editing always uses LF internally.
public enum TextLineEnding: String, CaseIterable, Codable, Sendable {
    case lf
    case crlf
    case cr

    public var sequence: String {
        switch self {
        case .lf: "\n"
        case .crlf: "\r\n"
        case .cr: "\r"
        }
    }

    /// The most frequent line ending in `text`; LF when the text has no line breaks.
    /// Ties prefer LF, then CRLF, then CR.
    public static func detect(in text: String) -> TextLineEnding {
        var lf = 0, crlf = 0, cr = 0
        var previousWasCR = false
        for unit in text.utf16 {
            if unit == 0x0A {
                if previousWasCR { cr -= 1; crlf += 1 } else { lf += 1 }
                previousWasCR = false
            } else {
                previousWasCR = unit == 0x0D
                if previousWasCR { cr += 1 }
            }
        }
        if lf >= crlf && lf >= cr { return .lf }
        return crlf >= cr ? .crlf : .cr
    }

    /// Converts CRLF and lone CR line breaks to LF.
    public static func normalize(_ text: String) -> String {
        guard text.utf16.contains(0x0D) else { return text }
        return text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }
}

/// How a text document's characters are stored on disk.
public struct TextDocumentFormat: Equatable, Sendable {
    public var encoding: InspectorTextEncoding
    public var includesByteOrderMark: Bool
    public var lineEnding: TextLineEnding

    public init(encoding: InspectorTextEncoding, includesByteOrderMark: Bool, lineEnding: TextLineEnding) {
        self.encoding = encoding
        self.includesByteOrderMark = includesByteOrderMark && Self.supportsByteOrderMark(encoding)
        self.lineEnding = lineEnding
    }

    /// The format for a newly created file: UTF-8 without a byte-order mark, LF line endings.
    public static let newFile = TextDocumentFormat(encoding: .utf8, includesByteOrderMark: false, lineEnding: .lf)

    public static func supportsByteOrderMark(_ encoding: InspectorTextEncoding) -> Bool {
        switch encoding {
        case .utf8, .utf16LittleEndian, .utf16BigEndian: true
        default: false
        }
    }

    public static func byteOrderMark(for encoding: InspectorTextEncoding) -> [UInt8] {
        switch encoding {
        case .utf8: [0xEF, 0xBB, 0xBF]
        case .utf16LittleEndian: [0xFF, 0xFE]
        case .utf16BigEndian: [0xFE, 0xFF]
        default: []
        }
    }

    /// The format after converting to `encoding`. A UTF-16 target gets a byte-order mark unless the
    /// document was already UTF-16; UTF-8 keeps an existing mark; legacy encodings never have one.
    public func converting(to encoding: InspectorTextEncoding) -> TextDocumentFormat {
        let isUTF16: (InspectorTextEncoding) -> Bool = { $0 == .utf16LittleEndian || $0 == .utf16BigEndian }
        let byteOrderMark: Bool
        if isUTF16(encoding) { byteOrderMark = isUTF16(self.encoding) ? includesByteOrderMark : true }
        else if encoding == .utf8 { byteOrderMark = self.encoding == .utf8 && includesByteOrderMark }
        else { byteOrderMark = false }
        return TextDocumentFormat(encoding: encoding, includesByteOrderMark: byteOrderMark, lineEnding: lineEnding)
    }
}

/// Text decoded for editing: LF-normalized characters plus the on-disk format needed to write them back.
public struct DecodedTextDocument: Equatable, Sendable {
    public let text: String
    public let format: TextDocumentFormat

    public init(text: String, format: TextDocumentFormat) {
        self.text = text
        self.format = format
    }
}

public enum TextDocumentError: Error, Equatable, LocalizedError, Sendable {
    case notRegularFile
    case tooLarge(size: UInt64, limit: UInt64)
    case binaryContent
    case undecodable(InspectorTextEncoding)
    case unrepresentable(InspectorTextEncoding)
    case readOnly
    case ioFailure(Int32)

    public var errorDescription: String? {
        switch self {
        case .notRegularFile:
            return String(localized: "Only regular files can be edited.", bundle: .main, comment: "Text editor error for a directory or special file.")
        case .tooLarge(let size, let limit):
            let sizeText = ByteCountFormatter.string(fromByteCount: Int64(clamping: size), countStyle: .file)
            let limitText = ByteCountFormatter.string(fromByteCount: Int64(clamping: limit), countStyle: .file)
            return String(localized: "The file is \(sizeText); the built-in editor opens files up to \(limitText).", bundle: .main, comment: "Text editor error when a file exceeds the size limit. The first value is the file size and the second the limit.")
        case .binaryContent:
            return String(localized: "The file contains NUL bytes, so it looks like binary data rather than text.", bundle: .main, comment: "Text editor error for a binary file.")
        case .undecodable(let encoding):
            return String(localized: "The file is not valid \(encoding.displayName) text.", bundle: .main, comment: "Text editor error when bytes cannot be decoded with the chosen encoding.")
        case .unrepresentable(let encoding):
            return String(localized: "Some characters cannot be represented in \(encoding.displayName). Choose another encoding.", bundle: .main, comment: "Text editor error when the text cannot be saved in the chosen encoding.")
        case .readOnly:
            return String(localized: "The file is read-only.", bundle: .main, comment: "Text editor error when saving over a file without write permission.")
        case .ioFailure(let code):
            return String(cString: strerror(code))
        }
    }
}

public enum TextDocumentCodec {
    /// Files larger than this are not opened in the built-in editor.
    public static let maximumEditableFileSize: UInt64 = 32 * 1024 * 1024

    /// Decodes file bytes for editing. Without `encoding`, the Lister's detection
    /// (`PagedFileReader.decode`) chooses one. Decoding must be lossless: bytes that do not
    /// round-trip through the encoding are rejected rather than silently replaced.
    public static func decode(_ data: Data, encoding: InspectorTextEncoding? = nil) throws -> DecodedTextDocument {
        let (text, detected) = PagedFileReader.decode(data, encoding: encoding)
        let byteOrderMark = TextDocumentFormat.byteOrderMark(for: detected)
        let hasByteOrderMark = !byteOrderMark.isEmpty && data.starts(with: byteOrderMark)
        let payload = data.dropFirst(hasByteOrderMark ? byteOrderMark.count : 0)
        guard text.data(using: detected.foundationEncoding, allowLossyConversion: false) == payload else {
            if encoding == nil && payload.contains(0) { throw TextDocumentError.binaryContent }
            throw TextDocumentError.undecodable(detected)
        }
        guard !text.utf16.contains(0) else { throw TextDocumentError.binaryContent }
        let format = TextDocumentFormat(encoding: detected, includesByteOrderMark: hasByteOrderMark,
                                        lineEnding: TextLineEnding.detect(in: text))
        return DecodedTextDocument(text: TextLineEnding.normalize(text), format: format)
    }

    /// Encodes editor text for disk, converting every line break to the format's line ending.
    public static func encode(_ text: String, format: TextDocumentFormat) throws -> Data {
        var output = TextLineEnding.normalize(text)
        if format.lineEnding != .lf { output = output.replacingOccurrences(of: "\n", with: format.lineEnding.sequence) }
        guard let body = output.data(using: format.encoding.foundationEncoding, allowLossyConversion: false) else {
            throw TextDocumentError.unrepresentable(format.encoding)
        }
        var data = Data(format.includesByteOrderMark ? TextDocumentFormat.byteOrderMark(for: format.encoding) : [])
        data.append(body)
        return data
    }
}

/// Identity and modification state of a file, used to notice changes made by other applications.
public struct TextFileSnapshot: Equatable, Sendable {
    public let device: UInt64
    public let inode: UInt64
    public let size: UInt64
    public let modificationSeconds: Int
    public let modificationNanoseconds: Int

    init(_ info: stat) {
        device = UInt64(bitPattern: Int64(info.st_dev))
        inode = UInt64(info.st_ino)
        size = UInt64(max(0, info.st_size))
        modificationSeconds = info.st_mtimespec.tv_sec
        modificationNanoseconds = info.st_mtimespec.tv_nsec
    }

    /// The current state of the file at `url`, following symbolic links; nil when it does not exist.
    public static func current(at url: URL) -> TextFileSnapshot? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return TextFileSnapshot(info)
    }
}

public struct LoadedTextDocument: Sendable {
    public let url: URL
    public let document: DecodedTextDocument
    public let snapshot: TextFileSnapshot
}

public enum TextDocumentFile {
    /// Reads and decodes a regular file, enforcing the editor size limit before reading.
    public static func load(from url: URL, encoding: InspectorTextEncoding? = nil,
                            sizeLimit: UInt64 = TextDocumentCodec.maximumEditableFileSize) throws -> LoadedTextDocument {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { throw TextDocumentError.ioFailure(errno) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw TextDocumentError.ioFailure(errno) }
        guard (info.st_mode & S_IFMT) == S_IFREG else { throw TextDocumentError.notRegularFile }
        let size = UInt64(max(0, info.st_size))
        guard size <= sizeLimit else { throw TextDocumentError.tooLarge(size: size, limit: sizeLimit) }
        let data: Data
        do { data = try handle.readToEnd() ?? Data() }
        catch { throw TextDocumentError.ioFailure(EIO) }
        return LoadedTextDocument(url: url, document: try TextDocumentCodec.decode(data, encoding: encoding),
                                  snapshot: TextFileSnapshot(info))
    }

    /// Replaces the file at `url` with `data`. Existing files are written to a sibling temporary file
    /// that receives the original permissions, ACL and extended attributes before an atomic rename.
    /// Files with several hard links, or in directories where a temporary file cannot be created, are
    /// rewritten in place instead. Read-only files are refused.
    @discardableResult
    public static func write(_ data: Data, to url: URL, discardingTextEncodingAttribute: Bool = false) throws -> TextFileSnapshot {
        let path = url.path
        var original = stat()
        let exists = stat(path, &original) == 0
        if exists {
            guard (original.st_mode & S_IFMT) == S_IFREG else { throw TextDocumentError.notRegularFile }
            guard access(path, W_OK) == 0 else { throw TextDocumentError.readOnly }
            if original.st_nlink > 1 { return try writeInPlace(data, to: url, discardingTextEncodingAttribute: discardingTextEncodingAttribute) }
        }
        let temporaryPath = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).wscommander-\(UUID().uuidString.prefix(8))").path
        let descriptor = open(temporaryPath, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o666)
        guard descriptor >= 0 else {
            let code = errno
            if exists && [EACCES, EPERM, EROFS].contains(code) {
                return try writeInPlace(data, to: url, discardingTextEncodingAttribute: discardingTextEncodingAttribute)
            }
            throw TextDocumentError.ioFailure(code)
        }
        var installed = false
        defer { if !installed { unlink(temporaryPath) } }
        do {
            try writeAll(data, to: descriptor)
            if exists {
                _ = fchmod(descriptor, original.st_mode & 0o7777)
                let source = open(path, O_RDONLY | O_CLOEXEC)
                if source >= 0 {
                    _ = fcopyfile(source, descriptor, nil, copyfile_flags_t(COPYFILE_SECURITY | COPYFILE_XATTR))
                    close(source)
                }
                if discardingTextEncodingAttribute { _ = fremovexattr(descriptor, "com.apple.TextEncoding", 0) }
            }
            guard fsync(descriptor) == 0 else { throw TextDocumentError.ioFailure(errno) }
        } catch {
            close(descriptor)
            throw error
        }
        guard close(descriptor) == 0 else { throw TextDocumentError.ioFailure(errno) }
        guard rename(temporaryPath, path) == 0 else { throw TextDocumentError.ioFailure(errno) }
        installed = true
        guard let snapshot = TextFileSnapshot.current(at: url) else { throw TextDocumentError.ioFailure(ENOENT) }
        return snapshot
    }

    private static func writeInPlace(_ data: Data, to url: URL, discardingTextEncodingAttribute: Bool) throws -> TextFileSnapshot {
        let descriptor = open(url.path, O_WRONLY | O_TRUNC | O_CLOEXEC)
        guard descriptor >= 0 else { throw TextDocumentError.ioFailure(errno) }
        do {
            try writeAll(data, to: descriptor)
            if discardingTextEncodingAttribute { _ = fremovexattr(descriptor, "com.apple.TextEncoding", 0) }
            guard fsync(descriptor) == 0 else { throw TextDocumentError.ioFailure(errno) }
        } catch {
            close(descriptor)
            throw error
        }
        guard close(descriptor) == 0 else { throw TextDocumentError.ioFailure(errno) }
        guard let snapshot = TextFileSnapshot.current(at: url) else { throw TextDocumentError.ioFailure(ENOENT) }
        return snapshot
    }

    private static func writeAll(_ data: Data, to descriptor: Int32) throws {
        try data.withUnsafeBytes { buffer in
            guard var pointer = buffer.baseAddress else { return }
            var remaining = buffer.count
            while remaining > 0 {
                let written = Darwin.write(descriptor, pointer, remaining)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw TextDocumentError.ioFailure(errno)
                }
                remaining -= written
                pointer = pointer.advanced(by: written)
            }
        }
    }
}

/// Line/column arithmetic over LF-separated editor text, using UTF-16 offsets as NSTextView does.
public enum TextLinePosition {
    public struct Position: Equatable, Sendable {
        public let line: Int
        public let column: Int
        public let location: Int
        public let lineStart: Int
    }

    /// The 1-based line and column at UTF-16 `location`. Pass a previous position for the same text
    /// to count forward from it instead of from the start.
    public static func position(at location: Int, in text: NSString, startingFrom hint: Position? = nil) -> Position {
        let target = min(max(0, location), text.length)
        var line = 1
        var lineStart = 0
        var scanFrom = 0
        if let hint, hint.location <= target, hint.location <= text.length {
            line = hint.line
            lineStart = hint.lineStart
            scanFrom = hint.location
        }
        forEachNewline(in: text, range: NSRange(location: scanFrom, length: target - scanFrom)) { index in
            line += 1
            lineStart = index + 1
        }
        let column = text.substring(with: NSRange(location: lineStart, length: target - lineStart)).count + 1
        return Position(line: line, column: column, location: target, lineStart: lineStart)
    }

    /// The UTF-16 offset where 1-based `line` starts, or nil when the text has fewer lines.
    public static func location(ofLine line: Int, in text: NSString) -> Int? {
        guard line >= 1 else { return nil }
        if line == 1 { return 0 }
        var current = 1
        var result: Int?
        scanNewlines(in: text, range: NSRange(location: 0, length: text.length)) { index in
            current += 1
            if current == line { result = index + 1; return false }
            return true
        }
        return result
    }

    private static func forEachNewline(in text: NSString, range: NSRange, _ body: (Int) -> Void) {
        scanNewlines(in: text, range: range) { index in body(index); return true }
    }

    private static func scanNewlines(in text: NSString, range: NSRange, _ body: (Int) -> Bool) {
        let chunk = 64 * 1024
        var buffer = [unichar](repeating: 0, count: chunk)
        var offset = range.location
        let end = range.location + range.length
        while offset < end {
            let count = min(chunk, end - offset)
            text.getCharacters(&buffer, range: NSRange(location: offset, length: count))
            for index in 0..<count where buffer[index] == 0x0A {
                if !body(offset + index) { return }
            }
            offset += count
        }
    }
}
