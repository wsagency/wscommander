import Darwin
import Foundation

public enum TarArchiveWriter: ArchiveWriter {

    public static func create(
        from sources: [URL],
        at stagedURL: URL,
        options: ArchivePackOptions,
        progress: (@Sendable (String, UInt64, UInt64) -> Void)? = nil
    ) throws -> ArchiveCreationResult {
        guard options.format == .tar else {
            throw ArchiveProviderError.unsupportedFormat(options.format.rawValue)
        }
        var items: [(url: URL, path: String, directory: Bool, size: UInt64, modified: Date)] = []
        var skipped: [String] = []
        for source in sources {
            let root = source.standardizedFileURL
            try enumerate(root, archivePath: root.lastPathComponent,
                          includeSubdirectories: options.includeSubdirectories, into: &items, skipping: &skipped)
        }

        // The archive is created here, under a name that must be unused; an unfinished one is
        // removed while its name still holds that file.
        let (descriptor, created) = try StagedEntry.createFile(at: stagedURL, mode: 0o644)
        let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            defer { try? output.close() }
            var completed: UInt64 = 0
            for item in items {
                try Task.checkCancellation()
                let usesPAXPath = item.path.utf8.count > 255
                if usesPAXPath {
                    let record = paxRecord(key: "path", value: item.path)
                    let recordName = "PaxHeaders/entry-\(completed)"
                    try writeHeader(path: recordName, size: UInt64(record.count), modified: item.modified, directory: false, to: output)
                    try output.write(contentsOf: record)
                    try writePadding(size: UInt64(record.count), to: output)
                }
                let headerPath = usesPAXPath ? "PaxEntry/entry-\(completed)" : item.path
                try writeHeader(path: headerPath, size: item.directory ? 0 : item.size,
                                modified: item.modified, directory: item.directory, to: output)
                if !item.directory {
                    let input = try FileHandle(forReadingFrom: item.url)
                    defer { try? input.close() }
                    var copied: UInt64 = 0
                    while copied < item.size {
                        try Task.checkCancellation()
                        let chunkSize = Int(min(256 * 1024, item.size - copied))
                        guard let chunk = try input.read(upToCount: chunkSize), !chunk.isEmpty else {
                            throw TarArchiveError.io("Unexpected end of file while packing \(item.url.path)")
                        }
                        try output.write(contentsOf: chunk)
                        copied += UInt64(chunk.count)
                        progress?(item.url.path, copied, item.size)
                    }
                    try writePadding(size: item.size, to: output)
                }
                completed += item.size
            }
            try output.write(contentsOf: Data(repeating: 0, count: 1024))
            try output.synchronize()
            return ArchiveCreationResult(added: items.map(\.path), skippedSymlinks: skipped, created: created)
        } catch {
            _ = StagedEntry.remove(stagedURL, created: created)
            throw error
        }
    }

    private static func enumerate(
        _ url: URL,
        archivePath: String,
        includeSubdirectories: Bool,
        into items: inout [(url: URL, path: String, directory: Bool, size: UInt64, modified: Date)],
        skipping: inout [String]
    ) throws {
        var metadata = stat()
        guard lstat(url.path, &metadata) == 0 else { throw CorePOSIXError(code: errno, path: url.path) }
        let type = metadata.st_mode & S_IFMT
        guard type != S_IFLNK else {
            skipping.append(url.path)
            return
        }
        let directory = type == S_IFDIR
        guard directory || type == S_IFREG else {
            throw TarArchiveError.unsupportedEntry(url.path)
        }
        let modified = Date(timeIntervalSince1970: TimeInterval(metadata.st_mtimespec.tv_sec) +
                            TimeInterval(metadata.st_mtimespec.tv_nsec) / 1_000_000_000)
        items.append((url, directory ? archivePath + "/" : archivePath, directory,
                      directory ? 0 : UInt64(metadata.st_size), modified))
        guard directory, includeSubdirectories else { return }
        let children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        for child in children {
            try enumerate(child, archivePath: archivePath + "/" + child.lastPathComponent,
                          includeSubdirectories: includeSubdirectories, into: &items, skipping: &skipping)
        }
    }

    private static func writeHeader(
        path: String,
        size: UInt64,
        modified: Date,
        directory: Bool,
        to output: FileHandle,
        typeFlag: UInt8? = nil,
        linkTarget: String? = nil
    ) throws {
        let pathBytes = Array(path.utf8)
        var header = [UInt8](repeating: 0, count: 512)
        if pathBytes.count <= 100 {
            header.replaceSubrange(0..<pathBytes.count, with: pathBytes)
        } else if let slash = pathBytes.indices.reversed().first(where: { index in
            index <= 155 && pathBytes.count - index - 1 <= 100 && pathBytes[index] == 47
        }) {
            let name = Array(pathBytes[(slash + 1)...])
            let prefix = Array(pathBytes[..<slash])
            header.replaceSubrange(0..<name.count, with: name)
            header.replaceSubrange(345..<(345 + prefix.count), with: prefix)
        } else {
            throw TarArchiveError.invalidArchive("path needs a pax record: \(path)")
        }
        putOctal(directory ? 0o755 : 0o644, into: &header, offset: 100, length: 8)
        putOctal(0, into: &header, offset: 108, length: 8)
        putOctal(0, into: &header, offset: 116, length: 8)
        putOctal(size, into: &header, offset: 124, length: 12)
        putOctal(UInt64(max(0, modified.timeIntervalSince1970)), into: &header, offset: 136, length: 12)
        for index in 148..<156 { header[index] = 32 }
        header[156] = typeFlag ?? (directory ? 53 : 48)
        if let linkTarget {
            let linkBytes = Array(linkTarget.utf8)
            guard linkBytes.count <= 100 else {
                throw TarArchiveError.invalidArchive("link target needs a pax record: \(linkTarget)")
            }
            header.replaceSubrange(157..<(157 + linkBytes.count), with: linkBytes)
        }
        header.replaceSubrange(257..<263, with: Array("ustar\0".utf8))
        header.replaceSubrange(263..<265, with: Array("00".utf8))
        let checksum = header.reduce(UInt64(0)) { $0 + UInt64($1) }
        let checksumText = String(format: "%06llo", checksum)
        header.replaceSubrange(148..<154, with: checksumText.utf8.map { $0 })
        header[154] = 0
        header[155] = 32
        try output.write(contentsOf: Data(header))
    }
    private static func writeEntryHeader(
        path: String,
        size: UInt64,
        modified: Date,
        directory: Bool,
        typeFlag: UInt8? = nil,
        linkTarget: String? = nil,
        to output: FileHandle
    ) throws {
        let hasLongPath = path.utf8.count > 255
        let hasLongLink = (linkTarget?.utf8.count ?? 0) > 100
        var metadata = Data()
        if hasLongPath { metadata.append(paxRecord(key: "path", value: path)) }
        if hasLongLink, let linkTarget {
            metadata.append(paxRecord(key: "linkpath", value: linkTarget))
        }
        if !metadata.isEmpty {
            try writeHeader(path: "PaxHeaders/entry", size: UInt64(metadata.count),
                            modified: modified, directory: false, to: output, typeFlag: 120)
            try output.write(contentsOf: metadata)
            try writePadding(size: UInt64(metadata.count), to: output)
        }
        try writeHeader(
            path: hasLongPath ? "PaxEntry/entry" : path,
            size: size,
            modified: modified,
            directory: directory,
            to: output,
            typeFlag: typeFlag,
            linkTarget: hasLongLink ? "PaxLink/entry" : linkTarget
        )
    }

    private static func putOctal(_ value: UInt64, into header: inout [UInt8], offset: Int, length: Int) {
        let text = String(format: "%0*llo", length - 1, value)
        let bytes = Array(text.utf8.suffix(length - 1))
        header.replaceSubrange(offset..<(offset + length - 1), with: bytes)
        header[offset + length - 1] = 0
    }

    private static func paxRecord(key: String, value: String) -> Data {
        let body = "\(key)=\(value)\n"
        var length = body.utf8.count + 2
        while true {
            let recordLength = String(length).utf8.count + 1 + body.utf8.count
            if recordLength == length { return Data("\(length) \(body)".utf8) }
            length = recordLength
        }
    }

    private static func writePadding(size: UInt64, to output: FileHandle) throws {
        let remainder = Int(size % 512)
        if remainder != 0 {
            try output.write(contentsOf: Data(repeating: 0, count: 512 - remainder))
        }
    }
}
extension TarArchiveWriter {
    private struct RewriteEntry {
        let archiveURL: URL
        let entry: TarEntry
        let path: String
    }

    static func rewrite(
        archiveURL: URL,
        at stagedURL: URL,
        plan: ArchiveMutationPlan,
        progress: (@Sendable (String, UInt64, UInt64) -> Void)?
    ) throws -> ArchiveCreationResult {
        let workingDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("wscommander-tar-rewrite-\(UUID().uuidString)", isDirectory: true)
        return try ArchiveMutator.working(in: workingDirectory, on: stagedURL) { work in
            try work.recording { try rewrite(archiveURL: archiveURL, at: stagedURL, plan: plan, workingDirectory: workingDirectory, progress: progress) }
        }
    }

    /// `workingDirectory` is the caller's work folder; what is created in it is recorded there.
    private static func rewrite(
        archiveURL: URL,
        at stagedURL: URL,
        plan: ArchiveMutationPlan,
        workingDirectory: URL,
        progress: (@Sendable (String, UInt64, UInt64) -> Void)?
    ) throws -> ArchiveCreationResult {
        let original = try TarArchive(url: archiveURL)

        var handles: [String: FileHandle] = [:]
        handles[archiveURL.standardizedFileURL.path] = try FileHandle(forReadingFrom: archiveURL)
        defer { for handle in handles.values { try? handle.close() } }
        var entries: [RewriteEntry] = []
        for entry in original.entries where !ArchiveMutationPaths.isRemoved(entry.path, paths: plan.removals) {
            entries.append(RewriteEntry(
                archiveURL: archiveURL,
                entry: entry,
                path: ArchiveMutationPaths.renamed(entry.path, by: plan.renames)
            ))
        }

        let preservedCount = entries.count
        var skippedSymlinks: [String] = []
        for addition in plan.additions {
            try Task.checkCancellation()
            let temporaryArchive = workingDirectory.appendingPathComponent("\(UUID().uuidString).tar")
            let result = try create(
                from: [addition.source], at: temporaryArchive,
                options: ArchivePackOptions(format: .tar, includeSubdirectories: addition.includeSubdirectories),
                progress: progress
            )
            skippedSymlinks.append(contentsOf: result.skippedSymlinks)
            try appendTemporaryArchive(temporaryArchive, created: result.created, source: addition.source,
                                       destination: addition.path, excludedPaths: addition.excludedPaths,
                                       to: &entries, handles: &handles)
        }

        for directory in plan.directories {
            try Task.checkCancellation()
            let root = workingDirectory.appendingPathComponent("directory-\(UUID().uuidString)", isDirectory: true)
            let source = root.appendingPathComponent("empty-directory", isDirectory: true)
            try StagedEntry.createFolders(to: source, below: workingDirectory)
            let temporaryArchive = root.appendingPathComponent("directory.tar")
            let result = try create(
                from: [source], at: temporaryArchive,
                options: ArchivePackOptions(format: .tar, includeSubdirectories: false), progress: nil
            )
            try appendTemporaryArchive(temporaryArchive, created: result.created, source: source,
                                       destination: directory, excludedPaths: [],
                                       to: &entries, handles: &handles)
        }

        var uniquePaths = Set<String>()
        for entry in entries {
            guard uniquePaths.insert(entry.path).inserted else {
                throw TarArchiveError.conflict(entry.path)
            }
        }

        let (descriptor, created) = try StagedEntry.createFile(at: stagedURL, mode: 0o644)
        let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var completed = false
        defer {
            try? output.close()
            // An unfinished archive is removed while its name still holds the file created here.
            if !completed { _ = StagedEntry.remove(stagedURL, created: created) }
        }

        var writtenPaths: [String] = []
        var additionBytes: Int64 = 0
        for (index, rewriteEntry) in entries.enumerated() {
            try Task.checkCancellation()
            guard let input = handles[rewriteEntry.archiveURL.standardizedFileURL.path] else {
                throw TarArchiveError.io("Missing TAR input handle.")
            }
            let entry = rewriteEntry.entry
            if entry.isSymlink && entry.linkTarget == nil {
                throw TarArchiveError.unsupportedEntry(entry.path)
            }
            try writeEntryHeader(
                path: rewriteEntry.path,
                size: entry.isDirectory || entry.isSymlink ? 0 : entry.size,
                modified: entry.modificationDate ?? Date(timeIntervalSince1970: 0),
                directory: entry.isDirectory,
                typeFlag: entry.isSymlink ? (entry.linkType ?? 50) : nil,
                linkTarget: entry.isSymlink ? entry.linkTarget : nil,
                to: output
            )
            if !entry.isDirectory && !entry.isSymlink {
                try copyRange(input, offset: entry.dataOffset, size: entry.size, to: output,
                              path: rewriteEntry.path, progress: progress)
                try writePadding(size: entry.size, to: output)
                if index >= preservedCount {
                    additionBytes = FileOperationProgress.addingBytes(additionBytes, Int64(clamping: entry.size))
                }
            }
            writtenPaths.append(rewriteEntry.path)
        }
        try output.write(contentsOf: Data(repeating: 0, count: 1024))
        try output.synchronize()
        completed = true
        return ArchiveCreationResult(added: writtenPaths, skippedSymlinks: skippedSymlinks, created: created,
                                     additionBytes: additionBytes)
    }

    /// `created` is the temporary archive as it was created: it is read back from that file,
    /// not from whatever has its name by now.
    private static func appendTemporaryArchive(
        _ temporaryArchive: URL,
        created: StagedEntry.Identity?,
        source: URL,
        destination: String,
        excludedPaths: Set<String>,
        to entries: inout [RewriteEntry],
        handles: inout [String: FileHandle]
    ) throws {
        let handle = try StagedEntry.openCreated(temporaryArchive, created)
        let archive = try TarArchive(url: temporaryArchive)
        guard StagedEntry.identity(at: temporaryArchive) == created else { throw LocalFileOperations.stagedEntryKept(at: temporaryArchive.path) }
        handles[temporaryArchive.standardizedFileURL.path] = handle
        for entry in archive.entries {
            let path = ArchiveMutationPaths.addedPath(entry.path, source: source, destination: destination)
            guard !ArchiveMutationPaths.isRemoved(path, paths: excludedPaths) else { continue }
            entries.append(RewriteEntry(archiveURL: temporaryArchive, entry: entry, path: path))
        }
    }

    private static func copyRange(
        _ input: FileHandle,
        offset: UInt64,
        size: UInt64,
        to output: FileHandle,
        path: String,
        progress: (@Sendable (String, UInt64, UInt64) -> Void)?
    ) throws {
        try input.seek(toOffset: offset)
        var copied: UInt64 = 0
        while copied < size {
            try Task.checkCancellation()
            let requested = Int(min(256 * 1024, size - copied))
            let data = try input.read(upToCount: requested) ?? Data()
            guard !data.isEmpty else { throw TarArchiveError.io("Unexpected end of TAR entry: \(path)") }
            try output.write(contentsOf: data)
            copied += UInt64(data.count)
            progress?(path, copied, size)
        }
    }
}

