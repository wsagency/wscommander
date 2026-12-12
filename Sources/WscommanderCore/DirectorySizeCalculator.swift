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
    /// falling back per directory to `readdir` when the filesystem rejects bulk queries.
    /// Space can display a partial value as progress, but only cache a complete result.
    /// Returns `nil` on cancellation, an incomplete scan or a replaced listing target.
    public static func recursiveSize(
        of url: URL,
        expected: LocalListingIdentity? = nil,
        isCancelled: () -> Bool = { false },
        progressIntervalNanoseconds: UInt64 = 150_000_000,
        onProgress: ((Int64) -> Void)? = nil
    ) -> Int64? {
        guard let result = scan(url, includeAllocation: false, expected: expected, isCancelled: isCancelled,
                                progressIntervalNanoseconds: progressIntervalNanoseconds, onProgress: onProgress),
              !result.incomplete else { return nil }
        return result.bytes
    }

    public struct Summary: Sendable {
        public fileprivate(set) var bytes: Int64 = 0
        public fileprivate(set) var allocated: Int64 = 0
        public fileprivate(set) var itemCount = 0
        public fileprivate(set) var incomplete = false
    }

    /// The inspector needs allocation and descendant count in the same pass. Keep the
    /// pane's Space shortcut on the cheaper data-length-only request.
    public static func recursiveSummary(of url: URL, expected: LocalListingIdentity? = nil,
                                        isCancelled: () -> Bool = { false }) -> Summary? {
        scan(url, includeAllocation: true, expected: expected, isCancelled: isCancelled, progressIntervalNanoseconds: 0, onProgress: nil)
    }

    private static func scan(_ url: URL, includeAllocation: Bool, expected: LocalListingIdentity? = nil,
                             isCancelled: () -> Bool,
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

        if isCancelled() { return nil }
        let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC
        var root = stat()
        guard lstat(url.path, &root) == 0, root.st_mode & S_IFMT == S_IFDIR,
              expected.map({ $0 == LocalListingIdentity(root) }) ?? true else { return Summary(incomplete: true) }
        let rootFD = open(url.path, flags | O_NOFOLLOW)
        guard rootFD >= 0 else { return Summary(incomplete: true) }
        defer { close(rootFD) }

        // Pin the root but never retain one descriptor per queued folder or per level.
        // O_NOFOLLOW alone protects only the leaf, not intermediate components.
        let rootSnapshot = DirectorySnapshot(root)
        var stack: [(path: String, snapshot: DirectorySnapshot)] = [("", rootSnapshot)]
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
            let isRoot = current.path.isEmpty
            let fd = isRoot ? rootFD : openat(rootFD, current.path, flags | O_NOFOLLOW_ANY)
            guard fd >= 0 else { result.incomplete = true; continue }
            defer { if !isRoot { close(fd) } }
            var opened = stat()
            guard fstat(fd, &opened) == 0, current.snapshot.identity == LocalListingIdentity(opened) else {
                result.incomplete = true
                continue
            }

            if current.snapshot.contentsChanged(opened) { result.incomplete = true }

            func inspect(_ name: String, expectingDirectory: Bool) {
                var st = stat()
                guard fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
                    result.incomplete = true
                    return
                }
                if st.st_mode & S_IFMT == S_IFDIR {
                    let path = isRoot ? name : current.path + "/" + name
                    stack.append((path, DirectorySnapshot(st)))
                } else if expectingDirectory {
                    result.incomplete = true
                } else if st.st_mode & S_IFMT == S_IFREG {
                    addSaturated(st.st_size, to: &result.bytes)
                    addSaturated(st.st_blocks * 512, to: &result.allocated)
                    reportProgress(result.bytes)
                }
            }

            var needsFallback = false
            var firstBatch = true

            drainLoop: while true {
                if isCancelled() { return nil }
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
                    if isCancelled() { return nil }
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
                    if entryError != 0 || (returned.commonattr & UInt32(ATTR_CMN_OBJTYPE)) == 0
                        || objectType == VDIR.rawValue
                        || (objectType == VREG.rawValue && (!hasSize || (includeAllocation && !hasAllocation))) {
                        inspect(name, expectingDirectory: objectType == VDIR.rawValue)
                    } else if objectType == VREG.rawValue {
                        addSaturated(size, to: &result.bytes)
                        addSaturated(allocation, to: &result.allocated)
                        reportProgress(result.bytes)
                    }
                    cursor = recordEnd
                }
            }

            if needsFallback {
                // Use a fresh stream so a rejected bulk query cannot affect its offset.
                let streamFD = openat(fd, ".", flags)
                guard streamFD >= 0 else { result.incomplete = true; continue }
                guard let stream = fdopendir(streamFD) else {
                    close(streamFD)
                    result.incomplete = true
                    continue
                }
                defer { closedir(stream) }
                while true {
                    if isCancelled() { return nil }
                    errno = 0
                    guard let entry = readdir(stream) else {
                        if errno != 0 { result.incomplete = true }
                        break
                    }
                    let capacity = Int(entry.pointee.d_namlen) + 1
                    let name = withUnsafePointer(to: &entry.pointee.d_name) {
                        $0.withMemoryRebound(to: CChar.self, capacity: capacity) { String(cString: $0) }
                    }
                    if name == "." || name == ".." { continue }
                    result.itemCount += 1
                    inspect(name, expectingDirectory: false)
                }
            }

            // Detect a directory moved or replaced while its descriptor was being read.
            if !isRoot {
                let check = openat(rootFD, current.path, flags | O_NOFOLLOW_ANY)
                guard check >= 0 else { result.incomplete = true; continue }
                defer { close(check) }
                if fstat(check, &opened) != 0 || !current.snapshot.stillBound(to: opened) {
                    result.incomplete = true
                }
            }
        }
        if isCancelled() { return nil }
        if lstat(url.path, &root) != 0 || !rootSnapshot.stillBound(to: root) {
            result.incomplete = true
        }
        return result
    }

    // chmod changes ctime without changing a directory's contents. Use identity
    // to decide whether to enter it, and track membership changes separately.
    private struct DirectorySnapshot {
        let identity: LocalListingIdentity
        let modified: timespec
        let size: off_t

        init(_ info: stat) {
            identity = LocalListingIdentity(info)
            modified = info.st_mtimespec
            size = info.st_size
        }

        func contentsChanged(_ info: stat) -> Bool {
            info.st_size != size || info.st_mtimespec.tv_sec != modified.tv_sec
                || info.st_mtimespec.tv_nsec != modified.tv_nsec
        }

        func stillBound(to info: stat) -> Bool {
            info.st_mode & S_IFMT == S_IFDIR && identity == LocalListingIdentity(info) && !contentsChanged(info)
        }
    }

    private static func addSaturated(_ bytes: Int64, to total: inout Int64) {
        let positive = max(0, bytes)
        let (sum, overflow) = total.addingReportingOverflow(positive)
        total = overflow ? .max : sum
    }
}
