import Darwin
import Foundation

public enum TarArchiveWriterOptions: Sendable {
    case plain
}

public enum TarArchiveWriter: ArchiveWriter {
    public typealias Options = TarArchiveWriterOptions

    public static func create(
        from sources: [URL],
        at stagedURL: URL,
        options: TarArchiveWriterOptions,
        progress: (@Sendable (String, UInt64, UInt64) -> Void)? = nil
    ) throws -> ArchiveCreationResult {
        var items: [(url: URL, path: String, directory: Bool, size: UInt64, modified: Date)] = []
        var skipped: [String] = []
        for source in sources {
            let root = source.standardizedFileURL
            try enumerate(root, archivePath: root.lastPathComponent, into: &items, skipping: &skipped)
        }

        do {
            FileManager.default.createFile(atPath: stagedURL.path, contents: nil)
            let output = try FileHandle(forWritingTo: stagedURL)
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
            return ArchiveCreationResult(added: items.map(\.path), skippedSymlinks: skipped)
        } catch {
            try? FileManager.default.removeItem(at: stagedURL)
            throw error
        }
    }

    private static func enumerate(_ url: URL, archivePath: String,
                                  into items: inout [(url: URL, path: String, directory: Bool, size: UInt64, modified: Date)],
                                  skipping: inout [String]) throws {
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
        guard directory else { return }
        let children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        for child in children {
            try enumerate(child, archivePath: archivePath + "/" + child.lastPathComponent, into: &items, skipping: &skipping)
        }
    }

    private static func writeHeader(path: String, size: UInt64, modified: Date, directory: Bool, to output: FileHandle) throws {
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
        header[156] = directory ? 53 : 48
        header.replaceSubrange(257..<263, with: Array("ustar\0".utf8))
        header.replaceSubrange(263..<265, with: Array("00".utf8))
        let checksum = header.reduce(UInt64(0)) { $0 + UInt64($1) }
        let checksumText = String(format: "%06llo", checksum)
        header.replaceSubrange(148..<154, with: checksumText.utf8.map { $0 })
        header[154] = 0
        header[155] = 32
        try output.write(contentsOf: Data(header))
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

