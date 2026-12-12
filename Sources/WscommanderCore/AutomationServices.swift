import Darwin
import Foundation

/// Read-only local file work behind the automation API. Nothing here touches the main actor.
public enum AutomationFileService {
    private static func permissionString(_ mode: mode_t) -> String {
        let bits: [(mode_t, Character)] = [
            (S_IRUSR, "r"), (S_IWUSR, "w"), (S_IXUSR, "x"), (S_IRGRP, "r"), (S_IWGRP, "w"), (S_IXGRP, "x"),
            (S_IROTH, "r"), (S_IWOTH, "w"), (S_IXOTH, "x")
        ]
        return String(bits.map { mode & $0.0 != 0 ? $0.1 : "-" })
    }

    private static func date(_ time: timespec) -> JSONValue {
        .date(Date(timeIntervalSince1970: TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1_000_000_000))
    }

    /// Metadata of a local entry, read with `lstat` (a symbolic link is described, not followed).
    public static func info(path: String) throws -> JSONValue {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            throw errno == ENOENT
                ? AutomationError(.notFound, "No such file or directory: \(path)")
                : AutomationError(.ioError, "\(path): \(String(cString: strerror(errno)))")
        }
        let format = info.st_mode & S_IFMT
        let kind: PaneEntryKind = format == S_IFLNK ? .symbolicLink : (format == S_IFDIR ? .directory : .file)
        let name = (path as NSString).lastPathComponent
        let target = kind == .symbolicLink ? try? FileManager.default.destinationOfSymbolicLink(atPath: path) : nil
        return .compact([
            "name": .string(name.isEmpty ? "/" : name),
            "kind": .string(kind.rawValue),
            "size": kind == .directory ? nil : .int(Int64(info.st_size)),
            "modified": date(info.st_mtimespec),
            "created": date(info.st_birthtimespec),
            "accessed": date(info.st_atimespec),
            "permissions": .string(permissionString(info.st_mode)),
            "mode": .string(String(info.st_mode & 0o7777, radix: 8)),
            "owner": getpwuid(info.st_uid).map { .string(String(cString: $0.pointee.pw_name)) } ?? .string(String(info.st_uid)),
            "group": getgrgid(info.st_gid).map { .string(String(cString: $0.pointee.gr_name)) } ?? .string(String(info.st_gid)),
            "hidden": .bool(name.hasPrefix(".") || info.st_flags & UInt32(UF_HIDDEN) != 0),
            "symlinkTarget": target.map(JSONValue.string),
            "path": ["type": "local", "path": .string(path)]
        ])
    }

    /// The number of leading bytes that end on a complete UTF-8 sequence.
    static func completeUTF8Prefix(_ data: Data) -> Int {
        let bytes = [UInt8](data.suffix(4))
        for back in 1...max(1, bytes.count) where back <= bytes.count {
            let byte = bytes[bytes.count - back]
            if byte & 0b1100_0000 == 0b1000_0000 { continue }
            let needed = byte >= 0xf0 ? 4 : (byte >= 0xe0 ? 3 : (byte >= 0xc0 ? 2 : 1))
            return needed > back ? data.count - back : data.count
        }
        return data.count
    }

    /// Reads part of a regular file through the Lister's reader and decodes it as text.
    public static func readText(path: String, offset: UInt64, maxBytes: Int,
                                encoding: InspectorTextEncoding?) throws -> JSONValue {
        let reader: PagedFileReader
        do {
            reader = try PagedFileReader(url: URL(fileURLWithPath: path))
        } catch FileInspectionError.notRegularFile {
            throw AutomationError(.unsupportedLocation, "Only regular files can be read; \(path) is a folder, link, or special file.")
        }
        guard offset <= reader.fileSize else {
            throw AutomationError(.invalidParams, "params.offset is past the end of the file (\(reader.fileSize) bytes).", path: "params.offset")
        }
        var data = try reader.read(offset: offset, count: maxBytes)
        let reachesEnd = offset + UInt64(data.count) >= reader.fileSize
        let wide = encoding == .utf16LittleEndian || encoding == .utf16BigEndian
            || (encoding == nil && (data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff])))
        if !wide, data.contains(0) {
            throw AutomationError(.notText, "\(path) looks like a binary file (it contains NUL bytes).")
        }
        if !reachesEnd {
            if wide { if data.count % 2 == 1 { data.removeLast() } }
            else if encoding == nil || encoding == .utf8 { data = data.prefix(completeUTF8Prefix(data)) }
        }
        let decoded = PagedFileReader.decode(data, encoding: encoding)
        let next = offset + UInt64(data.count)
        return .compact([
            "text": .string(decoded.text),
            "encoding": .string(decoded.encoding.rawValue),
            "offset": .int(Int64(clamping: offset)),
            "bytesRead": .int(Int64(data.count)),
            "fileSize": .int(Int64(clamping: reader.fileSize)),
            "nextOffset": next < reader.fileSize ? .int(Int64(clamping: next)) : nil
        ])
    }

    public static func checksum(path: String, algorithm: ChecksumAlgorithm, name: String) throws -> JSONValue {
        var info = stat()
        guard stat(path, &info) == 0 else {
            throw errno == ENOENT
                ? AutomationError(.notFound, "No such file: \(path)")
                : AutomationError(.ioError, "\(path): \(String(cString: strerror(errno)))")
        }
        guard info.st_mode & S_IFMT == S_IFREG else {
            throw AutomationError(.unsupportedLocation, "Checksums are computed for regular files only.")
        }
        let digest = try FileChecksums.digest(URL(fileURLWithPath: path), algorithm: algorithm)
        return ["algorithm": .string(name), "digest": .string(digest.lowercased()), "size": .int(Int64(info.st_size))]
    }

    public struct CompareOptions: Sendable, Equatable {
        public var recursive = true
        public var compareContents = false
        public var dateTolerance: TimeInterval = 0
        public var include: String?
        public var includeIdentical = false
        public var direction: SyncDirection?
        public var limit = 1000
        /// Entries read from each folder tree before the comparison is refused as too large.
        public var maximumEntries = AutomationFileService.maximumComparedEntries
    }

    public static let maximumComparedEntries = 200_000

    private static func name(_ difference: SyncDifference) -> String {
        switch difference {
        case .leftOnly: "leftOnly"
        case .rightOnly: "rightOnly"
        case .identical: "identical"
        case .different(reason: .size): "differentSize"
        case .different(reason: .content): "differentContent"
        case .newerLeft: "newerLeft"
        case .newerRight: "newerRight"
        case .typeMismatch: "typeMismatch"
        }
    }

    /// Compares two folders and, with a direction, previews the synchronization. Never writes.
    public static func compare(left: String, right: String, options: CompareOptions) throws -> JSONValue {
        for (key, path) in [("left", left), ("right", right)] {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
                throw AutomationError(.notFound, "No such folder: \(path)", path: "params.\(key)")
            }
            guard isDirectory.boolValue else {
                throw AutomationError(.invalidParams, "params.\(key) must be a folder.", path: "params.\(key)")
            }
        }
        let leftURL = URL(fileURLWithPath: left, isDirectory: true), rightURL = URL(fileURLWithPath: right, isDirectory: true)
        let sync = DirectorySync()
        // The comparison ends as soon as it has one result more than fits the reply, and a tree
        // too large to hold in memory is refused; cancellation is observed throughout.
        var reportable = 0
        let result: DirectorySyncResult
        do {
            result = try sync.compare(left: leftURL, right: rightURL, recursive: options.recursive,
                                      dateTolerance: options.dateTolerance, compareContents: options.compareContents,
                                      includePattern: options.include, maximumEntries: options.maximumEntries) { comparison in
                if options.includeIdentical || comparison.difference != .identical { reportable += 1 }
                return reportable > options.limit
            }
        } catch DirectorySyncError.tooManyEntries(let limit) {
            throw AutomationError(.unsupportedLocation,
                "compare.directories reads at most \(limit) entries per folder tree, and these folders hold more. Compare subfolders separately, or pass \"recursive\": false.")
        }
        let differing = result.comparisons.filter { options.includeIdentical || $0.difference != .identical }
            .prefix(options.limit)
        var actions: JSONValue?
        if let direction = options.direction {
            let plan = sync.plan(comparisons: result.comparisons, leftRoot: leftURL, rightRoot: rightURL, direction: direction)
            actions = .array(plan.actions.filter(\.enabled).prefix(options.limit).map { action in
                let kind: String
                switch action.kind {
                case .copyLeftToRight: kind = "copyLeftToRight"
                case .copyRightToLeft: kind = "copyRightToLeft"
                case .createDirectoryLeftToRight: kind = "createDirectoryLeftToRight"
                case .createDirectoryRightToLeft: kind = "createDirectoryRightToLeft"
                }
                return ["relativePath": .string(action.relativePath), "action": .string(kind),
                        "overwritesExisting": .bool(action.overwritesExisting)]
            })
        }
        return .compact([
            "comparisons": .array(differing.map {
                ["relativePath": .string($0.relativePath), "difference": .string(name($0.difference)),
                 "isDirectory": .bool($0.isDirectory)]
            }),
            "actions": actions,
            "total": .int(Int64(differing.count)),
            "truncated": .bool(result.stoppedEarly),
            "inaccessible": .array(result.inaccessiblePaths.prefix(100).map(JSONValue.string))
        ])
    }
}

/// Headless searches started through the API. Matches accumulate while the walk runs.
public final class AutomationSearchSessions: @unchecked Sendable {
    private final class Session: @unchecked Sendable {
        var state = "running"
        var matches: [SearchMatch] = []
        var visited = 0
        var issues: [String] = []
        var error: String?
        var task: Task<Void, Never>?
        let startedAt = Date()
        /// The connection that started the search; the search stops when it disconnects.
        var owner: ObjectIdentifier?
        var reachedVisitLimit = false
    }

    public static let maximumRunning = 4
    public static let maximumRetained = 16
    /// Entries one search may visit. A search that reaches it ends with what it found.
    public static let maximumVisitedEntries = 1_000_000
    private let lock = NSLock()
    private var sessions: [UUID: Session] = [:]
    private var isShutdown = false
    private let maximumVisited: Int

    public init(maximumVisitedEntries: Int = AutomationSearchSessions.maximumVisitedEntries) {
        maximumVisited = maximumVisitedEntries
    }

    public func start(roots: [URL], criteria: SearchCriteria, maximumResults: Int,
                      startedBy owner: ObjectIdentifier? = nil) throws -> UUID {
        lock.lock()
        defer { lock.unlock() }
        guard !isShutdown else { throw CancellationError() }
        guard sessions.values.filter({ $0.state == "running" }).count < Self.maximumRunning else {
            throw AutomationError(.busy, "Too many searches are running; stop one or wait for it to finish.")
        }
        while sessions.count >= Self.maximumRetained,
              let oldest = sessions.filter({ $0.value.state != "running" }).min(by: { $0.value.startedAt < $1.value.startedAt }) {
            sessions.removeValue(forKey: oldest.key)
        }
        let id = UUID(), session = Session(), lock = self.lock, maximumVisited = self.maximumVisited
        session.owner = owner
        session.task = Task.detached(priority: .utility) {
            do {
                let report = try SearchCriteria.walk(roots: roots, criteria: criteria, maximumMatches: maximumResults) { progress in
                    lock.lock()
                    session.visited = progress.visitedCount
                    if let match = progress.match { session.matches.append(match) }
                    if progress.visitedCount >= maximumVisited, !session.reachedVisitLimit {
                        // The walk checks for cancellation before every entry, so it ends here.
                        session.reachedVisitLimit = true
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                    lock.unlock()
                }
                Self.finish(session, lock: lock) {
                    session.matches = report.matches
                    session.visited = report.visitedCount
                    session.issues = (report.inaccessibleDirectories.map { "\($0.path): not accessible" }
                                      + report.issues.map { "\($0.url.path): \($0.message)" }).prefix(100).map { $0 }
                    session.state = "finished"
                }
            } catch {
                let wasCancelled = error is CancellationError || Task.isCancelled
                Self.finish(session, lock: lock) {
                    if session.reachedVisitLimit {
                        session.state = "finished"
                        session.issues = ["The search stopped after visiting \(maximumVisited) entries. Search a smaller folder to cover the rest."]
                    } else {
                        session.state = wasCancelled ? "cancelled" : "failed"
                        if !wasCancelled { session.error = error.localizedDescription }
                    }
                }
            }
        }
        sessions[id] = session
        return id
    }

    private static func finish(_ session: Session, lock: NSLock, _ update: () -> Void) {
        lock.lock()
        update()
        lock.unlock()
    }

    public func results(_ id: UUID, offset: Int, limit: Int) throws -> JSONValue {
        lock.lock()
        defer { lock.unlock() }
        guard let session = sessions[id] else { throw AutomationError(.notFound, "No search with this searchId.") }
        let page = AutomationPage(session.matches, offset: offset, limit: limit)
        return .compact([
            "state": .string(session.state),
            "matches": .array(page.items.map { match in
                ["name": .string(match.name),
                 "kind": .string(match.isSymbolicLink ? "symbolicLink" : (match.isDirectory ? "directory" : "file")),
                 "size": .int(Int64(clamping: match.size)), "modified": .date(match.modifiedAt),
                 "path": ["type": "local", "path": .string(match.url.path)]]
            }),
            "total": .int(Int64(page.total)),
            "offset": .int(Int64(page.offset)),
            "nextOffset": page.nextOffset.map { .int(Int64($0)) },
            "visited": .int(Int64(session.visited)),
            "issues": .array(session.issues.map(JSONValue.string)),
            "error": session.error.map(JSONValue.string)
        ])
    }

    public func stop(_ id: UUID) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let session = sessions[id] else { throw AutomationError(.notFound, "No search with this searchId.") }
        guard session.state == "running" else { return false }
        session.task?.cancel()
        return true
    }

    public func stopAll() {
        lock.lock()
        sessions.values.forEach { $0.task?.cancel() }
        lock.unlock()
    }

    /// Close admission under the same lock as start. A request still awaiting pane
    /// state cannot leave an orphaned search behind after the listener stops.
    func shutdown() {
        lock.withLock {
            isShutdown = true
            sessions.values.forEach { $0.task?.cancel() }
        }
    }

    /// Searches that have not ended or been stopped.
    var activeCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return sessions.values.filter { $0.state == "running" && $0.task?.isCancelled == false }.count
    }

    /// Stops the searches one connection started.
    public func stopAll(startedBy owner: ObjectIdentifier) {
        lock.lock()
        sessions.values.filter { $0.owner == owner }.forEach { $0.task?.cancel() }
        lock.unlock()
    }
}

/// One audited API call.
public struct AutomationAuditEntry: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let date: Date
    public let client: String
    public let processID: Int32
    public let method: String
    public let tier: String
    public let target: String
    public let outcome: String
    public let durationMS: Int

    public var json: JSONValue {
        ["time": .date(date), "client": .string(client), "pid": .int(Int64(processID)), "method": .string(method),
         "tier": .string(tier), "target": .string(target), "outcome": .string(outcome), "durationMS": .int(Int64(durationMS))]
    }
}

/// Keeps recent API calls in memory and appends them to an owner-only JSON Lines file.
public final class AutomationAuditLog: @unchecked Sendable {
    public static let maximumFileBytes = 1_048_576
    private let lock = NSLock()
    // Serialize disk changes, but never make a UI snapshot wait for the filesystem.
    private let writer = NSLock()
    private var recent: [AutomationAuditEntry] = []
    private var checkedRotatedLog = false
    private let capacity: Int
    public let fileURL: URL?
    /// Called on an arbitrary thread after the log changed.
    public var onChange: (@Sendable () -> Void)?

    public init(fileURL: URL?, capacity: Int = 500) {
        self.fileURL = fileURL
        self.capacity = max(1, capacity)
    }

    public var entries: [AutomationAuditEntry] {
        lock.lock()
        defer { lock.unlock() }
        return recent
    }

    public func record(client: String, processID: Int32, method: String, tier: String, target: String, outcome: String, durationMS: Int = 0) {
        let entry = AutomationAuditEntry(id: UUID(), date: Date(), client: client, processID: processID,
                                         method: method, tier: tier, target: target, outcome: outcome, durationMS: durationMS)
        writer.lock()
        lock.lock()
        recent.append(entry)
        if recent.count > capacity { recent.removeFirst(recent.count - capacity) }
        lock.unlock()
        if let fileURL { append(entry, to: fileURL) }
        writer.unlock()
        onChange?()
    }

    /// Empties the log and removes its two files (the log and its rotated predecessor).
    public func clear() {
        writer.lock()
        lock.lock()
        recent.removeAll()
        lock.unlock()
        if let fileURL {
            for path in [fileURL.path, fileURL.appendingPathExtension("1").path] {
                var info = stat()
                // Only regular files are ever unlinked here.
                if lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG { unlink(path) }
            }
        }
        writer.unlock()
        onChange?()
    }

    /// Opens a log file for appending and returns its descriptor and size, or nil when what is at
    /// the path is not ours to write: a symbolic link, anything but a regular file with a single
    /// name, or a file of another user. The file is made owner-only before it is used, whatever
    /// mode it had; `O_NONBLOCK` keeps a FIFO at the path from blocking the open.
    private static func openLog(_ path: String, creating: Bool) -> (descriptor: Int32, size: off_t)? {
        let descriptor = open(path, O_WRONLY | O_APPEND | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC | (creating ? O_CREAT : 0), 0o600)
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1,
              info.st_mode & 0o7777 == 0o600 || fchmod(descriptor, 0o600) == 0 else {
            close(descriptor)
            return nil
        }
        return (descriptor, info.st_size)
    }

    private func append(_ entry: AutomationAuditEntry, to url: URL) {
        let rotatedPath = url.appendingPathExtension("1").path
        if !checkedRotatedLog {
            // A rotated log written by an earlier version may still be readable by others.
            checkedRotatedLog = true
            if let rotated = Self.openLog(rotatedPath, creating: false) { close(rotated.descriptor) }
        }
        guard var log = Self.openLog(url.path, creating: true) else { return }
        if log.size >= off_t(Self.maximumFileBytes) {
            // The file just checked (and made owner-only) becomes the rotated log.
            close(log.descriptor)
            rename(url.path, rotatedPath)
            guard let fresh = Self.openLog(url.path, creating: true) else { return }
            log = fresh
        }
        let descriptor = log.descriptor
        defer { close(descriptor) }
        var line = entry.json.serialized
        line.append(0x0a)
        line.withUnsafeBytes { _ = write(descriptor, $0.baseAddress, $0.count) }
    }

    static func singleLine(_ text: String, limit: Int) -> String {
        let scalars = text.unicodeScalars.prefix(limit).filter {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0)
        }
        return String(String.UnicodeScalarView(scalars))
    }

    /// Keep a bounded, single-line allowlist even for refused requests with unvalidated parameters.
    public static func target(of params: JSONValue) -> String {
        func describe(_ value: JSONValue, allowArray: Bool = true) -> String? {
            switch value {
            case .string(let text): return singleLine(text, limit: 200)
            case .int(let number): return String(number)
            case .bool(let flag): return String(flag)
            case .object(let members):
                guard let path = members["path"]?.stringValue else { return members["name"]?.stringValue }
                if let archive = members["archive"]?.stringValue { return "\(archive)!/\(path)" }
                if let profile = members["profile"]?.stringValue { return "remote:\(profile):\(path)" }
                return path
            case .array(let elements):
                guard allowArray else { return nil }
                let shown = elements.prefix(3).compactMap { describe($0, allowArray: false) }.joined(separator: ", ")
                return elements.count > 3 ? "\(shown) (+\(elements.count - 3) more)" : shown
            case .null, .double: return nil
            }
        }
        guard case .object(let members) = params else { return "" }
        let keys = ["action", "algorithm", "archives", "destination", "id", "left", "location", "name", "names",
                    "newName", "onConflict", "operationId", "pane", "parent", "path", "paths", "right", "roots",
                    "searchId", "select", "sources"]
        let summary = keys.compactMap { key -> String? in
            guard let value = members[key], let detail = describe(value) else { return nil }
            return "\(key)=\(detail)"
        }.joined(separator: " ")
        return singleLine(summary, limit: 512)
    }
}
