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
    public static func detect(in text: String) -> TextLineEnding { analyze(text).dominant }

    /// The most frequent line ending (as `detect`) and whether `text` uses more than one kind.
    public static func analyze(_ text: String) -> (dominant: TextLineEnding, isMixed: Bool) {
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
        let isMixed = [lf, crlf, cr].filter { $0 > 0 }.count > 1
        if lf >= crlf && lf >= cr { return (.lf, isMixed) }
        return (crlf >= cr ? .crlf : .cr, isMixed)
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
    /// The file used more than one line-ending kind. Encoding writes every line break as
    /// `format.lineEnding`, so the editor must confirm that normalization before saving.
    public let hasMixedLineEndings: Bool

    public init(text: String, format: TextDocumentFormat, hasMixedLineEndings: Bool = false) {
        self.text = text
        self.format = format
        self.hasMixedLineEndings = hasMixedLineEndings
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
    /// Permissions, ACL, extended attributes, ownership or dates could not be carried over, so the
    /// file was left unchanged.
    case metadataNotPreserved(Int32)
    /// Rewriting in place failed and the original contents could not be written back; a copy of
    /// them was kept at `backupPath`.
    case restoreFailed(Int32, backupPath: String)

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
        case .metadataNotPreserved(let code):
            let reason = String(cString: strerror(code))
            return String(localized: "The file was left unchanged because its permissions, access control list, extended attributes, or dates could not be preserved (\(reason)).", bundle: .main, comment: "Text editor error when saving would lose file metadata. The value is the system error description.")
        case .restoreFailed(let code, let backupPath):
            let reason = String(cString: strerror(code))
            return String(localized: "The file could not be saved (\(reason)) and its original contents could not be written back. A copy of the original is at “\(backupPath)”.", bundle: .main, comment: "Text editor error when an in-place save and its rollback both fail. The first value is the system error description, the second a file path.")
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
        let lineEndings = TextLineEnding.analyze(text)
        let format = TextDocumentFormat(encoding: detected, includesByteOrderMark: hasByteOrderMark,
                                        lineEnding: lineEndings.dominant)
        return DecodedTextDocument(text: TextLineEnding.normalize(text), format: format,
                                   hasMixedLineEndings: lineEndings.isMixed)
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

/// Which on-disk version an editor last read or wrote, kept apart from the newest external change
/// the user has already been told about. Choosing to keep editing acknowledges a change without
/// loading it, so saving must still confirm before replacing that version.
public struct TextFileChangeTracker: Equatable, Sendable {
    public private(set) var loaded: TextFileSnapshot?
    private var acknowledged: TextFileSnapshot?

    public init(loaded: TextFileSnapshot?) {
        self.loaded = loaded
        acknowledged = loaded
    }

    /// Records the version just read from or written to disk.
    public mutating func didLoadOrSave(_ snapshot: TextFileSnapshot?) {
        loaded = snapshot
        acknowledged = snapshot
    }

    /// Records that the user saw `current` (a change, or nil for a removed file) and kept editing.
    public mutating func acknowledge(_ current: TextFileSnapshot?) { acknowledged = current }

    /// Whether `current` differs from every version the user has loaded, saved or acknowledged.
    public func shouldNotify(_ current: TextFileSnapshot?) -> Bool { current != acknowledged }

    /// Whether saving would replace an existing version this editor never loaded or saved.
    public func requiresOverwriteConfirmation(_ current: TextFileSnapshot?) -> Bool {
        guard let current, let loaded else { return false }
        return current != loaded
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

    /// Points in `write` where Core tests inject a system-call failure.
    enum WriteStep: Equatable {
        case temporaryWrite, metadataSource, metadata, permissions, creationDate, modificationDate, temporarySync, rename
        case backup, reserve, inPlaceWrite, truncate, inPlaceSync, restore, restoreTimes
    }

    /// Test hook: an errno returned for a step fails that system call instead of performing it.
    static var injectedFailure: ((WriteStep) -> Int32?)?

    /// In-place saves keep their backups here, so backups left by a crashed save can be found and removed.
    public static let backupDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("Wscommander Editor Backups", isDirectory: true)

    /// Removes backups in `directory` last modified more than `age` seconds before `now` and returns how
    /// many were removed. A save in progress keeps its backup for seconds, so older ones were left
    /// behind by a save that was interrupted.
    @discardableResult
    public static func removeStaleBackups(in directory: URL = backupDirectory, olderThan age: TimeInterval = 24 * 60 * 60,
                                          now: Date = Date()) -> Int {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: directory.path) else { return 0 }
        var removed = 0
        for name in names {
            let url = directory.appendingPathComponent(name)
            guard let modified = (try? manager.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date,
                  now.timeIntervalSince(modified) > age,
                  unlink(url.path) == 0 else { continue }
            removed += 1
        }
        return removed
    }

    /// Data is written in pieces of at most this size.
    static let writeChunkSize = 1 << 20

    /// Replaces the file at `url` with `data`, leaving the original untouched when anything fails.
    ///
    /// Existing files are written to a sibling temporary file that receives the original permissions,
    /// ACL, extended attributes (including Finder tags and info), file flags, ownership and creation
    /// date before an atomic rename; the replacement is aborted when that metadata cannot be read or
    /// applied. The atomic rename gives the file a new inode. Files with several hard links, files in
    /// directories where a temporary file cannot be created, and files whose metadata this volume or
    /// user cannot carry over are rewritten in place, keeping their inode: the original bytes are
    /// copied to a backup first and written back if the rewrite fails. Read-only files are refused.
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
        // Bounded like backup names, so any valid file name leaves room for the staging name.
        let temporaryPath = url.deletingLastPathComponent()
            .appendingPathComponent(".wscommander-\(UUID().uuidString) \(boundedStem(of: url.lastPathComponent))").path
        let descriptor = open(temporaryPath, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o666)
        guard descriptor >= 0 else {
            let code = errno
            if exists && [EACCES, EPERM, EROFS].contains(code) {
                return try writeInPlace(data, to: url, discardingTextEncodingAttribute: discardingTextEncodingAttribute)
            }
            throw TextDocumentError.ioFailure(code)
        }
        var temporaryExists = true
        defer { if temporaryExists { unlink(temporaryPath) } }
        let preserved: Bool
        do {
            try writeAll(data, to: descriptor, step: .temporaryWrite)
            preserved = try !exists || copyMetadata(from: path, original: original, to: descriptor)
            if preserved {
                if discardingTextEncodingAttribute { _ = fremovexattr(descriptor, "com.apple.TextEncoding", 0) }
                guard perform(.temporarySync, { fsync(descriptor) }) == 0 else { throw TextDocumentError.ioFailure(errno) }
            }
        } catch {
            close(descriptor)
            throw error
        }
        guard close(descriptor) == 0 else { throw TextDocumentError.ioFailure(errno) }
        guard preserved else {
            unlink(temporaryPath)
            temporaryExists = false
            return try writeInPlace(data, to: url, discardingTextEncodingAttribute: discardingTextEncodingAttribute)
        }
        guard perform(.rename, { rename(temporaryPath, path) }) == 0 else { throw TextDocumentError.ioFailure(errno) }
        temporaryExists = false
        guard let snapshot = TextFileSnapshot.current(at: url) else { throw TextDocumentError.ioFailure(ENOENT) }
        return snapshot
    }

    /// Gives the temporary file the original's metadata and a current modification time. Returns false
    /// when this volume or user cannot carry the metadata over, so the caller rewrites in place instead;
    /// throws when it could not be read or applied.
    private static func copyMetadata(from path: String, original: stat, to descriptor: Int32) throws -> Bool {
        let source = perform(.metadataSource) { open(path, O_RDONLY | O_CLOEXEC) }
        guard source >= 0 else { throw TextDocumentError.metadataNotPreserved(errno) }
        defer { close(source) }
        // COPYFILE_STAT carries the mode, file flags, ownership (when permitted) and times;
        // COPYFILE_XATTR carries Finder info, tags and every other extended attribute.
        guard perform(.metadata, { fcopyfile(source, descriptor, nil, copyfile_flags_t(COPYFILE_SECURITY | COPYFILE_XATTR)) }) == 0 else {
            let code = errno
            if isUnsupported(code) { return false }
            throw TextDocumentError.metadataNotPreserved(code)
        }
        var copied = stat()
        guard fstat(descriptor, &copied) == 0 else { throw TextDocumentError.metadataNotPreserved(errno) }
        if copied.st_uid != original.st_uid || copied.st_gid != original.st_gid {
            // Only the owner (or root) can give the replacement the original ownership.
            guard fchown(descriptor, original.st_uid, original.st_gid) == 0 else { return false }
        }
        guard perform(.permissions, { fchmod(descriptor, original.st_mode & 0o7777) }) == 0 else {
            throw TextDocumentError.metadataNotPreserved(errno)
        }
        var attributes = attrlist()
        attributes.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
        var created = original.st_birthtimespec
        guard perform(.creationDate, { fsetattrlist(descriptor, &attributes, &created, MemoryLayout<timespec>.size, 0) }) == 0 else {
            let code = errno
            if isUnsupported(code) { return false }
            throw TextDocumentError.metadataNotPreserved(code)
        }
        // fcopyfile copied the original's modification time; the saved file is a new version.
        var times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)), timespec(tv_sec: 0, tv_nsec: Int(UTIME_NOW))]
        guard perform(.modificationDate, { futimens(descriptor, &times) }) == 0 else {
            throw TextDocumentError.metadataNotPreserved(errno)
        }
        return true
    }

    private static func isUnsupported(_ code: Int32) -> Bool { code == ENOTSUP || code == EOPNOTSUPP }

    /// Rewrites the file through its existing inode, keeping every hard link, its identity and its
    /// metadata. The original bytes are first copied to a backup in `backupDirectory`; growth is
    /// reserved before writing, and the file is only shortened after the new bytes are written. When
    /// any step fails, the original bytes, length and times are written back and the backup removed;
    /// if any of that also fails, the backup is kept and its path reported.
    private static func writeInPlace(_ data: Data, to url: URL, discardingTextEncodingAttribute: Bool) throws -> TextFileSnapshot {
        let descriptor = open(url.path, O_RDWR | O_CLOEXEC)
        guard descriptor >= 0 else { throw TextDocumentError.ioFailure(errno) }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw TextDocumentError.ioFailure(errno) }
        let original = try readAll(from: descriptor)
        let backupPath = try writeBackup(original, named: url.lastPathComponent)
        if data.count > original.count {
            do { try reserve(data.count - original.count, for: descriptor) }
            catch { unlink(backupPath); throw error }
        }
        do {
            try writeAll(data, to: descriptor, step: .inPlaceWrite)
            guard perform(.truncate, { ftruncate(descriptor, off_t(data.count)) }) == 0,
                  perform(.inPlaceSync, { fsync(descriptor) }) == 0 else { throw TextDocumentError.ioFailure(errno) }
        } catch {
            let code: Int32
            if case TextDocumentError.ioFailure(let failure) = error { code = failure } else { code = EIO }
            guard restore(original, times: info, to: descriptor) else {
                throw TextDocumentError.restoreFailed(code, backupPath: backupPath)
            }
            unlink(backupPath)
            throw error
        }
        unlink(backupPath)
        if discardingTextEncodingAttribute { _ = fremovexattr(descriptor, "com.apple.TextEncoding", 0) }
        guard let snapshot = TextFileSnapshot.current(at: url) else { throw TextDocumentError.ioFailure(ENOENT) }
        return snapshot
    }

    private static func readAll(from descriptor: Int32) throws -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = pread(descriptor, &buffer, buffer.count, off_t(data.count))
            if count < 0 {
                if errno == EINTR { continue }
                throw TextDocumentError.ioFailure(errno)
            }
            if count == 0 { return data }
            data.append(contentsOf: buffer[0..<count])
        }
    }

    /// The leading characters of `name` that fit in 64 UTF-8 bytes, for naming backup and staging files.
    private static func boundedStem(of name: String) -> String {
        var stem = ""
        for character in name {
            guard stem.utf8.count + character.utf8.count <= 64 else { break }
            stem.append(character)
        }
        return stem
    }

    /// Writes and flushes a private copy of `data`; nothing has been changed when this fails. The
    /// backup is named by a UUID and at most 64 UTF-8 bytes of `name`, so any valid name fits.
    private static func writeBackup(_ data: Data, named name: String) throws -> String {
        let directory = backupDirectory.path
        guard mkdir(directory, 0o700) == 0 || errno == EEXIST else { throw TextDocumentError.ioFailure(errno) }
        let path = backupDirectory.appendingPathComponent("\(UUID().uuidString) \(boundedStem(of: name))").path
        let descriptor = perform(.backup) { open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600) }
        guard descriptor >= 0 else { throw TextDocumentError.ioFailure(errno) }
        do {
            try writeAll(data, to: descriptor, step: .backup)
            guard perform(.backup, { fsync(descriptor) }) == 0 else { throw TextDocumentError.ioFailure(errno) }
        } catch {
            close(descriptor)
            unlink(path)
            throw error
        }
        guard close(descriptor) == 0 else {
            let code = errno
            unlink(path)
            throw TextDocumentError.ioFailure(code)
        }
        return path
    }

    /// Reserves space for growing the file so the rewrite cannot run out of space midway. Volumes
    /// without preallocation support are written without a reservation.
    private static func reserve(_ count: Int, for descriptor: Int32) throws {
        var store = fstore_t(fst_flags: UInt32(F_ALLOCATEALL), fst_posmode: F_PEOFPOSMODE, fst_offset: 0,
                             fst_length: off_t(count), fst_bytesalloc: 0)
        guard perform(.reserve, { fcntl(descriptor, F_PREALLOCATE, &store) }) == 0 else {
            let code = errno
            if isUnsupported(code) || code == EINVAL { return }
            throw TextDocumentError.ioFailure(code)
        }
    }

    /// Writes the original bytes, length and times back after a failed in-place rewrite.
    private static func restore(_ original: Data, times info: stat, to descriptor: Int32) -> Bool {
        do { try writeAll(original, to: descriptor, step: .restore) } catch { return false }
        guard perform(.restore, { ftruncate(descriptor, off_t(original.count)) }) == 0,
              perform(.restore, { fsync(descriptor) }) == 0 else { return false }
        var times = [info.st_atimespec, info.st_mtimespec]
        return perform(.restoreTimes, { futimens(descriptor, &times) }) == 0
    }

    private static func perform(_ step: WriteStep, _ call: () -> Int32) -> Int32 {
        if let code = injectedFailure?(step) {
            errno = code
            return -1
        }
        return call()
    }

    /// Writes all of `data` from offset 0.
    private static func writeAll(_ data: Data, to descriptor: Int32, step: WriteStep) throws {
        try data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let length = min(writeChunkSize, buffer.count - offset)
                var written = -1
                if let code = injectedFailure?(step) { errno = code }
                else { written = pwrite(descriptor, base.advanced(by: offset), length, off_t(offset)) }
                if written < 0 {
                    if errno == EINTR { continue }
                    throw TextDocumentError.ioFailure(errno)
                }
                offset += written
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
