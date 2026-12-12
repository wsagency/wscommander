import Darwin
import Foundation

public struct LocalDirectoryTarget: Sendable {
    public let entry: PaneEntry
    public let url: URL

    public init(entry: PaneEntry, url: URL) {
        self.entry = entry
        self.url = url
    }
}

public enum DirectorySizeCalculator {
    private static let bulkBufferSize = 64 * 1024

    /// Returns all selected subdirectories (excluding the parent `..` entry), preserving order.
    public static func selectedDirectories(in entries: [PaneEntry]) -> [PaneEntry] {
        entries.filter { $0.kind == .directory && $0.name != ".." }
    }

    /// Filters selected subdirectories to those backed by a local filesystem URL.
    public static func localDirectoryTargets(in entries: [PaneEntry]) -> [LocalDirectoryTarget] {
        selectedDirectories(in: entries).compactMap { entry in
            guard case .local(let url) = entry.reference else { return nil }
            return LocalDirectoryTarget(entry: entry, url: url)
        }
    }

    /// Computes the total byte size of regular files inside `url`, skipping symlink descendants.
    /// Uses Darwin `getattrlistbulk` with a single reusable buffer and open descriptor per directory,
    /// falling back per subtree to `FileManager.enumerator` when the filesystem rejects bulk queries.
    /// Returns `nil` if `isCancelled()` becomes `true`.
    public static func recursiveSize(
        of url: URL,
        isCancelled: () -> Bool = { false },
        progressIntervalNanoseconds: UInt64 = 150_000_000,
        onProgress: ((Int64) -> Void)? = nil
    ) -> Int64? {
        scan(url, includeAllocation: false, isCancelled: isCancelled,
             progressIntervalNanoseconds: progressIntervalNanoseconds, onProgress: onProgress)?.bytes
    }

    public struct Summary: Sendable {
        public fileprivate(set) var bytes: Int64 = 0
        public fileprivate(set) var allocated: Int64 = 0
        public fileprivate(set) var itemCount = 0
        public fileprivate(set) var incomplete = false
    }

    /// The inspector needs allocation and descendant count in the same pass. Keep the
    /// pane's Space shortcut on the cheaper data-length-only request.
    public static func recursiveSummary(of url: URL, isCancelled: () -> Bool = { false }) -> Summary? {
        scan(url, includeAllocation: true, isCancelled: isCancelled, progressIntervalNanoseconds: 0, onProgress: nil)
    }

    private static func scan(_ url: URL, includeAllocation: Bool, isCancelled: () -> Bool,
                             progressIntervalNanoseconds: UInt64, onProgress: ((Int64) -> Void)?) -> Summary? {
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bulkBufferSize, alignment: 16)
        defer { buffer.deallocate() }

        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = UInt32(ATTR_CMN_RETURNED_ATTRS)
            | UInt32(ATTR_CMN_NAME)
            | UInt32(ATTR_CMN_OBJTYPE)
            | UInt32(ATTR_CMN_ERROR)
        attributes.fileattr = UInt32(ATTR_FILE_DATALENGTH)

        if includeAllocation { attributes.fileattr |= UInt32(ATTR_FILE_ALLOCSIZE) }

        var stack: [(path: String, isRoot: Bool)] = [(url.standardizedFileURL.path, true)]
        var result = Summary()
        var lastReportedTotal: Int64 = -1
        var lastReportTime = DispatchTime.now().uptimeNanoseconds

        let reportProgress: (Int64) -> Void = { currentTotal in
            guard let onProgress, currentTotal > lastReportedTotal else { return }
            let now = DispatchTime.now().uptimeNanoseconds
            if progressIntervalNanoseconds == 0 || now &- lastReportTime >= progressIntervalNanoseconds {
                lastReportedTotal = currentTotal
                lastReportTime = now
                onProgress(currentTotal)
            }
        }

        while let current = stack.popLast() {
            if isCancelled() { return nil }
            let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | (current.isRoot && !includeAllocation ? 0 : O_NOFOLLOW)
            let fd = current.path.withCString { Darwin.open($0, flags) }
            if fd < 0 {
                result.incomplete = true
                continue
            }

            var needsFallback = false
            var firstBatch = true

            drainLoop: while true {
                if isCancelled() {
                    Darwin.close(fd)
                    return nil
                }
                let count = Darwin.getattrlistbulk(fd, &attributes, buffer, bulkBufferSize, 0)
                if count < 0 {
                    let err = errno
                    if err == EINTR { continue }
                    if firstBatch && (err == ENOTSUP || err == EINVAL || err == EOPNOTSUPP) {
                        needsFallback = true
                    } else {
                        result.incomplete = true
                    }
                    break drainLoop
                }
                firstBatch = false
                if count == 0 { break drainLoop }

                var cursor = buffer
                for _ in 0..<count {
                    if isCancelled() {
                        Darwin.close(fd)
                        return nil
                    }
                    let recordLength = Int(cursor.loadUnaligned(as: UInt32.self))
                    guard recordLength >= MemoryLayout<UInt32>.size + MemoryLayout<attribute_set_t>.size,
                          recordLength <= bulkBufferSize else {
                        result.incomplete = true
                        break drainLoop
                    }
                    let recordEnd = cursor.advanced(by: recordLength)
                    var field = cursor.advanced(by: MemoryLayout<UInt32>.size)
                    let returned = field.loadUnaligned(as: attribute_set_t.self)
                    field = field.advanced(by: MemoryLayout<attribute_set_t>.size)

                    var entryName: String?
                    var objectType: UInt32 = 0
                    var entryError: Int32 = 0
                    var size: Int64 = 0

                    if returned.commonattr & UInt32(ATTR_CMN_NAME) != 0 {
                        let reference = field.loadUnaligned(as: attrreference_t.self)
                        let nameStart = field.advanced(by: Int(reference.attr_dataoffset))
                        let nameLength = Int(reference.attr_length)
                        guard nameLength > 0, nameStart >= field, nameStart.advanced(by: nameLength) <= recordEnd else {
                            result.incomplete = true
                            break drainLoop
                        }
                        let bytes = UnsafeBufferPointer(
                            start: nameStart.assumingMemoryBound(to: UInt8.self),
                            count: nameLength
                        )
                        entryName = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
                        field = field.advanced(by: MemoryLayout<attrreference_t>.size)
                    }
                    if returned.commonattr & UInt32(ATTR_CMN_OBJTYPE) != 0 {
                        objectType = field.loadUnaligned(as: fsobj_type_t.self)
                        field = field.advanced(by: MemoryLayout<fsobj_type_t>.size)
                    }
                    if returned.commonattr & UInt32(ATTR_CMN_ERROR) != 0 {
                        entryError = field.loadUnaligned(as: Int32.self)
                        field = field.advanced(by: MemoryLayout<Int32>.size)
                    }
                    let hasAllocation = returned.fileattr & UInt32(ATTR_FILE_ALLOCSIZE) != 0
                    let allocation = hasAllocation ? field.loadUnaligned(as: off_t.self) : 0
                    if hasAllocation { field = field.advanced(by: MemoryLayout<off_t>.size) }
                    let hasSize = (returned.fileattr & UInt32(ATTR_FILE_DATALENGTH)) != 0
                    if hasSize {
                        size = field.loadUnaligned(as: off_t.self)
                        field = field.advanced(by: MemoryLayout<off_t>.size)
                    }
                    guard field <= recordEnd, let name = entryName else {
                        result.incomplete = true
                        break drainLoop
                    }
                    if name == "." || name == ".." {
                        cursor = recordEnd
                        continue
                    }

                    result.itemCount += 1
                    let childPath = current.path == "/" ? "/\(name)" : "\(current.path)/\(name)"
                    if entryError != 0 || (returned.commonattr & UInt32(ATTR_CMN_OBJTYPE)) == 0
                        || (objectType == VREG.rawValue && (!hasSize || (includeAllocation && !hasAllocation))) {
                        var st = stat()
                        if Darwin.lstat(childPath, &st) != 0 {
                            result.incomplete = true
                        } else if st.st_mode & S_IFMT == S_IFDIR {
                            stack.append((childPath, false))
                        } else if st.st_mode & S_IFMT == S_IFREG {
                            addSaturated(st.st_size, to: &result.bytes)
                            addSaturated(st.st_blocks * 512, to: &result.allocated)
                            reportProgress(result.bytes)
                        }
                    } else if objectType == VDIR.rawValue {
                        stack.append((childPath, false))
                    } else if objectType == VREG.rawValue {
                        addSaturated(size, to: &result.bytes)
                        addSaturated(allocation, to: &result.allocated)
                        reportProgress(result.bytes)
                    }
                    cursor = recordEnd
                }
            }

            Darwin.close(fd)

            if needsFallback {
                guard enumerateSubtreeFallback(
                    at: URL(fileURLWithPath: current.path, isDirectory: true),
                    result: &result,
                    includeAllocation: includeAllocation,
                    isCancelled: isCancelled,
                    reportProgress: reportProgress
                ) else {
                    return nil
                }
            }
        }

        return isCancelled() ? nil : result
    }

    private static func addSaturated(_ bytes: Int64, to total: inout Int64) {
        let positive = max(0, bytes)
        let (sum, overflow) = total.addingReportingOverflow(positive)
        total = overflow ? .max : sum
    }

    private static func enumerateSubtreeFallback(
        at url: URL,
        result: inout Summary,
        includeAllocation: Bool,
        isCancelled: () -> Bool,
        reportProgress: (Int64) -> Void
    ) -> Bool {
        var keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        if includeAllocation { keys.insert(.totalFileAllocatedSizeKey) }
        var incomplete = false
        defer { if incomplete { result.incomplete = true } }
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: Array(keys),
            options: [], errorHandler: { _, _ in incomplete = true; return true }
        ) else {
            incomplete = true
            return !isCancelled()
        }
        while let item = enumerator.nextObject() as? URL {
            if isCancelled() { return false }
            result.itemCount += 1
            guard let values = try? item.resourceValues(forKeys: keys) else { incomplete = true; continue }
            if values.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            guard values.isDirectory != true else { continue }
            addSaturated(Int64(values.fileSize ?? 0), to: &result.bytes)
            if includeAllocation {
                addSaturated(Int64(values.totalFileAllocatedSize ?? 0), to: &result.allocated)
                if values.fileSize == nil || values.totalFileAllocatedSize == nil { incomplete = true }
            }
            reportProgress(result.bytes)
        }
        return !isCancelled()
    }
}
